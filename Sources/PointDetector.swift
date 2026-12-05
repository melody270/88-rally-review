import AVFoundation
import CoreGraphics
import Foundation

enum MatchSide: String, Codable, Sendable, Hashable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

enum TableEnds: String, Codable, Sendable {
    case firstAndThird, secondAndFourth

    var firstEdge: Int { self == .firstAndThird ? 0 : 1 }
    var other: Self { self == .firstAndThird ? .secondAndFourth : .firstAndThird }
}

struct TableCorners: Codable, Sendable {
    // Consecutive corners along the table outline, in upright video coordinates.
    let points: [CGPoint]
    var frameAspect: CGFloat = 1
    var ends: TableEnds?

    var layout: TableLayout? {
        guard points.count == 4, frameAspect.isFinite, frameAspect > 0,
              points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        let turns = points.indices.map { i in
            let edge = points[(i + 1) % 4] - points[i]
            return edge.cross(points[(i + 2) % 4] - points[i])
        }
        guard turns.allSatisfy({ $0 > 0.00001 }) || turns.allSatisfy({ $0 < -0.00001 }),
              turns.reduce(0, { $0 + abs($1) }) >= 0.0016 else { return nil }

        // The shorter opposite edges are the player ends. Use displayed proportions for this comparison.
        let lengths = points.indices.map { i in
            let edge = points[(i + 1) % 4] - points[i]
            return hypot(edge.x, edge.y / frameAspect)
        }
        let resolvedEnds = ends ?? (lengths[0] + lengths[2] <= lengths[1] + lengths[3]
                                    ? .firstAndThird : .secondAndFourth)
        return TableLayout(points: points, frameAspect: frameAspect, ends: resolvedEnds)
    }
}

struct TableLayout: Sendable {
    let points: [CGPoint]
    let frameAspect: CGFloat
    let ends: TableEnds
    let net: (CGPoint, CGPoint)
    let length: CGFloat
    let searchBounds: CGRect
    private let leftEdge: Int
    private let rightEdge: Int
    private let axis: CGPoint

    fileprivate init(points: [CGPoint], frameAspect: CGFloat, ends: TableEnds) {
        self.points = points
        self.frameAspect = frameAspect
        self.ends = ends
        let first = ends.firstEdge
        let opposite = first + 2
        let a = Self.midpoint(points[first], points[first + 1])
        let oppositeNext = (opposite + 1) % 4
        let b = Self.midpoint(points[opposite], points[oppositeNext])
        let firstIsLeft = a.x == b.x ? a.y < b.y : a.x < b.x
        leftEdge = firstIsLeft ? first : opposite
        rightEdge = firstIsLeft ? opposite : first
        let delta = firstIsLeft ? b - a : a - b
        length = hypot(delta.x, delta.y / frameAspect)
        axis = CGPoint(x: delta.x / length, y: delta.y / (frameAspect * length))
        let near = (points[first + 1], points[opposite])
        let far = (points[first], points[oppositeNext])
        net = (Self.projectedMidpoint(on: near, opposite: far),
               Self.projectedMidpoint(on: far, opposite: near))

        let bounds = points.reduce(CGRect.null) { rect, point in
            rect.union(CGRect(origin: point, size: .zero))
        }
        let span = max(bounds.width, bounds.height)
        searchBounds = bounds.insetBy(dx: -span * 0.45, dy: -span * 0.50)
    }

    func contains(_ point: CGPoint) -> Bool {
        let cross = points.indices.map { index in
            (points[(index + 1) % 4] - points[index]).cross(point - points[index])
        }
        return cross.allSatisfy { $0 >= 0 } || cross.allSatisfy { $0 <= 0 }
    }

    func side(at point: CGPoint) -> MatchSide {
        let line = net.1 - net.0
        let left = Self.midpoint(points[leftEdge], points[(leftEdge + 1) % 4])
        return line.cross(point - net.0) * line.cross(left - net.0) > 0 ? .left : .right
    }

    func crossedEnd(_ point: CGPoint, side: MatchSide) -> Bool {
        let index = side == .left ? leftEdge : rightEdge
        let start = points[index]
        let edge = scaled(points[(index + 1) % 4] - start)
        let amount = edge.cross(scaled(point - start)) / hypot(edge.x, edge.y)
        let inside = edge.cross(scaled(Self.midpoint(net.0, net.1) - start))
        return amount * inside < 0 && abs(amount) > length * 0.045
    }

    func travel(from start: CGPoint, to end: CGPoint) -> CGFloat {
        let delta = scaled(end - start)
        return axis.x * delta.x + axis.y * delta.y
    }

    func drops(from start: CGPoint, to end: CGPoint) -> Bool {
        axis.cross(scaled(end - start)) >= max(0.008, length * 0.018) / frameAspect
    }

    private func scaled(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: point.y / frameAspect)
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private static func projectedMidpoint(on edge: (CGPoint, CGPoint), opposite: (CGPoint, CGPoint)) -> CGPoint {
        // Project the halfway point using the vanishing point shared by the two long edges.
        let direction = edge.1 - edge.0
        let parallel = opposite.1 - opposite.0
        let numerator = (opposite.0 - edge.0).cross(parallel)
        let denominator = 2 * numerator - direction.cross(parallel)
        guard abs(denominator) > 0.000001 else { return midpoint(edge.0, edge.1) }
        let fraction = numerator / denominator
        return CGPoint(x: edge.0.x + direction.x * fraction, y: edge.0.y + direction.y * fraction)
    }
}

struct BallSample: Sendable {
    let time: Double
    let point: CGPoint
}

struct RallySignal: Sendable {
    enum Kind: Equatable, Sendable { case serve, crossing, finish }
    let time: Double
    let kind: Kind
    var fromSide: MatchSide?
}

enum PointDetector {
    static func calibrationFrame(_ url: URL, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1400, height: 1400)
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    static func scan(
        _ url: URL,
        duration: Double,
        rallies: [Rally],
        table: TableCorners,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [UUID: MatchSide] {
        guard let layout = table.layout, !rallies.isEmpty else { return [:] }
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideo
        }
        let (size, rotation) = try await video.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let transform = DisplayTransform(source: size, rotation: rotation)
        var inferred: [UUID: MatchSide] = [:]
        for (index, rally) in rallies.enumerated() {
            try Task.checkCancellation()
            let scoringTime = rally.visualVerified || rally.lastImpact != nil ? rally.pointTime : rally.end
            let start = max(rally.start, scoringTime - 3.2)
            let end = min(duration, scoringTime + 0.52)
            if end - start >= 0.38 {
                let traces = try readTrajectories(asset, track: video, start: start, end: end,
                                                  search: layout.searchBounds, transform: transform)
                let possible = Set(traces.compactMap { winner(in: $0, table: layout, rallyEnd: scoringTime) })
                if possible.count == 1 { inferred[rally.id] = possible.first }
            }
            await progress(Double(index + 1) / Double(rallies.count))
        }
        return inferred
    }

    static func findRallies(
        _ url: URL,
        duration: Double,
        ranges: [AnalysisRange],
        audio: [Rally],
        table: TableCorners,
        gameStarts: [Double] = [],
        rallyGap: Double = RallyDetector.defaultRallyGap,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Rally] {
        guard let layout = table.layout else { return audio }
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await video.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let transform = DisplayTransform(source: size, rotation: orientation)
        let scopes = analysisScopes(duration: duration, ranges: ranges, gameStarts: gameStarts)
        let total = scopes.reduce(0) { $0 + $1.duration }
        var elapsed = 0.0
        var result: [Rally] = []
        for scope in scopes {
            var signals: [RallySignal] = []
            var start = scope.start
            while start < scope.end {
                try Task.checkCancellation()
                let end = min(scope.end, start + 16)
                // Read across the batch boundary so launches and exits there are still visible.
                let traces = try readTrajectories(asset, track: video, start: max(scope.start, start - 1.6),
                                                  end: min(scope.end, end + 1.6), search: layout.searchBounds,
                                                  transform: transform)
                for trace in traces {
                    let detected = rallySignals(in: trace, table: layout)
                    signals.append(contentsOf: detected.filter { start <= $0.time && $0.time < end })
                }
                elapsed += end - start
                await progress(min(1, elapsed / total))
                start = end
            }
            let sound = audio.filter { scope.start <= $0.start && $0.end <= scope.end }
            result += combineRallies(signals: signals, audio: sound, scope: scope, rallyGap: rallyGap)
        }
        return result
    }

    static func rallySignals(in samples: [BallSample], table: TableLayout) -> [RallySignal] {
        guard samples.count >= 11 else { return [] }
        var result: [RallySignal] = []
        var crossings: [Int] = []
        for index in 2..<(samples.count - 2) {
            let a = samples[index - 1], b = samples[index]
            guard table.side(at: a.point) != table.side(at: b.point), b.time - a.time <= 0.12,
                  abs(table.travel(from: samples[index - 2].point, to: samples[index + 2].point)) >= table.length * 0.065,
                  samples[max(0, index - 5)...min(samples.count - 1, index + 6)].contains(where: { table.contains($0.point) }),
                  crossings.last.map({ b.time - samples[$0].time > 0.13 }) ?? true else { continue }
            crossings.append(index)
            result.append(RallySignal(time: b.time, kind: .crossing, fromSide: table.side(at: a.point)))
        }
        if let crossing = crossings.first, let serve = serveTime(in: samples, crossing: crossing, table: table) {
            result.append(RallySignal(time: serve, kind: .serve))
        }
        if let finish = visibleFinish(in: samples, table: table, near: nil) {
            result.append(RallySignal(time: finish.time, kind: .finish))
        }
        return result
    }

    private static func serveTime(in samples: [BallSample], crossing: Int, table: TableLayout) -> Double? {
        guard crossing >= 5 else { return nil }
        let server = table.side(at: samples[crossing - 1].point)
        let crossingTime = samples[crossing].time
        for index in 0...min(6, crossing - 5) {
            let launch = samples[index]
            guard (0.22...1.05).contains(crossingTime - launch.time),
                  table.crossedEnd(launch.point, side: server) else { continue }
            let toss = samples[(index + 2)..<crossing].prefix {
                $0.time - launch.time <= 0.66 &&
                abs(table.travel(from: launch.point, to: $0.point)) <= table.length * 0.24
            }
            guard let top = toss.indices.min(by: { samples[$0].point.y < samples[$1].point.y }),
                  launch.point.y - samples[top].point.y >= 0.017,
                  toss.indices.contains(where: { $0 > top && samples[$0].point.y - samples[top].point.y >= 0.009 })
            else { continue }
            return launch.time
        }
        return nil
    }

    static func combineRallies(signals: [RallySignal], audio: [Rally], scope: AnalysisRange,
                               rallyGap: Double = RallyDetector.defaultRallyGap) -> [Rally] {
        let ordered = signals.sorted { $0.time < $1.time }
        let serves = distinctTimes(ordered, kind: .serve, separation: 0.24)
        let crossings = distinctTimes(ordered, kind: .crossing, separation: 0.12)
        let finishes = distinctTimes(ordered, kind: .finish, separation: 0.16)
        let impacts = audio.flatMap(\.detectedImpacts)
        let activity = (crossings + impacts).sorted()
        var verified: [Rally] = []
        for (index, serve) in serves.enumerated() {
            let nextServe = index + 1 < serves.count ? serves[index + 1] : scope.end
            guard let finish = finishes.first(where: { end in
                guard end >= serve + 0.30, end < nextServe,
                      !crossings.contains(where: { end + 0.06 < $0 && $0 < min(nextServe, end + 0.48) }) else { return false }
                let evidence = [serve] + activity.filter { serve < $0 && $0 < end } + [end]
                return crossings.contains { serve < $0 && $0 < end } &&
                    zip(evidence, evidence.dropFirst()).allSatisfy { $1 - $0 <= 1.95 }
            }) else { continue }
            let previousEnd = verified.last?.end ?? scope.start
            let start = max(previousEnd, serve - 0.30)
            let end = min(nextServe, scope.end, finish + 0.40)
            let hitCount = impacts.filter { serve <= $0 && $0 <= finish }.count
            let span = finish - serve
            verified.append(Rally(start: start, end: end, score: min(90, span * 5 + Double(hitCount) * 2.6),
                                  impulseCount: hitCount, isHighlightCandidate: span >= 1.5 || hitCount >= 3,
                                  visualEnd: finish, suggestedLossStage: lossStage(in: ordered, from: serve, to: finish)))
        }

        var uncovered: [AnalysisRange] = []
        var cursor = scope.start
        for rally in verified {
            if cursor < rally.start { uncovered.append(AnalysisRange(start: cursor, end: rally.start)) }
            cursor = rally.end
        }
        if cursor < scope.end { uncovered.append(AnalysisRange(start: cursor, end: scope.end)) }
        let soundOnly = audio.flatMap { rally in
            uncovered.compactMap { available -> Rally? in
                let start = max(available.start, rally.start)
                let end = min(available.end, rally.end)
                guard end - start >= Rally.minimumLength else { return nil }
                if start == rally.start && end == rally.end { return rally }
                let hits = rally.detectedImpacts.filter { start <= $0 && $0 < end }
                guard let last = hits.last else { return nil }
                return Rally(start: start, end: end, score: min(rally.score, (end - start) * 5 + Double(hits.count) * 2.6),
                             impulseCount: hits.count, isHighlightCandidate: rally.isHighlightCandidate && hits.count > 1,
                             lastImpact: last, detectedImpacts: hits)
            }
        }
        let candidates = (verified + soundOnly).sorted { $0.start < $1.start }
        var rallies: [Rally] = []
        var previousWasBridged = false
        for candidate in candidates {
            if let previous = rallies.last, !previousWasBridged, !previous.visualVerified, !candidate.visualVerified,
               previous.impulseCount >= 2, candidate.impulseCount == 1,
               let lastHit = previous.lastImpact, let firstHit = candidate.detectedImpacts.first,
               firstHit - lastHit <= rallyGap + 0.45, firstHit > lastHit,
               !ordered.contains(where: { $0.kind != .crossing && lastHit < $0.time && $0.time <= firstHit }) {
                // Keep an isolated late sound with the exchange unless the picture supports a new point.
                rallies[rallies.count - 1] = Rally(start: previous.start, end: candidate.end,
                    score: previous.score + candidate.score, impulseCount: previous.impulseCount + 1,
                    isHighlightCandidate: previous.isHighlightCandidate || firstHit - previous.start >= 1.2,
                    lastImpact: candidate.lastImpact, detectedImpacts: previous.detectedImpacts + candidate.detectedImpacts)
                previousWasBridged = true
            } else {
                rallies.append(candidate)
                previousWasBridged = false
            }
        }
        return rallies
    }

    private static func lossStage(in signals: [RallySignal], from serve: Double, to finish: Double) -> LossStage? {
        var crossings: [(time: Double, side: MatchSide)] = []
        for signal in signals where signal.kind == .crossing && serve < signal.time && signal.time < finish {
            guard let side = signal.fromSide else { return nil }
            if let previous = crossings.last {
                let gap = signal.time - previous.time
                if gap < 0.12 {
                    guard previous.side == side else { return nil }
                    continue
                }
                guard previous.side != side, gap <= 1.15 else { return nil }
            }
            crossings.append((signal.time, side))
        }
        guard let first = crossings.first, let last = crossings.last,
              first.time - serve <= 1.05, finish - last.time <= 1.05 else { return nil }
        return LossStage.allCases[min(crossings.count, LossStage.allCases.count) - 1]
    }

    private static func distinctTimes(_ signals: [RallySignal], kind: RallySignal.Kind, separation: Double) -> [Double] {
        var times: [Double] = []
        for signal in signals where signal.kind == kind && (times.last.map { signal.time - $0 >= separation } ?? true) {
            times.append(signal.time)
        }
        return times
    }

    /// Confirm a crossing, a bounce on the receiving side and a visible exit without a return.
    /// An incomplete or contradictory track never awards a point.
    static func winner(in samples: [BallSample], table: TableLayout, rallyEnd: Double) -> MatchSide? {
        visibleFinish(in: samples, table: table, near: rallyEnd)?.winner
    }

    private static func visibleFinish(in samples: [BallSample], table: TableLayout,
                                      near rallyEnd: Double?) -> (time: Double, winner: MatchSide)? {
        guard samples.count >= 11 else { return nil }
        let length = table.length
        for index in stride(from: samples.count - 5, through: 4, by: -1) {
            let bounce = samples[index]
            guard table.contains(bounce.point), rallyEnd.map({ abs(bounce.time - $0) < 1.15 }) ?? true else { continue }
            let receiving = table.side(at: bounce.point)
            let direction: CGFloat = receiving == .right ? 1 : -1
            let before = samples[index - 2]
            let after = samples[index + 2]
            guard table.drops(from: before.point, to: bounce.point),
                  table.drops(from: after.point, to: bounce.point),
                  direction * table.travel(from: before.point, to: bounce.point) >= length * 0.035,
                  direction * table.travel(from: bounce.point, to: after.point) >= length * 0.035 else { continue }

            let prior = samples[..<(index - 1)]
            let subsequent = samples[(index + 2)...]
            guard prior.contains(where: {
                table.side(at: $0.point) == receiving.opposite &&
                direction * table.travel(from: $0.point, to: bounce.point) >= length * 0.20
            }), let exit = subsequent.first(where: { table.crossedEnd($0.point, side: receiving) }),
                rallyEnd.map({ abs(exit.time - $0) <= 0.8 }) ?? true else { continue }

            let tail = samples[index...].filter { $0.time <= exit.time + 0.20 }
            guard zip(tail, tail.dropFirst()).allSatisfy({ previous, next in
                next.time - previous.time <= 0.12 &&
                direction * table.travel(from: previous.point, to: next.point) >= -length * 0.035
            }) else { continue }
            return (exit.time, receiving.opposite)
        }
        return nil
    }

    private static func readTrajectories(
        _ asset: AVURLAsset, track: AVAssetTrack, start: Double, end: Double,
        search: CGRect, transform: DisplayTransform
    ) throws -> [[BallSample]] {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 60_000),
            end: CMTime(seconds: end, preferredTimescale: 60_000)
        )
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.cannotTrackVideo }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.cannotTrackVideo }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var previous: GrayFrame?
        var lastTime = -1.0
        var tracks = BallTracks()
        let sourceBounds = transform.sourceBounds(for: search)
        while let frame = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = frame.presentationTimeStamp.seconds
            guard time.isFinite, time >= start, time <= end, time - lastTime >= 1 / 74,
                  let pixelBuffer = frame.imageBuffer, let gray = GrayFrame(pixelBuffer) else { continue }
            if let previous, gray.width == previous.width, gray.height == previous.height {
                let spots = gray.movingDots(comparedWith: previous, transform: transform, search: search,
                                           sourceBounds: sourceBounds)
                tracks.add(spots, at: time)
            }
            previous = gray
            lastTime = time
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? MediaError.cannotTrackVideo }
        return tracks.finished + tracks.active.filter { $0.count >= 11 }
    }
}

private struct DisplayTransform {
    let source: CGSize
    let rotation: CGAffineTransform
    let bounds: CGRect

    init(source: CGSize, rotation: CGAffineTransform) {
        self.source = source
        self.rotation = rotation
        bounds = CGRect(origin: .zero, size: source).applying(rotation).standardized
    }

    func map(_ point: CGPoint) -> CGPoint {
        let p = CGPoint(x: point.x * source.width, y: point.y * source.height).applying(rotation)
        return CGPoint(x: (p.x - bounds.minX) / bounds.width, y: (p.y - bounds.minY) / bounds.height)
    }

    func sourceBounds(for rect: CGRect) -> CGRect {
        let upright = CGRect(x: bounds.minX + rect.minX * bounds.width, y: bounds.minY + rect.minY * bounds.height,
                             width: rect.width * bounds.width, height: rect.height * bounds.height)
        let raw = upright.applying(rotation.inverted()).standardized
        return CGRect(x: raw.minX / source.width, y: raw.minY / source.height,
                      width: raw.width / source.width, height: raw.height / source.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

private struct GrayFrame {
    let width: Int
    let height: Int
    let luma: [UInt8]

    init?(_ image: CVPixelBuffer) {
        guard CVPixelBufferGetPlaneCount(image) > 0 else { return nil }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return nil }
        let rawWidth = CVPixelBufferGetWidthOfPlane(image, 0)
        let rawHeight = CVPixelBufferGetHeightOfPlane(image, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let longest = max(rawWidth, rawHeight)
        let scaled = min(1, 680.0 / Double(longest))
        let w = max(1, Int(Double(rawWidth) * scaled))
        let h = max(1, Int(Double(rawHeight) * scaled))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var samples = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let line = (y * rawHeight / h) * stride
            for x in 0..<w {
                let offset = x * rawWidth / w
                samples[y * w + x] = bytes[line + offset]
            }
        }
        (width, height, luma) = (w, h, samples)
    }

    func movingDots(comparedWith before: Self, transform: DisplayTransform, search: CGRect,
                    sourceBounds: CGRect) -> [CGPoint] {
        let rim = max(3, min(width, height) / 80)
        guard !sourceBounds.isEmpty else { return [] }
        let xStart = max(rim, Int(sourceBounds.minX * CGFloat(width)))
        let xEnd = min(width - rim, Int(ceil(sourceBounds.maxX * CGFloat(width))))
        let yStart = max(rim, Int(sourceBounds.minY * CGFloat(height)))
        let yEnd = min(height - rim, Int(ceil(sourceBounds.maxY * CGFloat(height))))
        guard xStart < xEnd, yStart < yEnd else { return [] }
        var found: [(point: CGPoint, strength: Int)] = []
        for y in yStart..<yEnd {
            for x in xStart..<xEnd {
                let index = y * width + x
                let level = Int(luma[index])
                let motion = level - Int(before.luma[index])
                guard level >= 173, motion >= 25 else { continue }
                let neighbors = [index - rim, index + rim, index - rim * width, index + rim * width]
                guard neighbors.allSatisfy({ level - Int(luma[$0]) >= 17 }) else { continue }
                let point = transform.map(CGPoint(x: Double(x) / Double(width), y: Double(y) / Double(height)))
                guard search.contains(point) else { continue }
                found.append((point, motion + level))
            }
        }
        var distinct: [CGPoint] = []
        for candidate in found.sorted(by: { $0.strength > $1.strength }) {
            if !distinct.contains(where: { $0.distance(to: candidate.point) < 0.012 }) {
                distinct.append(candidate.point)
                if distinct.count == 20 { break }
            }
        }
        return distinct
    }
}

private struct BallTracks {
    var active: [[BallSample]] = []
    var finished: [[BallSample]] = []

    mutating func add(_ spots: [CGPoint], at time: Double) {
        var available = spots
        var next: [[BallSample]] = []
        for var track in active.sorted(by: { $0.count > $1.count }) {
            guard let last = track.last else { continue }
            let gap = time - last.time
            if gap > 0.105 {
                if track.count >= 11 { finished.append(track) }
                continue
            }
            var estimate = last.point
            if track.count >= 2 {
                let previous = track[track.count - 2]
                let scale = min(2.5, gap / (last.time - previous.time))
                estimate.x += scale * (last.point.x - previous.point.x)
                estimate.y += scale * (last.point.y - previous.point.y)
            }
            if let best = available.indices.min(by: {
                available[$0].distance(to: estimate) < available[$1].distance(to: estimate)
            }), available[best].distance(to: estimate) <= (track.count == 1 ? 0.085 : 0.060),
                available[best].distance(to: last.point) <= min(0.23, 0.04 + gap * 3.5) {
                track.append(BallSample(time: time, point: available.remove(at: best)))
            }
            next.append(track)
        }
        active = next + available.prefix(max(0, 60 - next.count)).map { [BallSample(time: time, point: $0)] }
    }
}

private extension CGPoint {
    static func - (lhs: Self, rhs: Self) -> Self {
        CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    func cross(_ other: Self) -> CGFloat { x * other.y - y * other.x }

    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

import AVFoundation
import CoreGraphics
import Foundation

enum MatchSide: Sendable, Hashable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
}

enum TableEnds: Sendable {
    case firstAndThird, secondAndFourth

    var firstEdge: Int { self == .firstAndThird ? 0 : 1 }
    var other: Self { self == .firstAndThird ? .secondAndFourth : .firstAndThird }
}

struct TableCorners: Sendable {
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
            let scoringTime = rally.lastImpact == nil ? rally.end : rally.pointTime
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

    /// Confirm a crossing, a bounce on the receiving side and a visible exit without a return.
    /// An incomplete or contradictory track never awards a point.
    static func winner(in samples: [BallSample], table: TableLayout, rallyEnd: Double) -> MatchSide? {
        guard samples.count >= 11 else { return nil }
        let length = table.length
        for index in stride(from: samples.count - 5, through: 4, by: -1) {
            let bounce = samples[index]
            guard table.contains(bounce.point), abs(bounce.time - rallyEnd) < 1.15 else { continue }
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
                abs(exit.time - rallyEnd) <= 0.8 else { continue }

            let tail = samples[index...].filter { $0.time <= exit.time + 0.20 }
            guard zip(tail, tail.dropFirst()).allSatisfy({ previous, next in
                next.time - previous.time <= 0.12 &&
                direction * table.travel(from: previous.point, to: next.point) >= -length * 0.035
            }) else { continue }
            return receiving.opposite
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
        while let frame = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = frame.presentationTimeStamp.seconds
            guard time.isFinite, time >= start, time <= end, time - lastTime >= 1 / 74,
                  let pixelBuffer = frame.imageBuffer, let gray = GrayFrame(pixelBuffer) else { continue }
            if let previous, gray.width == previous.width, gray.height == previous.height {
                let spots = gray.movingDots(comparedWith: previous, transform: transform, search: search)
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

    func movingDots(comparedWith before: Self, transform: DisplayTransform, search: CGRect) -> [CGPoint] {
        let rim = max(3, min(width, height) / 80)
        guard width > 2 * rim, height > 2 * rim else { return [] }
        var found: [(point: CGPoint, strength: Int)] = []
        for y in rim..<(height - rim) {
            for x in rim..<(width - rim) {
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

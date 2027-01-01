import AVFoundation
import CoreGraphics
import CryptoKit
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

struct TableCorners: Codable, Equatable, Sendable {
    // Consecutive corners along the table outline, in upright video coordinates.
    let points: [CGPoint]
    var frameAspect: CGFloat = 1
    var ends: TableEnds?

    func rotated(_ turns: Int) -> Self {
        let steps = ((turns % 4) + 4) % 4
        var corners = points
        for _ in 0..<steps { corners = corners.map { CGPoint(x: 1 - $0.y, y: $0.x) } }
        return Self(points: corners, frameAspect: steps.isMultiple(of: 2) ? frameAspect : 1 / frameAspect, ends: ends)
    }

    var layout: TableLayout? {
        guard points.count == 4, frameAspect.isFinite, frameAspect > 0,
              points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        let turns = points.indices.map { i in
            let edge = points[(i + 1) % 4] - points[i]
            return edge.cross(points[(i + 2) % 4] - points[i])
        }
        guard turns.allSatisfy({ $0 > 0.00001 }) || turns.allSatisfy({ $0 < -0.00001 }),
              turns.reduce(0, { $0 + abs($1) }) >= 0.0016 else { return nil }

        // Screen lengths are only a fallback. A foreshortened sideline can look shorter than the end line.
        let lengths = points.indices.map { i in
            let edge = points[(i + 1) % 4] - points[i]
            return hypot(edge.x, edge.y / frameAspect)
        }
        let resolvedEnds = ends ?? perspectiveEnds ?? (lengths[0] + lengths[2] <= lengths[1] + lengths[3]
                                    ? .firstAndThird : .secondAndFourth)
        return TableLayout(points: points, frameAspect: frameAspect, ends: resolvedEnds)
    }

    // For a rectangular table the diagonals bisect each other in space. Their
    // image intersection gives relative corner depths. Solve for focal length
    // using perpendicular edges, assuming square pixels and a centred camera.
    private var perspectiveEnds: TableEnds? {
        let p = points.map { CGPoint(x: $0.x - 0.5, y: ($0.y - 0.5) / frameAspect) }
        let u = p[2] - p[0], v = p[3] - p[1], offset = p[1] - p[0]
        let determinant = u.cross(v)
        guard abs(determinant) > 1e-6 else { return nil }
        let a = offset.cross(v) / determinant, b = offset.cross(u) / determinant
        guard (0.2...0.8).contains(a), (0.2...0.8).contains(b) else { return nil }
        let depth = [1 - a, 1 - b, a, b]
        func edge(_ i: Int) -> (x: CGFloat, y: CGFloat, z: CGFloat) {
            (p[i].x * depth[i] - p[0].x * depth[0],
             p[i].y * depth[i] - p[0].y * depth[0], depth[i] - depth[0])
        }
        let first = edge(1), second = edge(3)
        // Near-parallel projections and imprecise marks make the solve unstable.
        guard abs(first.z * second.z) > 0.001 else { return nil }
        let focalSquared = -(first.x * second.x + first.y * second.y) / (first.z * second.z)
        let scale = max(1, 1 / frameAspect)
        guard (0.09...4).contains(focalSquared / (scale * scale)) else { return nil }
        let x = first.x * first.x + first.y * first.y + focalSquared * first.z * first.z
        let y = second.x * second.x + second.y * second.y + focalSquared * second.z * second.z
        // Only override the fallback when the recovered aspect resembles 2.74 : 1.525.
        guard (1.45...2.2).contains(sqrt(max(x, y) / min(x, y))) else { return nil }
        return x < y ? .firstAndThird : .secondAndFourth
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

    func contains(_ point: CGPoint, margin: CGFloat = 0) -> Bool {
        let distances = points.indices.map { index in
            let edge = scaled(points[(index + 1) % 4] - points[index])
            return edge.cross(scaled(point - points[index])) / hypot(edge.x, edge.y)
        }
        return distances.allSatisfy { $0 >= -margin } || distances.allSatisfy { $0 <= margin }
    }

    var sideViewNetCentre: CGPoint? {
        guard abs(axis.x) >= 0.65 else { return nil }
        return Self.midpoint(net.0, net.1)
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

    func netDistance(_ point: CGPoint) -> CGFloat {
        let line = scaled(net.1 - net.0)
        return abs(line.cross(scaled(point - net.0))) / hypot(line.x, line.y)
    }

    func crossesNearNet(from start: CGPoint, to end: CGPoint) -> Bool {
        let line = scaled(net.1 - net.0)
        let before = scaled(start - net.0)
        let after = scaled(end - net.0)
        let startOffset = line.cross(before)
        let endOffset = line.cross(after)
        guard startOffset != endOffset else { return false }
        let fraction = startOffset / (startOffset - endOffset)
        guard (0...1).contains(fraction) else { return false }
        let x = before.x + (after.x - before.x) * fraction
        let y = before.y + (after.y - before.y) * fraction
        let alongNet = (x * line.x + y * line.y) / (line.x * line.x + line.y * line.y)
        // Allow some projection shift for a ball above the tabletop.
        return (-0.20...1.20).contains(alongNet)
    }

    func tableVerticalChange(from start: CGPoint, to end: CGPoint) -> CGFloat {
        axis.cross(scaled(end - start))
    }

    fileprivate var playerBounds: [CGRect] {
        let left = Self.midpoint(points[leftEdge], points[(leftEdge + 1) % 4])
        let right = Self.midpoint(points[rightEdge], points[(rightEdge + 1) % 4])
        let horizontal = points.map(\.x)
        let span = (horizontal.max() ?? 0) - (horizontal.min() ?? 0)
        guard right.x - left.x >= span * 0.45, span >= 0.15 else { return [] }
        let nearOnLeft = left.y > right.y
        return [(left, -CGFloat(1), nearOnLeft), (right, CGFloat(1), !nearOnLeft)].map { end, sign, isNear in
            let width = span * (isNear ? 0.51 : 0.57)
            let height = span * frameAspect * (isNear ? 0.71 : 0.48)
            let center = CGPoint(x: end.x + sign * span * (isNear ? 0.41 : 0.20),
                                 y: end.y - height * 0.05)
            return CGRect(x: center.x - width / 2, y: center.y - height / 2,
                          width: width, height: height)
        }
    }

    // Narrow, independent windows for corroborating a candidate. The broader
    // exchange windows can overlap on a foreshortened table. Never use these
    // measurements as proof of a serve or to infer which side scored.
    var verificationBounds: [CGRect] { verificationBounds(inside: false) }

    // With strong foreshortening a receiver leaning over the table can
    // completely leave the outer window. Sample the inside of the far end
    // separately. Mixing the windows would turn bystanders into responses.
    private func verificationBounds(inside: Bool) -> [CGRect] {
        let xs = points.map(\.x)
        let span = (xs.max() ?? 0) - (xs.min() ?? 0)
        let height = span * frameAspect
        // Use the upper and lower edges of the projected outline for posture
        // only. This is independent of the scoring axis, which may be ambiguous.
        let widths = points.indices.map { abs(points[$0].x - points[($0 + 1) % 4].x) }
        let i = widths[0] + widths[2] >= widths[1] + widths[3] ? 0 : 1
        let a = Self.midpoint(points[i], points[i + 1])
        let b = Self.midpoint(points[i + 2], points[(i + 3) % 4])
        guard span >= 0.18, abs(a.x - b.x) >= span * 0.24,
              abs(a.y - b.y) >= height * 0.10 else { return [] }
        let near = a.y > b.y ? a : b
        let far = a.y > b.y ? b : a
        let sign: CGFloat = near.x < far.x ? 1 : -1
        if inside {
            return [CGRect(x: far.x - (0.17 + sign * 0.12) * span, y: far.y - 0.28 * height,
                           width: 0.34 * span, height: 0.30 * height)]
        }
        return [
            CGRect(x: near.x - (0.25 + sign * 0.24) * span, y: near.y - 0.33 * height,
                   width: 0.50 * span, height: 0.58 * height),
            CGRect(x: far.x - (0.18 - sign * 0.045) * span, y: far.y - 0.34 * height,
                   width: 0.36 * span, height: 0.35 * height)
        ]
    }

    fileprivate var receiverReach: CGRect? {
        playerBounds.isEmpty ? verificationBounds(inside: true).first : nil
    }

    // A wide region follows the closer player through a stroke. At the distant
    // end, sample the area around the receiver and the table rather than spectators.
    fileprivate var exchangeBounds: [CGRect] {
        exchangeBounds(fartherFromNet: false)
    }

    fileprivate var fartherExchangeBounds: [CGRect] {
        exchangeBounds(fartherFromNet: true)
    }

    private func exchangeBounds(fartherFromNet: Bool) -> [CGRect] {
        let left = Self.midpoint(points[leftEdge], points[(leftEdge + 1) % 4])
        let right = Self.midpoint(points[rightEdge], points[(rightEdge + 1) % 4])
        let xs = points.map(\.x)
        let span = (xs.max() ?? 0) - (xs.min() ?? 0)
        guard span >= 0.18, right.x - left.x >= span * 0.52 else { return [] }
        let leftWidth = scaled(points[(leftEdge + 1) % 4] - points[leftEdge]).distance(to: .zero)
        let rightWidth = scaled(points[(rightEdge + 1) % 4] - points[rightEdge]).distance(to: .zero)
        // Perspective is a better indicator than the vertical ordering on tilted tables.
        let nearOnLeft = max(leftWidth, rightWidth) >= min(leftWidth, rightWidth) * 1.08
            ? leftWidth > rightWidth : left.y > right.y
        let near = nearOnLeft ? left : right
        let far = nearOnLeft ? right : left
        let height = span * frameAspect
        let farOffset: CGFloat = fartherFromNet ? (nearOnLeft ? 0.015 : -0.415) : (nearOnLeft ? -0.165 : -0.145)
        let farWidth: CGFloat = fartherFromNet ? 0.40 : 0.31
        return [
            CGRect(x: near.x - span * (nearOnLeft ? 0.51 : 0.20), y: near.y - height * 0.31,
                   width: span * 0.71, height: height * 0.60),
            CGRect(x: far.x + span * farOffset, y: far.y - height * 0.305,
                   width: span * farWidth, height: height * 0.40),
        ]
    }

    fileprivate var poseBounds: ServePoseBounds? {
        let left = Self.midpoint(points[leftEdge], points[(leftEdge + 1) % 4])
        let right = Self.midpoint(points[rightEdge], points[(rightEdge + 1) % 4])
        let horizontal = points.map(\.x)
        let span = (horizontal.max() ?? 0) - (horizontal.min() ?? 0)
        guard (0.20...0.55).contains(span), right.x - left.x >= span * 0.45,
              abs(left.y - right.y) >= span * 0.14, frameAspect >= 1.15 else { return nil }
        let nearOnLeft = left.y > right.y
        let near = nearOnLeft ? left : right
        let far = nearOnLeft ? right : left
        let scale = span * frameAspect
        func crop(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            func snap(_ v: CGFloat) -> CGFloat { (v * 200).rounded() / 200 }
            let x = nearOnLeft ? x : 1 - x - width
            return CGRect(x: snap(x), y: snap(1 - top - height), width: snap(width), height: snap(height))
        }
        let nearX = nearOnLeft ? near.x : 1 - near.x
        let farX = nearOnLeft ? far.x : 1 - far.x
        let nearCrop = crop(nearX - 0.787 * span, near.y - 0.555 * scale, 0.75 * span, 0.84 * scale)
        let farCrop = crop(farX + 0.027 * span, far.y - 0.361 * scale, 0.63 * span, 0.694 * scale)
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard frame.contains(nearCrop), frame.contains(farCrop) else { return nil }
        return ServePoseBounds(near: nearCrop, far: farCrop, nearOnLeft: nearOnLeft, aspect: frameAspect)
    }

    // Arm motion needs the area behind each end line, including a wide
    // follow-through. Do not change the narrower crops used for serve detection.
    var strokeBounds: ServePoseBounds? {
        let left = Self.midpoint(points[leftEdge], points[(leftEdge + 1) % 4])
        let right = Self.midpoint(points[rightEdge], points[(rightEdge + 1) % 4])
        let xs = points.map(\.x)
        guard let low = xs.min(), let high = xs.max() else { return nil }
        let span = high - low
        guard span >= 0.15, abs(left.y - right.y) > span * 0.12,
              right.x - left.x > span * 0.22 else { return nil }
        let nearLeft = left.y > right.y
        func region(_ centre: CGPoint, _ near: Bool) -> CGRect {
            let sign: CGFloat = (near == nearLeft) ? -1 : 1
            let width = span * (near ? 1.12 : 0.80)
            let height = min(1, width * frameAspect * 1.45)
            return CGRect(x: centre.x + sign * span * 0.24 - width / 2,
                          y: 1 - centre.y - height * 0.44, width: width, height: height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let near = region(nearLeft ? left : right, true)
        let far = region(nearLeft ? right : left, false)
        guard !near.isEmpty, !far.isEmpty else { return nil }
        return ServePoseBounds(near: near, far: far, nearOnLeft: nearLeft, aspect: frameAspect)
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
    // Only set when the same uninterrupted track contains both service bounces and the exit.
    var unreturnedServeEnd: Double?
}

struct TimelineEvent: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case serve = "疑似发球"
        case crossing = "过网候选"
        case bounce = "疑似落台"
        case tableExit = "落台后出台候选"
        case net = "疑似下网"
        case long = "疑似直接出界"
        case impact = "强声音峰值"
        case softImpact = "弱声音峰值"
        case strike = "击球"
        case toss = "疑似抛球"
        case start = "回合开始"
        case end = "回合结束"
        case activity = "双方活动"
        case pause = "活动减弱"
        case doubleBounce = "疑似二跳"
        case serviceLet = "重发球"
    }

    enum Status: String, Codable, CaseIterable, Sendable {
        case observed = "检测", inferred = "推断", uncertain = "存疑", excluded = "排除"
    }

    struct Key: Hashable, Codable, Sendable {
        let time: Double
        let kind: Kind
        let side: MatchSide?
        var inferred = false
    }

    let time: Double
    let kind: Kind
    var side: MatchSide?
    var status: Status = .observed
    var reason = ""
    var interval: ClosedRange<Double>?
    var sources: [Key] = []
    var followedByReturn: Bool?
    // Direct track provenance and wider player motion are supporting evidence only.
    var transientFlight: Bool?
    var previousLanding: Double?
    var continuity: ClosedRange<Double>?
    var id: Key { Key(time: time, kind: kind, side: side, inferred: status == .inferred) }
    var title: String {
        let name = status == .inferred ? kind.rawValue.replacingOccurrences(of: "疑似", with: "")
            .replacingOccurrences(of: "候选", with: "") : kind.rawValue
        return status == .observed ? name : name + "【" + status.rawValue + "】"
    }

    static func audioMarkers(_ evidence: RallyDetector.AudioEvidence) -> [Self] {
        let strong = evidence.impacts.map { Self(time: $0, kind: .impact) }
        let weak = evidence.softImpacts.compactMap { time -> Self? in
            let index = evidence.impacts.firstIndex(atOrAfter: time - 0.12, by: \.self)
            if index < evidence.impacts.endIndex, evidence.impacts[index] <= time + 0.12 { return nil }
            return Self(time: time, kind: .softImpact)
        }
        return strong + weak
    }
}

struct PlayerMotion: Codable, Sendable {
    static let interval = 1.0 / 12
    let time: Double
    let near: Double
    let far: Double
}

extension PlayerMotion {
    // Require sustained motion at both ends. Do not smooth across missing
    // frames (camera shake or an obstruction) or across game boundaries.
    static func coordinated(_ samples: [Self], minimum: Double = 0.055) -> [AnalysisRange] {
        intervals(samples) { $0 >= minimum && $1 >= minimum }
    }

    // Preserve the ends separately. Taking the maximum would connect one
    // player's follow-through to the other player's next preparation.
    static func individualMotion(_ samples: [Self]) -> [AnalysisRange] {
        let near = intervals(samples) { near, _ in near >= 0.08 }
        let far = intervals(samples) { _, far in far >= 0.08 }
        return (near + far).sorted { $0.start < $1.start }
    }

    private static func intervals(_ samples: [Self], active: (Double, Double) -> Bool) -> [AnalysisRange] {
        var result: [AnalysisRange] = []
        var start: Double?
        var last = 0.0
        func finish() {
            if let start, last - start >= 0.55 {
                result.append(AnalysisRange(start: start, end: last))
            }
            start = nil
        }
        for i in samples.indices {
            let time = samples[i].time
            if i > 0 && time - samples[i - 1].time > 0.25 { finish() }
            let window = samples[max(0, i - 3)...min(samples.count - 1, i + 3)]
            guard window.count >= 4, window.last!.time - window.first!.time <= 0.65,
                  active(window.reduce(0.0, { $0 + $1.near }) / Double(window.count),
                         window.reduce(0.0, { $0 + $1.far }) / Double(window.count)) else { continue }
            if time - last > 0.38 { finish() }
            if start == nil { start = time }
            last = time
        }
        finish()
        return result
    }
}

private struct PlayerActivity {
    struct Sample {
        let time: Double
        let strength: Double
    }

    let samples: [Sample]
    let bouts: [AnalysisRange]

    init(_ movement: [PlayerMotion], nearFloor: Double = 0.16, farFloor: Double = 0.07) {
        samples = movement.indices.map { index in
            let time = movement[index].time
            let nearby = movement[max(0, index - 3)...min(movement.count - 1, index + 3)]
                .filter { abs($0.time - time) <= 0.31 }
            return Sample(time: time, strength: min((nearby.map(\.near).max() ?? 0) / nearFloor,
                                                     (nearby.map(\.far).max() ?? 0) / farFloor))
        }
        bouts = Self.intervals(samples, maximumGap: 0.66)
    }

    static func wideActivity(_ movement: [PlayerMotion]) -> [AnalysisRange] {
        // Use simultaneous changes. Taking separate peaks over neighbouring
        // frames here can join unrelated activity across many successive points.
        let simultaneous = movement.map { m in
            Sample(time: m.time, strength: min((m.near + m.far) / 0.070, min(m.near, m.far) / 0.013))
        }
        return intervals(simultaneous, maximumGap: 0.55)
    }

    private static func intervals(_ samples: [Sample], maximumGap: Double) -> [AnalysisRange] {
        var result: [AnalysisRange] = []
        var start: Double?
        var previous = 0.0
        for sample in samples where sample.strength >= 1 {
            if let first = start, sample.time - previous >= maximumGap {
                if previous - first >= 0.72 { result.append(AnalysisRange(start: first, end: previous)) }
                start = nil
            }
            if start == nil { start = sample.time }
            previous = sample.time
        }
        if let start, previous - start >= 0.72 {
            result.append(AnalysisRange(start: start, end: previous))
        }
        return result
    }

    func strength(at time: Double) -> Double? {
        let local = samples[samples.firstIndex(atOrAfter: time - 0.30, by: \.time)...]
            .prefix { $0.time <= time + 0.30 }
        guard local.count >= 5 else { return nil }
        return local.map(\.strength).max()
    }
}

extension Array {
    func firstIndex(atOrAfter time: Double, by key: KeyPath<Element, Double>) -> Int {
        var lower = startIndex
        var upper = endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if self[middle][keyPath: key] < time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}

enum PointDetector {
    struct HighlightSearchResult: Sendable {
        let clips: [Rally]
        let inspectedDuration: Double
        var reusedBlocks = 0
    }

    struct HighlightScanCount: Sendable {
        var reused = 0
        var indexed = 0
    }

    static func calibrationFrame(_ url: URL, at seconds: Double, turns: Int = 0) async throws -> CGImage {
        let generator = try await SourceScoreReader.generator(url, turns: turns)
        generator.maximumSize = CGSize(width: 2048, height: 2048)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60_000)).image
    }

    static func scan(
        _ url: URL,
        duration: Double,
        rallies: [Rally],
        table: TableCorners,
        serving: Bool = false,
        turns: Int = 0,
        ranges: [AnalysisRange] = [],
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [UUID: MatchSide] {
        guard let layout = table.rotated(turns).layout, !rallies.isEmpty else { return [:] }
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideo
        }
        let (size, rotation) = try await video.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let display = VideoGeometry(naturalSize:size,orientation:rotation,frameRate:0).rotated(turns).orientation
        let transform = DisplayTransform(source:size,rotation:display)
        var inferred: [UUID: MatchSide] = [:]
        for (index, rally) in rallies.enumerated() {
            try Task.checkCancellation()
            let hasEndEstimate = rally.visualVerified || rally.motionEnd != nil || rally.lastImpact != nil
            let scoringTime = hasEndEstimate ? rally.pointTime : rally.endWithoutReaction
            let scope = ranges.isEmpty ? AnalysisRange(start: 0, end: duration) :
                ranges.first { $0.start <= rally.pointTime && rally.pointTime < $0.end }
            guard let scope else {
                await progress(Double(index + 1) / Double(rallies.count))
                continue
            }
            let start = max(scope.start, serving ? rally.start - 0.45 : max(rally.start, scoringTime - 3.2))
            let end = min(scope.end, serving ? min(rally.end, rally.start + 2.3) : scoringTime + 0.52)
            if end - start >= 0.38 {
                let traces = try readTrajectories(asset, track: video, start: start, end: end,
                                                  search: layout.searchBounds, transform: transform)
                var possible: Set<MatchSide>
                if serving {
                    possible = Set(traces.flatMap { rallySignals(in: $0, table: layout) }
                        .filter { $0.kind == .serve }.compactMap(\.fromSide))
                    if let bounds = layout.poseBounds {
                        let poseScope = AnalysisRange(start: max(scope.start, rally.start - 0.15),
                                                      end: min(scope.end, rally.end, rally.start + 1.55))
                        let poses = try await ServeActivityDetector.readPoses(asset, track: video, scope: poseScope, bounds: bounds, display:display) { _ in }
                        if let side = ServeActivityDetector.tossSide(in: poses, bounds: bounds) { possible.insert(side) }
                    }
                } else {
                    possible = Set(traces.compactMap { winner(in: $0, table: layout, rallyEnd: scoringTime) })
                }
                if possible.count == 1 { inferred[rally.id] = possible.first }
            }
            await progress(Double(index + 1) / Double(rallies.count))
        }
        return inferred
    }

    static func findHighlights(
        _ url: URL, ranges: [AnalysisRange], table: TableCorners, turns: Int, sensitivity: Double,
        cache: URL? = nil,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> HighlightSearchResult {
        guard !ranges.isEmpty else {
            return HighlightSearchResult(clips: [], inspectedDuration: 0)
        }
        let total = ranges.reduce(0) { $0 + $1.duration }
        let budget = min(72, max(14, Int(ceil(total / 146))))
        let (coarseCandidates, blocks) = try await highlightMotion(url, ranges: ranges, table: table, turns: turns,
                                                                  cache: cache, collectWindows: true) {
            await progress(0.58 * $0)
        }
        var windows: [AnalysisRange] = []
        var selectedBuckets: [Int: Int] = [:]
        let ranked = coarseCandidates.sorted { $0.strength == $1.strength ? $0.range.start < $1.range.start : $0.strength > $1.strength }
        for candidate in ranked {
            if windows.count >= budget { break }
            let bucket = Int((candidate.range.start + candidate.range.end) / 64)
            guard (selectedBuckets[bucket] ?? 0) < 2,
                  !windows.contains(where: { candidate.range.start < $0.end && $0.start < candidate.range.end }) else { continue }
            selectedBuckets[bucket, default: 0] += 1
            windows.append(candidate.range)
        }
        windows.sort { $0.start < $1.start }
        let inspected = windows.reduce(0) { $0 + $1.duration }
        guard let lastWindow = windows.last else {
            return HighlightSearchResult(clips: [], inspectedDuration: 0, reusedBlocks: blocks.reused)
        }
        let audio: RallyDetector.AudioEvidence
        do {
            audio = try await RallyDetector.analyzeEvidence(url, duration: lastWindow.end,
                                                            sensitivity: sensitivity, ranges: windows, capturesReactions: true) {
                await progress(0.58 + 0.08 * $0)
            }
        } catch MediaError.noAudio {
            audio = RallyDetector.AudioEvidence()
        }
        let seeds = windows.map { range in
            let hits = audio.softImpacts[audio.softImpacts.firstIndex(atOrAfter: range.start, by: \.self)...]
                .prefix { $0 <= range.end }
            return Rally(start: range.start, end: range.end, score: 0, impulseCount: hits.count,
                         detectedImpacts: Array(hits))
        }
        let detail = try await reviewConfirmedRallies(url, rallies: seeds, table: table, turns: turns) {
            await progress(0.66 + 0.34 * $0)
        }
        let candidates = seeds.compactMap { seed -> Rally? in
            guard var found = detail[seed.id], let exchange = found.exchange else { return nil }
            let start = max(seed.start, exchange.start - 1.35)
            let end = min(seed.end, exchange.end + 1.25)
            found.reactionStrength = reactionBoost(audio.levels, at: exchange.end, in: AnalysisRange(start: seed.start, end: seed.end))
            return Rally(start: start, end: end, score: HighlightFocus.exchange.score(found) ?? 0,
                         impulseCount: seed.detectedImpacts.count { start <= $0 && $0 < end },
                         reviewSuggestion: found, motionEnd: exchange.end)
        }
        let ids = Set(HighlightFocus.allCases.flatMap { focus in
            candidates.compactMap { clip -> (id: UUID, start: Double, score: Double)? in
                guard let evidence = clip.reviewSuggestion, let score = focus.score(evidence) else { return nil }
                return (clip.id, clip.start, score)
            }.sorted { $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score }.prefix(24).map(\.id)
        })
        return HighlightSearchResult(clips: candidates.filter { ids.contains($0.id) }.sorted { $0.start < $1.start },
                                     inspectedDuration: inspected, reusedBlocks: blocks.reused)
    }

    static func prepareHighlightIndex(_ url: URL, ranges: [AnalysisRange], table: TableCorners, turns: Int, cache: URL,
                                          progress: @escaping @Sendable (Double) async -> Void) async throws -> HighlightScanCount {
        try await highlightMotion(url, ranges: ranges, table: table, turns: turns, cache: cache,
                                  collectWindows: false, progress: progress).1
    }

    struct HighlightMotionBlock {
        let end: Double
        let read: AnalysisRange
        let cacheName: String
        let fullCacheName: String
    }

    static func highlightMotionBlock(at start: Double, in scope: AnalysisRange, duration: Double) -> HighlightMotionBlock {
        let blockDuration = 48.0
        let number = Int(start / blockDuration)
        let blockStart = Double(number) * blockDuration
        let blockEnd = blockStart + blockDuration
        let full = AnalysisRange(start: max(0, blockStart - 7), end: min(duration, blockEnd + 7))
        let read = AnalysisRange(start: max(scope.start, full.start), end: min(scope.end, full.end))
        let fullName = "\(number).json"
        // A partial scan can reuse a full block, but must never replace one in the shared cache.
        let name = read == full ? fullName : "\(number)-\(read.start.bitPattern)-\(read.end.bitPattern).json"
        return HighlightMotionBlock(end: min(scope.end, blockEnd), read: read, cacheName: name, fullCacheName: fullName)
    }

    private static func highlightMotion(_ url: URL, ranges: [AnalysisRange], table: TableCorners, turns: Int,
                                        cache: URL?, collectWindows: Bool,
                                        progress: @escaping @Sendable (Double) async -> Void) async throws
        -> ([(range: AnalysisRange, strength: Double)], HighlightScanCount) {
        guard let layout = table.rotated(turns).layout else { throw MediaError.unsupportedHighlightView }
        let regions = layout.exchangeBounds.isEmpty ? layout.playerBounds : layout.exchangeBounds
        guard regions.count == 2 else { throw MediaError.unsupportedHighlightView }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration).seconds
        guard size.width > 0, size.height > 0, duration.isFinite, duration > 0 else { throw MediaError.cannotTrackVideo }
        let display = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: 0).rotated(turns).orientation
        let transform = DisplayTransform(source: size, rotation: display)
        var folder: URL?
        if let cache {
            do { folder = try highlightCacheFolder(url, table: table, turns: turns, cache: cache) }
            catch where collectWindows { folder = nil }
        }
        let scopes: [AnalysisRange]
        if ranges.isEmpty {
            scopes = [AnalysisRange(start: 0, end: duration)]
        } else {
            scopes = AnalysisRange.merged(ranges.compactMap { range in
                let start = max(0, range.start), end = min(duration, range.end)
                return start < end ? AnalysisRange(start: start, end: end) : nil
            })
        }
        let total = scopes.reduce(0) { $0 + $1.duration }
        var candidates: [(range: AnalysisRange, strength: Double)] = []
        var scanned = 0.0
        var counts = HighlightScanCount()
        for scope in scopes {
            var start = scope.start
            while start < scope.end {
                try Task.checkCancellation()
                let block = highlightMotionBlock(at: start, in: scope, duration: duration)
                let file = folder?.appending(path: block.cacheName)
                let stored = folder.flatMap { folder in
                    let cacheNames = block.cacheName == block.fullCacheName ? [block.cacheName] : [block.fullCacheName, block.cacheName]
                    return cacheNames.lazy.compactMap { name -> [PlayerMotion]? in
                        guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
                        return try? JSONDecoder().decode([PlayerMotion].self, from: data)
                    }.first
                }
                let samples: [PlayerMotion]
                if let stored {
                    samples = stored
                    counts.reused += 1
                } else {
                    samples = try readVideo(asset, track: track, start: block.read.start,
                                            end: block.read.end, search: layout.searchBounds,
                                            transform: transform, exchangePlayers: regions, trackBall: false,
                                            motionInterval: 1.0 / 6, sampleSize: 240).exchangeMotion
                    if let file {
                        do {
                            try JSONEncoder().encode(samples).write(to: file, options: .atomic)
                            counts.indexed += 1
                        } catch where collectWindows { }
                    }
                }
                if collectWindows {
                    let local = samples.filter { scope.start <= $0.time && $0.time < scope.end }
                    candidates += highlightWindows(in: local, within: scope, start: start, end: block.end)
                }
                scanned += block.end - start
                await progress(scanned / max(0.001, total))
                start = block.end
            }
        }
        return (candidates, counts)
    }

    private static func highlightCacheFolder(_ url: URL, table: TableCorners, turns: Int, cache: URL) throws -> URL {
        let source = url.resolvingSymlinksInPath().standardizedFileURL
        let metadata = try FileManager.default.attributesOfItem(atPath: source.path)
        let modified = metadata[.modificationDate] as? Date
        guard let modified, let size = metadata[.size] as? NSNumber else { throw MediaError.cannotTrackVideo }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let signature = "highlight-motion-v1|\(source.path)|\(size)|\(modified.timeIntervalSinceReferenceDate)|" +
            "\(metadata[.systemFileNumber] ?? "")|\(turns)|"
        var identity = Data(signature.utf8)
        identity.append(try encoder.encode(table))
        let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        let folder = cache.appending(path: digest, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func reactionBoost(_ levels: [RallyDetector.AudioLevel], at finish: Double, in window: AnalysisRange) -> Double {
        func average(from start: Double, to end: Double) -> Double? {
            let index = levels.firstIndex(atOrAfter: max(window.start, start), by: \.time)
            let bins = levels[index...].prefix { $0.time < min(window.end, end) }
            guard bins.count >= 4 else { return nil }
            return Double(bins.reduce(0) { $0 + $1.decibels }) / Double(bins.count)
        }
        guard let before = average(from: finish - 2, to: finish - 0.4),
              let after = average(from: finish + 0.18, to: finish + 1.4) else { return 0 }
        return min(1.5, max(0, (after - before - 3) / 6))
    }

    private static func highlightWindows(in movement: [PlayerMotion], within scope: AnalysisRange,
                                         start: Double, end: Double) -> [(range: AnalysisRange, strength: Double)] {
        let firstCenter = max(scope.start + 1.5, start)
        return stride(from: firstCenter, to: end, by: 2.5).compactMap { center in
            let from = center - 2.45
            let active = movement[movement.firstIndex(atOrAfter: from, by: \.time)...]
                .prefix { $0.time <= center + 2.45 }
            let near = active.filter { $0.near >= 0.057 }
            let far = active.filter { $0.far >= 0.046 }
            let paired = near.count { sample in far.contains { abs($0.time - sample.time) <= 0.34 } }
            guard paired >= 5, far.count >= 4, let first = near.first, let last = near.last,
                  last.time - first.time >= 1.25 else { return nil }
            let nearPeak = near.map(\.near).max() ?? 0
            let farPeak = far.map(\.far).max() ?? 0
            guard nearPeak >= 0.094, farPeak >= 0.065 else { return nil }
            let strength = Double(paired) + Double(min(near.count, far.count)) * 0.4 +
                min(nearPeak, 0.25) * 10 + min(farPeak, 0.20) * 15
            return (AnalysisRange(start: max(scope.start, center - 5.1), end: min(scope.end, center + 4.9)), strength)
        }
    }

    static func reviewConfirmedRallies(
        _ url: URL, rallies: [Rally], table: TableCorners, turns: Int,
        refinePointReasons: Bool = false, automaticReview: Bool = false,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [UUID: RallyReviewSuggestion] {
        guard let layout = table.rotated(turns).layout, !rallies.isEmpty else { return [:] }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await track.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let display = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: 0).rotated(turns).orientation
        let transform = DisplayTransform(source: size, rotation: display)
        let total = rallies.reduce(0) { $0 + $1.duration }
        var completed = 0.0
        var results: [UUID: RallyReviewSuggestion] = [:]
        for rally in rallies {
            try Task.checkCancellation()
            let initial = layout
            let net = automaticReview ? NetReview(corners: table.rotated(turns), layout: initial,
                                                   transform: transform, start: rally.pointTime - 2.5) : nil
            let regions = initial.exchangeBounds.isEmpty ? initial.playerBounds : initial.exchangeBounds
            let video = try readVideo(asset, track: track, start: rally.start, end: rally.end,
                                      search: initial.searchBounds, transform: transform,
                                      exchangePlayers: regions, sampleSize: automaticReview ? 1100 : 680,
                                      transientStart: automaticReview || refinePointReasons ? rally.end - 3.6 : nil,
                                      netReview: net)
            let layout = net?.layout ?? initial
            let traced = video.traces.flatMap { rallySignals(in: $0, table: layout) }
            let signals = (traced + additionalCrossings(in: video.flights, table: layout, existing: traced))
                .filter { $0.time <= rally.endWithoutReaction }
                .sorted { $0.time < $1.time }
            let expected = rally.visualVerified || rally.motionEnd != nil || rally.lastImpact != nil ? rally.pointTime : nil
            let finishes = video.traces.compactMap { visibleFinish(in: $0, table: layout, near: expected) }
                .filter { $0.time <= min(rally.end, rally.endWithoutReaction + 0.45) &&
                    $0.time >= max(rally.start, (expected ?? rally.endWithoutReaction) - 1.1) }
            let finish = Set(finishes.map(\.winner)).count == 1
                ? finishes.min { abs($0.time - (expected ?? rally.endWithoutReaction)) < abs($1.time - (expected ?? rally.endWithoutReaction)) }
                : nil
            let stroke = finish.flatMap { ending in
                signals.first { $0.kind == .serve && $0.time < ending.time }.flatMap {
                    lossStage(in: signals, from: $0.time, to: ending.time)
                }
            }
            let exchange = reviewExchange(in: rally, signals: signals, movement: video.exchangeMotion)
            let passes = exchange.map { span in
                signals.filter { $0.kind == .crossing && $0.fromSide != nil && span.start <= $0.time && $0.time <= span.end }
            } ?? []
            let fastPasses = zip(passes, passes.dropFirst()).count { first, second in
                let gap = second.time - first.time
                return (0.14...0.46).contains(gap) && first.fromSide != second.fromSide
            }
            let deepReturn = exchange.map { span in
                video.traces.contains { trace in
                    let returns = rallySignals(in: trace, table: layout).filter { $0.kind == .crossing }
                    return trace.contains { sample in
                        guard span.start <= sample.time, sample.time < span.end else { return false }
                        let side = layout.side(at: sample.point)
                        return layout.crossedEnd(sample.point, side: side) && returns.contains {
                            $0.fromSide == side && (0.10...0.60).contains($0.time - sample.time)
                        }
                    }
                }
            }
            let restart = suspectedRestart(in: rally, signals: signals, movement: video.exchangeMotion)
            let serves = Set(signals.filter { signal in
                // A later return can also resemble a launch. Only use early, uncontested serves.
                signal.kind == .serve && signal.time <= rally.start + (automaticReview ? 2.4 : 3.3) &&
                    (!automaticReview || !signals.contains { $0.kind == .crossing && $0.time < signal.time - 0.15 })
            }.compactMap(\.fromSide))
            var ending = restart == nil ? rallyEnding(in: video.traces, table: layout, rally: rally, signals: signals) : nil
            if refinePointReasons, restart == nil, ending?.strokes == nil, max(size.width, size.height) > 840 {
                let start = max(rally.start, rally.pointTime - 2.65)
                let end = min(rally.end, rally.endWithoutReaction + 0.42)
                if end - start >= 0.5,
                   let fine = try? readVideo(asset, track: track, start: start, end: end, search: layout.searchBounds,
                                             transform: transform, sampleSize: 1100) {
                    // Read only the finish at higher resolution. Combine the earlier
                    // serve with the sharper terminal trace without counting passes twice.
                    let fineSignals = combinedSignals(traces: fine.traces, flights: fine.flights, table: layout)
                    let boundary = start + 0.30
                    let merged = (signals.filter { $0.time < boundary } + fineSignals.filter { $0.time >= boundary })
                        .sorted { $0.time < $1.time }
                    if let sharper = rallyEnding(in: fine.traces, table: layout, rally: rally, signals: merged) {
                        if let coarse = ending, coarse.kind != sharper.kind || coarse.hitter != sharper.hitter {
                            ending = nil
                        } else {
                            ending = sharper
                        }
                    }
                }
            }
            try Task.checkCancellation()
            var verified: RallyEndingEvidence?
            if restart == nil, let contact = net?.finish(near: rally.pointTime),
               contact.time > rally.start + 0.65,
               // In an oblique view crossing the image centre does not mean clearing
               // the net. Require a trace through the actual net before the reaction.
               !traced.contains(where: { $0.kind == .crossing && $0.time > contact.time + 0.22 &&
                   $0.time <= rally.endWithoutReaction }),
               !finishes.contains(where: { $0.time >= contact.time - 0.15 && $0.winner != contact.winner }),
               ending.map({ $0.time < contact.time - 0.15 || $0.winner == contact.winner }) ?? true {
                var combined = contact
                if let trace = ending, trace.kind == .net, trace.hitter == contact.hitter,
                   abs(contact.time - trace.time) <= 0.20 {
                    combined.strokes = trace.strokes
                    combined.server = trace.server
                }
                verified = combined
                ending = combined
            }
            let cue = (automaticReview || refinePointReasons) && restart == nil &&
                verified == nil && finish == nil && ending == nil
                ? finishCue(paths: video.traces + video.flights + video.transients,
                            table: layout, rally: rally, signals: signals) : nil
            if (automaticReview || refinePointReasons), restart == nil, var terminal = ending,
               let bounds = layout.strokeBounds, rally.reconstruction?.trajectoryGaps?.isEmpty != false {
                let contacts = strokeContacts(paths: video.traces + video.flights + video.transients,
                                              table: layout, rally: rally, ending: terminal)
                for (side, ball) in contacts {
                    let window = AnalysisRange(start: max(rally.start, ball.time - 0.20),
                                               end: min(rally.end, ball.time + 0.20))
                    let frames = try await recheckPoses(asset, track: track, window: window, bounds: bounds, display: display)
                    let hand = ServeActivityDetector.strokePosition(in: frames, bounds: bounds, side: side, ball: ball)
                    if side == terminal.hitter { terminal.finalHand = hand }
                    else { terminal.priorHand = hand }
                }
                ending = terminal
            }
            results[rally.id] = RallyReviewSuggestion(exchange: exchange, finish: verified?.time ?? finish?.time,
                                                       winnerEnd: verified?.winner ?? finish?.winner, lastCrossing: verified == nil ? stroke : nil,
                                                       restart: restart, fastPasses: fastPasses, deepReturn: deepReturn,
                                                       ending: ending, observedServer: serves.count == 1 ? serves.first : nil,
                                                       verifiedNet: verified == nil ? nil : true, cue: cue)
            completed += rally.duration
            await progress(completed / total)
        }
        return results
    }

    // Locate the outgoing ball just after contact. A net crossing alone
    // cannot identify which arm struck it. Reject competing tracks.
    static func strokeContacts(paths: [[BallSample]], table: TableLayout, rally: Rally,
                               ending: RallyEndingEvidence) -> [(MatchSide, BallSample)] {
        var launches: [(MatchSide, BallSample)] = []
        for path in paths where path.count >= 5 {
            for i in 0..<(path.count - 4) {
                let first = path[i], last = path[i + 4]
                guard first.time >= rally.start, last.time <= ending.time + 0.04,
                      ending.time - first.time <= 1.65, (0.055...0.26).contains(last.time - first.time),
                      table.netDistance(first.point) >= 0.24 * table.length else { continue }
                let side = table.side(at: first.point)
                let sign: CGFloat = side == .left ? 1 : -1
                let samples = path[i...i + 4]
                guard table.travel(from: first.point, to: last.point) * sign >= 0.16 * table.length,
                      samples.contains(where: { table.contains($0.point, margin: table.length * 0.18) }),
                      zip(samples, samples.dropFirst()).allSatisfy({ a, b in
                          (0.001...0.08).contains(b.time - a.time) &&
                          table.travel(from: a.point, to: b.point) * sign > 0
                      }) else { continue }
                launches.append((side, first))
                break
            }
        }
        func contact(_ side: MatchSide, before time: Double) -> BallSample? {
            let matches = launches.filter { $0.0 == side && (0.09...0.85).contains(time - $0.1.time) }.map(\.1)
            guard let hit = matches.min(by: { $0.time < $1.time }),
                  matches.allSatisfy({ $0.time - hit.time < 0.12 &&
                      abs($0.point.y - hit.point.y) < 0.14 * table.frameAspect * table.length }) else { return nil }
            return hit
        }
        guard let last = contact(ending.hitter, before: ending.time) else { return [] }
        var result = [(ending.hitter, last)]
        if ending.kind != .unreturned, let prior = contact(ending.hitter.opposite, before: last.time),
           last.time - prior.time >= 0.22 { result.append((ending.hitter.opposite, prior)) }
        return result
    }

    private static func rallyEnding(in traces: [[BallSample]], table: TableLayout, rally: Rally,
                                    signals: [RallySignal]) -> RallyEndingEvidence? {
        let limit = min(rally.end, rally.endWithoutReaction + 0.40)
        let near = rally.pointTime
        let earliest = max(rally.start, near - (rally.isAutomatic ? 1.15 : 1.65))
        let endings = traces.compactMap { trace -> RallyEndingEvidence? in
            terminalEvidence(in: trace, table: table, from: earliest, through: limit)
        }
        guard let endpoint = endings.min(by: { abs($0.time - near) < abs($1.time - near) }),
              endings.allSatisfy({ $0.kind == endpoint.kind && $0.hitter == endpoint.hitter }),
              !signals.contains(where: { $0.kind == .crossing && $0.time > endpoint.time + 0.17 && $0.time <= limit }) else { return nil }
        var result = endpoint
        if let serve = signals.first(where: { $0.kind == .serve && $0.time < endpoint.time }), let side = serve.fromSide,
           serve.time - rally.start <= 3.8,
           !signals.contains(where: { $0.kind == .crossing && $0.time < serve.time - 0.15 }),
           !signals.contains(where: { $0.kind == .serve && $0.time > serve.time + 0.28 && $0.time < endpoint.time }),
           let crossings = rallyCrossings(in: signals, from: serve.time, to: endpoint.time),
           let first = crossings.first, let last = crossings.last, first.side == side,
           first.time - serve.time <= 1.05, endpoint.time - last.time <= 1.18 {
            let matches = endpoint.kind == .net ? last.side.opposite == endpoint.hitter : last.side == endpoint.hitter
            if matches {
                result.strokes = crossings.count + (endpoint.kind == .net ? 1 : 0)
                result.server = side
            }
        }
        return result
    }

    // For playback only. A visible path can locate the last shot even
    // when neither the return nor the winner can be established.
    static func finishCue(paths: [[BallSample]], table: TableLayout, rally: Rally,
                          signals: [RallySignal]) -> RallyFinishCue? {
        let lower = max(rally.start, rally.end - 3.4)
        let upper = rally.end
        guard upper > lower else { return nil }
        var passes: [(time: Double, side: MatchSide)] = []
        var terminals: [RallyEndingEvidence] = []
        for path in paths where path.count >= 6 {
            guard let last = path.last, last.time >= lower, let first = path.first, first.time < upper else { continue }
            let offset = passes.count
            for i in 2..<(path.count - 2) {
                let time = path[i].time
                guard lower <= time, time < upper,
                      let side = crossingSide(in: path, at: i, table: table) else { continue }
                let span = path[(i - 2)...(i + 2)]
                let direction: CGFloat = side == .left ? 1 : -1
                guard direction * table.travel(from: path[i - 2].point, to: path[i + 2].point) >= table.length * 0.13,
                      zip(span, span.dropFirst()).allSatisfy({ a, b in
                          b.time - a.time <= 0.12 && direction * table.travel(from: a.point, to: b.point) > 0
                      }) else { continue }
                passes.append((time, side))
            }
            if let e = terminalEvidence(in: path, table: table, from: lower, through: upper),
               e.kind == .net || passes[offset...].contains(where: {
                   $0.side == e.hitter && (0.06...0.85).contains(e.time - $0.time)
               }) {
                terminals.append(e)
            }
        }
        let observed = signals.filter { $0.kind == .crossing && lower <= $0.time && $0.time < upper }
        if let end = terminals.max(by: { $0.time < $1.time }),
           !passes.contains(where: { $0.time > end.time + 0.18 }),
           !observed.contains(where: { $0.time > end.time + 0.18 }),
           terminals.allSatisfy({ end.time - $0.time > 0.35 || ($0.kind == end.kind && $0.hitter == end.hitter) }) {
            return RallyFinishCue(time: end.time, kind: end.kind)
        }
        guard let last = passes.max(by: { $0.time < $1.time }),
              !observed.contains(where: { $0.time > last.time + 0.18 }),
              !passes.contains(where: { last.time - $0.time < 0.14 && $0.side != last.side }),
              passes.contains(where: { $0.side != last.side && (0.20...1.20).contains(last.time - $0.time) })
        else { return nil }
        return RallyFinishCue(time: last.time, kind: nil)
    }

    static func terminalEvidence(in samples: [BallSample], table: TableLayout, from start: Double,
                                 through end: Double) -> RallyEndingEvidence? {
        guard samples.count >= 11, let last = samples.last else { return nil }
        let length = table.length
        if let finish = visibleFinish(in: samples, table: table, near: nil), (start...end).contains(finish.time) {
            return RallyEndingEvidence(kind: .unreturned, time: finish.time, hitter: finish.winner)
        }
        for index in stride(from: samples.count - 5, through: 4, by: -1) {
            let impact = samples[index]
            guard (start...end).contains(impact.time), table.contains(impact.point),
                  table.netDistance(impact.point) <= length * 0.045 else { continue }
            let before = samples[index - 4], after = samples[index + 4]
            let side = table.side(at: impact.point)
            let towardNet: CGFloat = side == .left ? 1 : -1
            let around = samples[(index - 4)...(index + 4)]
            guard around.allSatisfy({ table.side(at: $0.point) == side }),
                  continuousTrack(around, gap: 0.075),
                  impact.time - before.time <= 0.26, after.time - impact.time <= 0.26,
                  towardNet * table.travel(from: before.point, to: impact.point) >= length * 0.11,
                  towardNet * table.travel(from: impact.point, to: after.point) <= -length * 0.065,
                  table.drops(from: impact.point, to: after.point),
                  last.time - impact.time <= 0.7 || table.side(at: last.point) == side else { continue }
            return RallyEndingEvidence(kind: .net, time: impact.time, hitter: side)
        }
        guard let crossing = samples.indices.dropFirst(4).dropLast(6).last(where: {
            crossingSide(in: samples, at: $0, table: table) != nil
        }) else { return nil }
        let receiver = table.side(at: samples[crossing].point)
        let direction: CGFloat = receiver == .right ? 1 : -1
        let origin = samples[crossing]
        guard let exit = samples[(crossing + 5)...].firstIndex(where: { table.crossedEnd($0.point, side: receiver) }),
              (start...end).contains(samples[exit].time),
              (0.16...0.55).contains(samples[exit].time - origin.time) else { return nil }
        let flight = samples[crossing...exit]
        guard continuousTrack(flight, gap: 0.055), flight.count(where: { table.contains($0.point) }) >= 4,
              direction * table.travel(from: origin.point, to: samples[exit].point) >= length * 0.40,
              table.drops(from: origin.point, to: samples[exit].point),
              zip(flight, flight.dropFirst()).allSatisfy({ first, second in
                  direction * table.travel(from: first.point, to: second.point) > 0 &&
                      table.tableVerticalChange(from: first.point, to: second.point) >= -length * 0.006
              }) else { return nil }
        return RallyEndingEvidence(kind: .long, time: samples[exit].time, hitter: receiver.opposite)
    }

    private static func continuousTrack(_ samples: ArraySlice<BallSample>, gap: Double) -> Bool {
        zip(samples, samples.dropFirst()).allSatisfy { $1.time - $0.time <= gap }
    }

    private static func suspectedRestart(in rally: Rally, signals: [RallySignal], movement: [PlayerMotion]) -> Double? {
        signals.first { serve in
            let cut = serve.time - 0.8
            guard serve.kind == .serve, cut >= rally.start + 1.3, serve.time < rally.end - 0.4,
                  signals.contains(where: { $0.kind == .crossing && $0.time < serve.time - 0.95 }),
                  signals.contains(where: { $0.kind == .crossing && (0.05...1.1).contains($0.time - serve.time) }),
                  !signals.contains(where: { $0.kind == .crossing && (0.12...0.85).contains(serve.time - $0.time) }) else { return false }
            let reset = movement.filter { (0.45...0.85).contains(serve.time - $0.time) }
            return reset.count >= 3 && reset.allSatisfy { $0.near < 0.035 && $0.far < 0.045 }
        }.map { $0.time - 0.8 }
    }

    private static func reviewExchange(in rally: Rally, signals: [RallySignal], movement: [PlayerMotion]) -> AnalysisRange? {
        let crossings = signals.filter { $0.kind == .crossing && $0.fromSide != nil }
        var runs: [[RallySignal]] = []
        var run: [RallySignal] = []
        for crossing in crossings {
            if let last = run.last {
                let gap = crossing.time - last.time
                if gap < 0.15 { continue }
                if last.fromSide == crossing.fromSide || gap > 1.25 {
                    runs.append(run)
                    run = []
                }
            }
            run.append(crossing)
        }
        if !run.isEmpty { runs.append(run) }
        if let run = runs.filter({ $0.count >= 5 }).max(by: { $0.count < $1.count }),
           let first = run.first, let last = run.last, last.time - first.time >= 1.25 {
            return AnalysisRange(start: max(rally.start, first.time - 0.45),
                                 end: min(rally.end, last.time + 0.55))
        }
        let supported = exchangeWindows(movement: movement.filter { $0.time <= rally.endWithoutReaction },
                                        near: 0.080, far: 0.072, minimum: 2.7).compactMap { window -> AnalysisRange? in
            let passes = crossings.filter { window.start - 0.15 <= $0.time && $0.time <= window.end + 0.15 }
            let hits = rally.detectedImpacts.filter { window.start <= $0 && $0 <= window.end }
            guard distinctTimes(passes, kind: .crossing, separation: 0.18).count >= 2,
                  Set(passes.compactMap(\.fromSide)).count == 2, hits.count >= 4,
                  let first = hits.first, let last = hits.last, last - first >= 1.25 else { return nil }
            let lastVisible = passes.last { $0.time <= last + 0.45 }?.time ?? last
            return AnalysisRange(start: max(rally.start, window.start - 0.3),
                                 end: min(rally.end, window.end + 0.45, max(last, lastVisible) + 0.65))
        }
        return supported.max { $0.duration < $1.duration }
    }

    static func findRallies(
        _ url: URL,
        duration: Double,
        ranges: [AnalysisRange],
        audio: [Rally],
        softImpacts: [Double] = [],
        table: TableCorners,
        gameStarts: [Double] = [],
        openingServes: [Double] = [],
        rallyGap: Double = RallyDetector.defaultRallyGap,
        visualStarts: Bool = false,
        checkingShortRallies: Bool = false,
        addIsolatedExchanges: Bool = false,
        turns: Int = 0,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Rally] {
        guard let layout = table.rotated(turns).layout else { return audio }
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await video.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let display = VideoGeometry(naturalSize:size,orientation:orientation,frameRate:0).rotated(turns).orientation
        let transform = DisplayTransform(source:size,rotation:display)
        let serveBounds: ServePoseBounds?
        if visualStarts {
            guard let bounds = layout.poseBounds else { throw MediaError.unsupportedServeView }
            serveBounds = bounds
        } else {
            serveBounds = nil
        }
        let scopes = analysisScopes(duration: duration, ranges: ranges, gameStarts: gameStarts)
        let total = scopes.reduce(0) { $0 + $1.duration }
        var elapsed = 0.0
        var result: [Rally] = []
        let playerBounds = softImpacts.isEmpty && openingServes.isEmpty && !visualStarts && !checkingShortRallies ? [] : layout.playerBounds
        let exchangeBounds = layout.exchangeBounds
        let fartherExchangeBounds = checkingShortRallies ? [] : layout.fartherExchangeBounds
        for scope in scopes {
            let opening = openingServes.first { scope.start <= $0 && $0 < scope.end }
            var signals: [RallySignal] = []
            var movement: [PlayerMotion] = []
            var exchangeMotion: [PlayerMotion] = []
            var fartherExchangeMotion: [PlayerMotion] = []
            var start = scope.start
            while start < scope.end {
                try Task.checkCancellation()
                let end = min(scope.end, start + 16)
                // Read across the batch boundary so launches and exits there are still visible.
                let batch = try readVideo(asset, track: video, start: max(scope.start, start - 1.6),
                                          end: min(scope.end, end + 1.6), search: layout.searchBounds,
                                          transform: transform, players: playerBounds,
                                          exchangePlayers: exchangeBounds,
                                          fartherExchangePlayers: fartherExchangeBounds,
                                          trackBall: !exchangeBounds.isEmpty || !visualStarts || opening.map { start < $0 + 30 } == true)
                movement += batch.movement.filter { start <= $0.time && $0.time < end }
                exchangeMotion += batch.exchangeMotion.filter { start <= $0.time && $0.time < end }
                fartherExchangeMotion += batch.fartherExchangeMotion.filter { start <= $0.time && $0.time < end }
                let detected = combinedSignals(traces: batch.traces, flights: batch.flights, table: layout)
                signals.append(contentsOf: detected.filter { start <= $0.time && $0.time < end })
                elapsed += end - start
                let motionFraction = visualStarts ? 0.30 : 1
                await progress(min(1, (elapsed - (end - scope.start) * (1 - motionFraction)) / total))
                start = end
            }
            let sound = audio.filter { scope.start <= $0.start && $0.end <= scope.end }
            let localImpacts = softImpacts[softImpacts.firstIndex(atOrAfter: scope.start, by: \.self)...]
                .prefix { $0 < scope.end }
            let detected: [Rally]
            if let serveBounds {
                let before = elapsed - scope.duration
                let poses = try await ServeActivityDetector.readPoses(asset, track: video, scope: scope,
                                                                     bounds: serveBounds, display:display) { fraction in
                    await progress(min(1, (before + scope.duration * (0.30 + 0.70 * fraction)) / total))
                }
                detected = ServeActivityDetector.find(poses: poses, movement: movement, sound: Array(localImpacts),
                                                      scope: scope, bounds: serveBounds)
            } else {
                let activity = PlayerActivity(movement)
                let combined = combineRallies(signals: signals, audio: sound, scope: scope, rallyGap: rallyGap,
                                              activity: activity, softImpacts: localImpacts)
                let covered = reviewCoverage(combined, scope: scope, signals: signals, movement: movement,
                                             softImpacts: localImpacts)
                let recovered = recoverVisualGaps(covered, scope: scope, signals: signals,
                                                  movement: movement, softImpacts: localImpacts)
                let complete = recoverAfterPreparation(recovered, signals: signals, movement: movement,
                                                       softImpacts: localImpacts, scope: scope)
                let split = splitAtVisualResets(complete, signals: signals, movement: movement)
                let checked = checkUnverifiedCuts(split, scope: scope, signals: signals,
                                                 movement: movement, softImpacts: localImpacts)
                detected = repairAdjacentAudioCuts(checked, scope: scope, signals: signals,
                                                    movement: movement, softImpacts: localImpacts)
            }
            let candidates: [Rally]
            var markedOpeningClips: [Rally] = []
            if checkingShortRallies, let opening {
                let alreadyDetected = Set(detected.map(\.id))
                markedOpeningClips = recoverMarkedOpening(detected, at: opening, scope: scope, signals: signals, movement: movement)
                    .filter { !alreadyDetected.contains($0.id) }
            }
            if let exchanges = recoverExchanges(in: scope, movement: exchangeMotion, signals: signals,
                                                impacts: Array(localImpacts), detected: detected, keepShortEvidence: checkingShortRallies) {
                candidates = exchanges
            } else if !checkingShortRallies, let opening {
                candidates = recoverMarkedOpening(detected, at: opening, scope: scope, signals: signals, movement: movement)
            } else {
                candidates = detected
            }
            let accepted: [Rally]
            if checkingShortRallies {
                accepted = candidates
            } else {
                let withServe = restoreServeStarts(candidates, scope: scope, signals: signals, movement: movement,
                                                   softImpacts: localImpacts)
                let split = splitExchangesAtReset(withServe, signals: signals, movement: fartherExchangeMotion)
                let joined = joinInterruptedExchangeCuts(split, signals: signals, movement: movement)
                let complete = recoverExchangeTails(joined, scope: scope, signals: signals, movement: movement)
                let withoutRetrieval = discardRetrieval(complete, signals: signals, players: movement)
                let checked = discardPreparationOnly(withoutRetrieval, signals: signals, players: movement)
                let wider = recoverFartherExchanges(checked, scope: scope, movement: fartherExchangeMotion,
                                                    players: movement, signals: signals, impacts: Array(localImpacts))
                let combined = preserveSupportedExchanges(detected, alongside: wider, scope: scope,
                                                          signals: signals, motion: fartherExchangeMotion,
                                                          impacts: localImpacts)
                let clear = combined.filter { !hasObstructedExchange($0, movement: movement) }
                let covered = discardRetrieval(clear, signals: signals, players: movement)
                let completed = if let opening {
                    keepMarkedOpening(covered, at: opening, scope: scope, signals: signals,
                                      players: movement, impacts: localImpacts)
                } else {
                    covered
                }
                let withLeadIns = restoreMotionLeadIns(completed, scope: scope, signals: signals, movement: movement)
                let preparation = softPreparationIDs(in: withLeadIns, signals: signals, movement: exchangeMotion)
                accepted = withLeadIns.filter { !preparation.contains($0.id) }
            }
            if checkingShortRallies {
                var visible = accepted.filter {
                    $0.visualVerified || $0.reviewSuggestion?.shortRally == true ||
                        (scope.duration >= 8 && $0.motionEnd != nil && $0.impulseCount >= 3)
                }
                for clip in markedOpeningClips {
                    guard !visible.contains(where: { min($0.end, clip.end) - max($0.start, clip.start) > 0.3 }) else { continue }
                    visible.append(clip)
                }
                let short = shortRallyCandidates(in: scope, opening: opening, signals: signals, movement: movement,
                                                 impacts: Array(localImpacts), existing: visible)
                visible += short
                if addIsolatedExchanges,
                   let isolated = recoverExchanges(in: scope, movement: exchangeMotion, signals: signals,
                                                   impacts: Array(localImpacts), detected: [],
                                                   keepShortEvidence: true, isolatedOnly: true) {
                    for clip in isolated where !visible.contains(where: {
                        min($0.end, clip.end) - max($0.start, clip.start) > 0.18
                    }) {
                        visible.append(clip)
                    }
                }
                result += visible
            } else {
                result += accepted
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    // A passer-by can activate both ends at different times as they cross the
    // frame. Require activity at both ends during at least one contact.
    static func hasObstructedExchange(_ clip: Rally, movement: [PlayerMotion]) -> Bool {
        guard !clip.visualVerified, let finish = clip.motionEnd, !clip.detectedImpacts.isEmpty else { return false }
        let local = localMovement(movement, from: clip.start, to: finish)
        let nearSweep = local.count { $0.near >= 0.42 && $0.far <= 0.06 }
        let farSweep = local.count { $0.far >= 0.38 && $0.near <= 0.035 }
        guard nearSweep >= 5 || (nearSweep >= 2 && farSweep >= 3) else { return false }
        return !clip.detectedImpacts.contains { time in
            localMovement(movement, from: time - 0.20, to: time + 0.20).contains {
                $0.near >= 0.035 && $0.far >= 0.078
            }
        }
    }

    // An isolated foreground movement can generate both a sound and false
    // net crossings. Keep the candidate when subsequent play is corroborated.
    private static func discardRetrieval(_ rallies: [Rally], signals: [RallySignal],
                                         players: [PlayerMotion]) -> [Rally] {
        rallies.filter { clip in
            guard clip.softAudioRecovery == true, !clip.visualVerified,
                  (2...4).contains(clip.impulseCount), let first = clip.detectedImpacts.first,
                  !signals.contains(where: { clip.start <= $0.time && $0.time <= clip.end && $0.kind != .crossing }),
                  localMovement(players, from: first - 0.24, to: first + 0.19).contains(where: {
                      $0.near >= 0.26 && $0.far <= 0.018
                  }) else { return true }
            return clip.detectedImpacts.dropFirst().contains { hit in
                localMovement(players, from: hit - 0.22, to: hit + 0.22).contains {
                    $0.near >= 0.050 && $0.far >= 0.10
                }
            } || localMovement(players, from: first + 0.28, to: clip.end).contains {
                $0.near >= 0.14 && $0.far >= 0.12
            }
        }
    }

    static func discardPreparationOnly(_ rallies: [Rally], signals: [RallySignal],
                                       players: [PlayerMotion]) -> [Rally] {
        rallies.enumerated().compactMap { index, clip in
            guard clip.softAudioRecovery == true, clip.motionEnd == nil, !clip.visualVerified,
                  (2...3).contains(clip.impulseCount), let first = clip.detectedImpacts.first,
                  let last = clip.detectedImpacts.last, last - first <= 0.36, first - clip.start >= 2.4,
                  rallies.indices.contains(index + 1) else { return clip }
            let next = rallies[index + 1]
            guard abs(next.start - clip.end) <= 0.11, next.impulseCount >= 3,
                  !signals.contains(where: { cue in
                      first - 0.50 <= cue.time && cue.time <= clip.end && cue.kind != .serve
                  }) else { return clip }
            let preparation = localMovement(players, from: first - 0.18, to: last + 0.22)
            guard preparation.count >= 5, preparation.allSatisfy({ $0.near < 0.076 }),
                  let nextContact = next.detectedImpacts.first,
                  (0.9...2.5).contains(nextContact - next.start),
                  signals.contains(where: { cue in
                      cue.kind == .crossing && nextContact <= cue.time && cue.time <= min(next.end, nextContact + 1.7)
                  }),
                  localMovement(players, from: nextContact, to: nextContact + 1.2)
                    .count(where: { $0.near >= 0.036 && $0.far >= 0.09 }) >= 6 else { return clip }
            return nil
        }
    }

    private static func shortRallyCandidates(in scope: AnalysisRange, opening: Double?, signals: [RallySignal],
                                             movement: [PlayerMotion], impacts: [Double], existing: [Rally]) -> [Rally] {
        let crossings = signals.filter { $0.kind == .crossing }.sorted { $0.time < $1.time }
        let serves = signals.filter { $0.kind == .serve }.map(\.time)
        let finishes = signals.filter { $0.kind == .finish }.map(\.time)
        let play = PlayerActivity(movement, nearFloor: 0.030, farFloor: 0.068)
        var clips: [Rally] = []
        for bout in play.bouts where (0.72...3.3).contains(bout.duration) {
            let local = localMovement(movement, from: bout.start - 0.3, to: bout.end + 0.3)
            guard !local.contains(where: { max($0.near, $0.far) > 0.43 }),
                  local.contains(where: { $0.near >= 0.043 }),
                  local.contains(where: { $0.far >= 0.105 }) else { continue }
            let inPlay = (max(scope.start, bout.start - 0.34))...(min(scope.end, bout.end + 0.30))
            let firstCrossing = crossings.first { inPlay.contains($0.time) }
            let serve = serves.last { bout.start - 0.85 <= $0 && $0 <= (firstCrossing?.time ?? bout.start + 0.2) }
            let finish = finishes.first { (firstCrossing?.time ?? bout.start) < $0 && $0 <= bout.end + 0.65 }
            let localHits = impacts.filter(inPlay.contains)
            let settled = localMovement(movement, from: bout.end + 0.28, to: bout.end + 0.76)
            let pause = settled.count(where: { $0.near < 0.032 && $0.far < 0.061 }) >= 3
            let twoSided = local.count { $0.near >= 0.035 && $0.far >= 0.072 }
            let nearMarkedServe = opening.map { abs($0 - bout.start) <= 1.55 } ?? false
            // A crossing plus a serve, a tracked finish, or contact during a short
            // exchange can support a one-shot point. Without a visible crossing,
            // require tightly timed contacts, motion at both ends, and a reset.
            let trackBacked = firstCrossing != nil && (
                (serve != nil && (finish != nil || !localHits.isEmpty || nearMarkedServe)) ||
                (finish != nil && pause && !localHits.isEmpty)
            )
            let shortContacts = (1...3).contains(localHits.count) && localHits.allSatisfy { $0 <= bout.start + 1.4 }
            let distinctContacts = zip(localHits, localHits.dropFirst()).contains { (0.22...0.75).contains($1 - $0) }
            let motionBacked = shortContacts && pause && twoSided >= (nearMarkedServe ? 3 : 6) &&
                local.contains { $0.far >= 0.14 } &&
                (nearMarkedServe || (distinctContacts && local.contains { $0.near >= 0.07 && $0.far >= 0.08 }))
            guard trackBacked || motionBacked else { continue }
            let point = max(finish ?? bout.end, firstCrossing?.time ?? bout.end)
            let lead = min(serve ?? bout.start, nearMarkedServe ? opening ?? bout.start : bout.start)
            let start = max(scope.start, lead - 1.12)
            let end = min(scope.end, point + 0.62)
            guard end - start >= 1.05,
                  !(existing + clips).contains(where: { min($0.end, end) - max($0.start, start) > 0.30 }) else { continue }
            clips.append(Rally(start: start, end: end, score: 0, impulseCount: localHits.count,
                               isHighlightCandidate: false, included: false, lastImpact: localHits.last,
                               detectedImpacts: localHits, reviewSuggestion: RallyReviewSuggestion(shortRally: true),
                               softAudioRecovery: true, motionEnd: point))
        }
        return clips
    }

    private static func localMovement(_ samples: [PlayerMotion], from start: Double, to end: Double) -> ArraySlice<PlayerMotion> {
        samples[samples.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
    }

    // Motion-based recovery can find a later return even when the serve and
    // first strokes were too quiet. Check the preceding gap after all sources
    // of candidates have been combined.
    static func restoreMotionLeadIns(_ rallies: [Rally], scope: AnalysisRange, signals: [RallySignal],
                                     movement: [PlayerMotion]) -> [Rally] {
        let ordered = signals.sorted { $0.time < $1.time }
        return rallies.enumerated().map { index, clip in
            let previousEnd = index > 0 ? rallies[index - 1].end : scope.start
            guard !clip.visualVerified, clip.softAudioRecovery == true, let finish = clip.motionEnd,
                  finish - clip.start >= 2.1, clip.start - previousEnd >= 3.2 else { return clip }
            let floor = max(previousEnd + 0.25, clip.start - 2.8)
            let cues = ordered[ordered.firstIndex(atOrAfter: floor, by: \.time)...]
                .prefix { $0.time <= clip.start + 0.42 }
            let crossings = cues.filter { $0.kind == .crossing && $0.fromSide != nil }
            let supported = crossings.filter { pass in
                !crossings.contains { abs($0.time - pass.time) < 0.115 && $0.fromSide != pass.fromSide } &&
                    localMovement(movement, from: pass.time - 0.20, to: pass.time + 0.22)
                        .count(where: { $0.near >= 0.036 && $0.far >= 0.082 }) >= 2
            }
            for first in supported {
                let start = max(floor, first.time - 0.64)
                guard clip.start - start >= 0.65,
                      !cues.contains(where: { first.time < $0.time && $0.kind != .crossing }) else { continue }
                let bridge = localMovement(movement, from: first.time, to: clip.start + 0.15)
                let engaged = bridge.count { $0.near >= 0.035 && $0.far >= 0.075 }
                guard bridge.count >= 8, engaged * 3 >= bridge.count * 2,
                      !localMovement(movement, from: start, to: first.time + 0.25)
                        .contains(where: { $0.near >= 0.22 && $0.far <= 0.025 }) else { continue }
                let alternates = supported.contains { middle in
                    (0.17...1.10).contains(middle.time - first.time) && middle.fromSide != first.fromSide &&
                        supported.contains { last in
                            (0.17...1.10).contains(last.time - middle.time) && last.fromSide == first.fromSide &&
                                last.time >= clip.start - 1.02
                        }
                }
                guard alternates else { continue }
                var recovered = clip
                recovered.start = start
                return recovered
            }
            return clip
        }
    }

    // Repeated sounds during a one-sided wait can resemble a short rally.
    // Keep the next clearly tracked exchange and discard the preceding wait.
    private static func softPreparationIDs(in rallies: [Rally], signals: [RallySignal],
                                           movement: [PlayerMotion]) -> Set<UUID> {
        let ordered = signals.sorted { $0.time < $1.time }
        return Set(zip(rallies, rallies.dropFirst()).compactMap { clip, next -> UUID? in
            guard clip.softAudioRecovery == true, !clip.visualVerified, clip.motionEnd == nil,
                  (2...5).contains(clip.detectedImpacts.count), (1.4...6.5).contains(clip.duration),
                  (0...2.25).contains(next.start - clip.end),
                  hasTrackedServeAndReturn(next, signals: ordered) else { return nil }

            let firstCue = ordered[ordered.firstIndex(atOrAfter: clip.start, by: \.time)...].first
            if let firstCue, firstCue.time <= clip.end { return nil }
            let contacts = clip.detectedImpacts.map { localMovement(movement, from: $0 - 0.18, to: $0 + 0.18) }
            guard contacts.allSatisfy({ $0.count >= 3 }) else { return nil }
            let farStill = contacts.allSatisfy { $0.allSatisfy { $0.far < 0.045 } }
            let nearStill = contacts.allSatisfy { $0.allSatisfy { $0.near < 0.035 } }
            let nearActive = contacts.contains { $0.contains { $0.near >= 0.055 } }
            let farActive = contacts.contains { $0.contains { $0.far >= 0.065 } }
            return (farStill && nearActive) || (nearStill && farActive) ? clip.id : nil
        })
    }

    private static func hasTrackedServeAndReturn(_ rally: Rally, signals: [RallySignal]) -> Bool {
        let local = signals[signals.firstIndex(atOrAfter: rally.start, by: \.time)...]
            .prefix { $0.time <= rally.pointTime }
        for serve in local where serve.kind == .serve {
            guard let side = serve.fromSide,
                  let flight = local.first(where: {
                      $0.kind == .crossing && $0.fromSide == side && (0.08...1.1).contains($0.time - serve.time)
                  }) else { continue }
            if local.contains(where: {
                $0.kind == .crossing && $0.fromSide == side.opposite && (0.19...1.6).contains($0.time - flight.time)
            }) { return true }
        }
        return false
    }

    private static func recoverFartherExchanges(_ rallies: [Rally], scope: AnalysisRange,
                                                movement: [PlayerMotion], players: [PlayerMotion], signals: [RallySignal],
                                                impacts: [Double]) -> [Rally] {
        guard let patches = recoverExchanges(in: scope, movement: movement, signals: signals,
                                              impacts: impacts, detected: [], isolatedOnly: true) else { return rallies }
        // A second region covers a far player who stands beyond the table edge.
        // It supplements uncovered exchanges without replacing the main cuts.
        var result = rallies
        for patch in patches {
            guard let finish = patch.motionEnd, patch.softAudioRecovery != true, patch.impulseCount > 0 else { continue }
            let index = result.firstIndex { $0.start > finish } ?? result.count
            let lower = index > 0 ? result[index - 1].end : scope.start
            let upper = index < result.count ? result[index].start : scope.end
            let start = max(lower, patch.start)
            guard patch.start >= lower - 0.20, patch.end <= upper + 0.20,
                  finish >= start + 1.35,
                  localMovement(players, from: start, to: finish).count(where: {
                      $0.near >= 0.045 && $0.far >= 0.07
                  }) >= 6 else { continue }
            var candidate = patch
            candidate.start = start
            candidate.end = min(upper, patch.end)
            guard candidate.end >= finish else { continue }
            candidate.softAudioRecovery = true
            candidate.detectedImpacts = patch.detectedImpacts.filter { candidate.start <= $0 && $0 <= finish }
            candidate.impulseCount = candidate.detectedImpacts.count
            candidate.lastImpact = candidate.detectedImpacts.last
            result.insert(candidate, at: index)
        }
        return recoverExchangesWithAlignedContacts(result, scope: scope, movement: movement, players: players,
                                                    signals: signals, impacts: impacts)
    }

    private static func recoverExchangesWithAlignedContacts(_ rallies: [Rally], scope: AnalysisRange,
                                                             movement: [PlayerMotion], players: [PlayerMotion],
                                                             signals: [RallySignal], impacts: [Double]) -> [Rally] {
        guard let patches = recoverExchanges(in: scope, movement: movement, signals: signals,
                                              impacts: impacts, detected: rallies) else { return rallies }
        var result = rallies
        for patch in patches {
            guard let finish = patch.motionEnd, patch.softAudioRecovery == true,
                  (3.5...7.25).contains(patch.duration) else { continue }
            let index = result.firstIndex { $0.start > finish } ?? result.count
            let lower = index > 0 ? result[index - 1].end : scope.start
            let upper = index < result.count ? result[index].start : scope.end
            guard lower - 0.20 <= patch.start, patch.end <= upper + 0.20,
                  hasAlignedContacts(patch.detectedImpacts, movement: movement, players: players) else { continue }
            var candidate = patch
            candidate.start = max(lower, patch.start)
            candidate.end = min(upper, patch.end)
            guard candidate.start < finish, finish < candidate.end else { continue }
            candidate.included = false
            result.insert(candidate, at: index)
        }
        return result
    }

    static func hasAlignedContacts(_ hits: [Double], movement: [PlayerMotion], players: [PlayerMotion]) -> Bool {
        let aligned = hits.filter { time in
            let tableEnds = localMovement(movement, from: time - 0.18, to: time + 0.18)
            let playerEnds = localMovement(players, from: time - 0.18, to: time + 0.18)
            return tableEnds.contains { $0.near >= 0.075 } && tableEnds.contains { $0.far >= 0.075 } &&
                playerEnds.contains { $0.near >= 0.036 } && playerEnds.contains { $0.far >= 0.075 }
        }
        return zip(aligned, aligned.dropFirst()).contains { (0.36...1.90).contains($1 - $0) }
    }

    private static func preserveSupportedExchanges(_ detected: [Rally], alongside rallies: [Rally],
                                                    scope: AnalysisRange, signals: [RallySignal],
                                                    motion: [PlayerMotion], impacts: ArraySlice<Double>) -> [Rally] {
        var result = rallies
        for clip in detected {
            guard let finish = clip.motionEnd, clip.softAudioRecovery == true,
                  (2.0...7.5).contains(clip.duration) else { continue }
            let index = result.firstIndex { $0.start > finish } ?? result.endIndex
            let prior = index > 0 ? result[index - 1].end : scope.start
            let next = index < result.count ? result[index].start : scope.end
            guard clip.start >= prior - 0.12, clip.end <= next + 0.12,
                  max(prior, clip.start) < finish, finish < min(next, clip.end) else { continue }
            let local = localMovement(motion, from: clip.start, to: finish)
            guard local.count(where: { $0.near >= 0.065 && $0.far >= 0.075 }) >= 8 else { continue }
            let aligned = impacts.filter { time in
                clip.start <= time && time <= finish + 0.1 &&
                    localMovement(motion, from: time - 0.18, to: time + 0.18).contains {
                        $0.near >= 0.075 && $0.far >= 0.075
                    }
            }
            let contactPair = zip(aligned, aligned.dropFirst()).contains { (0.4...2.3).contains($1 - $0) }
            let trackedServe = signals.contains { cue in
                cue.kind == .serve && clip.start <= cue.time && cue.time < finish &&
                    signals.contains { flight in
                        flight.kind == .crossing && flight.fromSide == cue.fromSide &&
                            (0.22...1.15).contains(flight.time - cue.time) && flight.time <= finish
                    }
            }
            guard contactPair || trackedServe else { continue }
            var candidate = clip
            candidate.start = max(prior, clip.start)
            candidate.end = min(next, clip.end)
            candidate.included = false
            result.insert(candidate, at: index)
        }
        return result
    }

    static func keepMarkedOpening(_ rallies: [Rally], at opening: Double, scope: AnalysisRange,
                                          signals: [RallySignal], players: [PlayerMotion],
                                          impacts: ArraySlice<Double>) -> [Rally] {
        let firstCut = rallies.first?.start ?? scope.end
        guard firstCut >= opening + 4.2 else { return rallies }
        let limit = min(firstCut - 0.25, opening + 8.5)
        let crossings = signals.filter { $0.kind == .crossing }.sorted { $0.time < $1.time }
        for pass in crossings where opening + 0.2 <= pass.time && pass.time <= min(limit, opening + 5.5) {
            let around = localMovement(players, from: pass.time - 0.22, to: pass.time + 0.48)
            guard around.count(where: { $0.near >= 0.025 && $0.far >= 0.055 }) >= 3,
                  impacts.contains(where: { pass.time - 0.45 <= $0 && $0 <= pass.time + 1.5 }) else { continue }
            let after = localMovement(players, from: pass.time + 0.5, to: limit)
            guard let idle = after.first(where: { sample in
                let quiet = localMovement(players, from: sample.time, to: min(limit, sample.time + 0.62))
                return quiet.count >= 7 && quiet.allSatisfy { $0.near < 0.035 || $0.far < 0.055 }
            }), !crossings.contains(where: { idle.time - 0.24 <= $0.time && $0.time <= idle.time + 0.42 }) else { continue }
            let start = max(scope.start, opening - 0.25)
            let end = min(limit, idle.time + 0.52)
            let hits = impacts.filter { start <= $0 && $0 <= idle.time }
            let recovered = Rally(start: start, end: end, score: 0, impulseCount: hits.count,
                                  isHighlightCandidate: false, included: false, lastImpact: hits.last,
                                  detectedImpacts: hits, softAudioRecovery: true, reactionStart: idle.time,
                                  motionEnd: idle.time)
            return [recovered] + rallies
        }
        return rallies
    }

    static func recoverExchangeTails(_ rallies: [Rally], scope: AnalysisRange, signals: [RallySignal],
                                     movement: [PlayerMotion]) -> [Rally] {
        let ordered = signals.sorted { $0.time < $1.time }
        return rallies.enumerated().map { index, rally in
            let next = index + 1 < rallies.count ? rallies[index + 1].start : scope.end
            let limit = min(next, rally.end + 2.7)
            guard !rally.visualVerified, rally.motionEnd == nil,
                  (2...3).contains(rally.impulseCount), limit - rally.end >= 1.4,
                  ordered.contains(where: { rally.start <= $0.time && $0.time <= rally.end && $0.kind == .serve }) else { return rally }
            let bridge = ordered[ordered.firstIndex(atOrAfter: rally.end - 0.70, by: \.time)...]
                .prefix { $0.time < limit && $0.kind == .crossing }
            let passes = bridge.filter { pass in
                pass.fromSide != nil && !bridge.contains {
                    abs($0.time - pass.time) < 0.10 && $0.fromSide != pass.fromSide
                }
            }
            var latest: Double?
            for middle in passes {
                guard let before = passes.last(where: {
                          (0.20...0.95).contains(middle.time - $0.time) && $0.fromSide != middle.fromSide
                      }), before.time <= rally.end + 0.55,
                      let after = passes.first(where: {
                          (0.20...0.95).contains($0.time - middle.time) && $0.fromSide != middle.fromSide
                      }), rally.end + 0.27 <= after.time,
                      localMovement(movement, from: before.time - 0.10, to: after.time + 0.35)
                          .count(where: { $0.near >= 0.041 && $0.far >= 0.078 }) >= 8 else { continue }
                latest = max(latest ?? after.time, after.time)
            }
            guard let latest else { return rally }
            let tail = passes.last { latest < $0.time && $0.time <= latest + 0.55 }?.time ?? latest
            let finish = min(limit - 0.25, tail + 0.42)
            guard finish > rally.end + 0.4 else { return rally }
            var extended = rally
            extended.end = min(limit, finish + 0.6)
            extended.motionEnd = finish
            extended.reactionStart = finish
            extended.softAudioRecovery = true
            return extended
        }
    }

    static func joinInterruptedExchangeCuts(_ rallies: [Rally], signals: [RallySignal],
                                                     movement: [PlayerMotion]) -> [Rally] {
        guard !movement.isEmpty else { return rallies }
        let ordered = signals.sorted { $0.time < $1.time }
        var result: [Rally] = []
        for second in rallies {
            guard var first = result.last, !first.visualVerified, !second.visualVerified,
                  first.motionEnd == nil, second.motionEnd == nil,
                  first.impulseCount >= 2, second.impulseCount >= 2,
                  (0.32...2.2).contains(second.start - first.end) else {
                result.append(second)
                continue
            }
            let inFirst = ordered[ordered.firstIndex(atOrAfter: first.start, by: \.time)...]
                .prefix { $0.time <= first.end }
            let bridge = ordered[ordered.firstIndex(atOrAfter: first.end - 0.15, by: \.time)...]
                .prefix { $0.time <= min(second.pointTime - 0.15, second.start + 1.2) }
            let crossings = Array(bridge.filter { $0.kind == .crossing && $0.fromSide != nil })
            let cleanPasses = crossings.filter { pass in
                !crossings.contains { abs($0.time - pass.time) < 0.10 && $0.fromSide != pass.fromSide }
            }
            let chain = zip(zip(cleanPasses, cleanPasses.dropFirst()), cleanPasses.dropFirst(2))
            let continuous = chain.first { pair, c in
                let (a, b) = pair
                return a.fromSide != b.fromSide && b.fromSide != c.fromSide &&
                    (0.20...0.95).contains(b.time - a.time) && (0.20...0.95).contains(c.time - b.time)
            }
            guard let continuous, inFirst.contains(where: { $0.kind == .serve }),
                  bridge.allSatisfy({ $0.kind == .crossing }),
                  localMovement(movement, from: first.end, to: continuous.1.time + 0.26)
                      .count(where: { $0.near >= 0.036 && $0.far >= 0.083 }) >= 6 else {
                result.append(second)
                continue
            }
            first.end = second.end
            first.lastImpact = second.lastImpact
            first.detectedImpacts += second.detectedImpacts
            first.impulseCount = first.detectedImpacts.count
            first.softAudioRecovery = true
            result[result.count - 1] = first
        }
        return result
    }

    static func splitExchangesAtReset(_ rallies: [Rally], signals: [RallySignal],
                                              movement: [PlayerMotion]) -> [Rally] {
        guard !movement.isEmpty else { return rallies }
        let ordered = signals.sorted { $0.time < $1.time }
        return rallies.flatMap { clip -> [Rally] in
            guard !clip.visualVerified, clip.duration >= 8.5, clip.impulseCount >= 6 else { return [clip] }
            let local = ordered[ordered.firstIndex(atOrAfter: clip.start, by: \.time)...]
                .prefix { $0.time <= clip.end }
            let passes = distinctTimes(Array(local), kind: .crossing, separation: 0.15)
            for (earlier, later) in zip(passes, passes.dropFirst()) {
                guard (2.55...4.6).contains(later - earlier), earlier >= clip.start + 2.6,
                      later + 0.85 <= clip.end,
                      local.contains(where: { $0.kind == .serve && $0.time <= earlier - 0.4 }),
                      local.contains(where: { $0.kind == .finish && later < $0.time && $0.time <= later + 1.15 }) else { continue }
                let pause = localMovement(movement, from: earlier + 0.66, to: later - 0.63)
                guard pause.contains(where: { sample in
                    let calm = localMovement(movement, from: sample.time, to: min(later - 0.5, sample.time + 0.42))
                    return calm.count >= 5 && calm.allSatisfy { $0.near <= 0.078 }
                }) else { continue }
                let earlierEnd = earlier + 0.64
                let laterStart = max(earlierEnd + 0.35, later - 1.8)
                let firstHits = clip.detectedImpacts.filter { $0 <= earlierEnd }
                let nextHits = clip.detectedImpacts.filter { $0 >= laterStart }
                guard firstHits.count >= 3, nextHits.count >= 2 else { continue }
                var first = clip
                first.end = earlierEnd
                first.motionEnd = earlier
                first.reactionStart = earlier
                first.detectedImpacts = firstHits
                first.impulseCount = firstHits.count
                first.lastImpact = firstHits.last
                var next = clip
                next.id = UUID()
                next.start = laterStart
                next.detectedImpacts = nextHits
                next.impulseCount = nextHits.count
                next.lastImpact = nextHits.last
                return [first, next]
            }
            return [clip]
        }
    }

    private static func recoverExchanges(in scope: AnalysisRange, movement: [PlayerMotion],
                                         signals: [RallySignal], impacts: [Double], detected: [Rally],
                                         keepShortEvidence: Bool = false, isolatedOnly: Bool = false) -> [Rally]? {
        guard scope.duration >= (isolatedOnly ? 3 : 24), movement.count > Int(scope.duration * 8) else { return nil }
        let directional = signals.filter { $0.kind == .crossing }.sorted { $0.time < $1.time }
        let crossings = distinctTimes(directional, kind: .crossing, separation: 0.16)
        let windows = exchangeWindows(movement: movement, near: 0.080, far: 0.072, minimum: 1.7)
        func proof(in window: AnalysisRange) -> (passes: ArraySlice<Double>, hits: ArraySlice<Double>, match: Bool) {
            let motion = movement[movement.firstIndex(atOrAfter: window.start, by: \.time)...]
                .prefix { $0.time <= window.end }
            let passes = crossings[crossings.firstIndex(atOrAfter: window.start - 0.16, by: \.self)...]
                .prefix { $0 <= window.end + 0.16 }
            let hits = impacts[impacts.firstIndex(atOrAfter: window.start - 0.24, by: \.self)...]
                .prefix { $0 <= window.end + 0.20 }
            let nearPeak = motion.map(\.near).max() ?? 0
            guard let farPeak = motion.max(by: { $0.far < $1.far }) else { return (passes, hits, false) }
            if passes.count >= 2 {
                // Two nearly coincident, same-direction traces often follow a
                // loose ball being returned while the players reset.
                let directions = directional[directional.firstIndex(atOrAfter: window.start - 0.16, by: \.time)...]
                    .prefix { $0.time <= window.end + 0.16 }
                let changesSide = Set(directions.compactMap(\.fromSide)).count > 1
                let spread = (passes.last ?? 0) - (passes.first ?? 0)
                if (spread >= 0.27 || (spread >= 0.20 && changesSide && hits.count >= 2)) &&
                    (passes.count >= 3 || changesSide || !hits.isEmpty || window.duration >= 3) {
                    return (passes, hits, true)
                }
            }
            if passes.count == 1, nearPeak >= 0.15,
               (passes.first ?? 0) >= window.start + (hits.isEmpty ? 0.05 : -0.10) {
                return (passes, hits, true)
            }
            guard let firstHit = hits.first, let lastHit = hits.last, nearPeak >= 0.14 else {
                return (passes, hits, false)
            }
            if hits.count == 1, (1.65...2.55).contains(window.duration) {
                let concentrated = nearPeak >= 0.16 && (0.12...0.24).contains(farPeak.far) &&
                    abs(farPeak.time - firstHit) <= 0.55
                return (passes, hits, concentrated)
            }
            let rhythmic = window.duration >= 2.6 && lastHit - firstHit >= 0.58 &&
                firstHit <= window.start + min(2.7, window.duration * 0.56) && lastHit >= farPeak.time - 0.20
            return (passes, hits, rhythmic)
        }

        var supported = windows.enumerated().flatMap { index, window -> [AnalysisRange] in
            if let (reset, earlierExchange) = exchangeReset(in: window, motion: movement, hits: impacts, crossings: crossings) {
                let next = AnalysisRange(start: reset.end, end: window.end)
                if earlierExchange { return [AnalysisRange(start: window.start, end: reset.start), next] }
                return [next]
            }
            let evidence = proof(in: window)
            if window.duration <= 2.1, evidence.hits.count <= 1, !evidence.passes.isEmpty,
               index > 0, index + 1 < windows.count, window.start - windows[index - 1].end < 1.35,
               windows[index + 1].start - window.end < 2.25 { return [] }
            return evidence.match ? [window] : []
        }
        for window in exchangeWindows(movement: movement, near: 0.065, far: 0.060, minimum: 1.7) {
            guard !supported.contains(where: { $0.start - 0.50 < window.end && window.start < $0.end + 0.50 }) else { continue }
            let motion = movement[movement.firstIndex(atOrAfter: window.start, by: \.time)...].prefix { $0.time <= window.end }
            guard motion.count(where: { max($0.near, $0.far) > 0.44 }) < 2 else { continue }
            let evidence = proof(in: window)
            if evidence.match, evidence.passes.count >= 2, evidence.hits.count >= 2 { supported.append(window) }
        }
        supported.sort { $0.start < $1.start }
        // Keep the existing trajectory path when the camera does not show a
        // recurring two-player exchange pattern in this portion of the video.
        guard supported.count >= (isolatedOnly ? 1 : max(4, detected.count / 2)) else { return nil }
        let precise = detected.filter(\.visualVerified)
        let starts = supported.enumerated().map { i, window in
            let previousEnd = i > 0 ? supported[i - 1].end + 0.15 : scope.start
            return max(scope.start, window.start - 1.65, min(window.start, previousEnd))
        }
        var result: [Rally] = []
        for (i, window) in supported.enumerated() {
            let start = starts[i]
            let next = i + 1 < starts.count ? starts[i + 1] : scope.end
            let evidence = proof(in: window)
            var finish = min(window.end, next)
            if evidence.hits.count >= 3 {
                // Extend a continuing exchange by soft impacts only while
                // both player regions are still responding.
                for hit in impacts[impacts.firstIndex(atOrAfter: finish, by: \.self)...]
                    .prefix(while: { $0 <= min(window.end + 2.0, next - 0.3) }) {
                    guard hit - finish <= 1.35 else { break }
                    let around = movement[movement.firstIndex(atOrAfter: hit - 0.25, by: \.time)...]
                        .prefix { $0.time <= hit + 0.25 }
                    if around.contains(where: { $0.near >= 0.08 && $0.far >= 0.045 }) { finish = hit }
                }
            }
            let end = min(scope.end, finish + 0.6, next)
            guard end - start >= Rally.minimumLength else { continue }
            if let tracked = precise.first(where: { start <= $0.pointTime && $0.pointTime <= end }) {
                if !result.contains(where: { $0.id == tracked.id }) { result.append(tracked) }
                continue
            }
            let hits = impacts[impacts.firstIndex(atOrAfter: start, by: \.self)...].prefix { $0 <= finish }
            let passCount = evidence.passes.count
            if isolatedOnly {
                let directions = Set(directional.compactMap { crossing in
                    window.start - 0.14 <= crossing.time && crossing.time <= finish + 0.14 ? crossing.fromSide : nil
                })
                guard directions.count == 2,
                      passCount >= 3 || (passCount >= 2 && evidence.hits.count >= 2) else { continue }
            }
            let longExchange = finish - window.start >= 4.5 && passCount >= 3
            let shortTwoWay = keepShortEvidence && passCount >= 2 && finish - window.start <= 3.5 &&
                Set(directional.compactMap { crossing in
                    window.start <= crossing.time && crossing.time <= finish ? crossing.fromSide : nil
                }).count == 2
            result.append(Rally(start: start, end: end, score: min(85, (finish - window.start) * 5 + Double(passCount) * 3),
                                impulseCount: hits.count, isHighlightCandidate: longExchange,
                                lastImpact: hits.last, detectedImpacts: Array(hits),
                                reviewSuggestion: shortTwoWay ? RallyReviewSuggestion(shortRally: true) : nil,
                                softAudioRecovery: passCount < 2, reactionStart: finish, motionEnd: finish))
        }
        return (result + precise.filter { tracked in
            !result.contains { $0.start <= tracked.pointTime && tracked.pointTime <= $0.end }
        }).sorted { $0.start < $1.start }
    }

    private static func exchangeWindows(movement: [PlayerMotion], near: Double, far: Double,
                                        minimum: Double) -> [AnalysisRange] {
        var windows: [AnalysisRange] = []
        var start: Double?
        var last = 0.0
        for i in movement.indices {
            let sample = movement[i]
            let nearby = movement[max(0, i - 2)...min(i + 2, movement.count - 1)]
                .filter { abs($0.time - sample.time) <= 0.20 }
            guard nearby.contains(where: { $0.near >= near }),
                  nearby.contains(where: { $0.far >= far }) else { continue }
            if let first = start, sample.time - last > 0.86 {
                if last - first >= minimum { windows.append(AnalysisRange(start: first, end: last)) }
                start = nil
            }
            if start == nil { start = sample.time }
            last = sample.time
        }
        if let start, last - start >= minimum { windows.append(AnalysisRange(start: start, end: last)) }
        return windows
    }

    private static func exchangeReset(in window: AnalysisRange, motion: [PlayerMotion],
                                      hits: [Double], crossings: [Double]) -> (AnalysisRange, Bool)? {
        guard window.duration >= 5 else { return nil }
        let inside = motion[motion.firstIndex(atOrAfter: window.start + 1.6, by: \.time)...]
            .prefix { $0.time <= window.end - 1.6 }
        var quietStart: Double?
        for sample in inside {
            if sample.far <= 0.055 || (sample.far <= 0.075 && sample.near <= 0.06) {
                if quietStart == nil { quietStart = sample.time }
                continue
            }
            guard let lead = quietStart else { continue }
            quietStart = nil
            guard sample.time - lead >= 0.29 else { continue }
            let before = hits.filter { window.start - 0.3 <= $0 && $0 <= lead - 0.26 }
            let after = crossings.filter { sample.time + 0.5 <= $0 && $0 <= window.end + 0.14 }
            let laterHits = hits.filter { sample.time + 0.60 <= $0 && $0 <= window.end + 0.20 }
            let laterPair = zip(laterHits, laterHits.dropFirst()).contains { (0.28...1.45).contains($1 - $0) }
            guard (after.count >= 2 || laterPair),
                  !crossings.contains(where: { lead - 0.3 < $0 && $0 <= sample.time }),
                  let lastHit = before.last else { continue }
            let renewed = min(after.first ?? .infinity, laterHits.first ?? .infinity)
            guard renewed - lastHit >= 2.05 else { continue }
            let rhythm = before.prefix { $0 <= lead - 0.55 }
            let priorPair = zip(rhythm, rhythm.dropFirst()).contains { (0.55...1.36).contains($1 - $0) }
            let priorPass = crossings.contains { lead - 1.3 <= $0 && $0 <= lead - 0.30 && abs($0 - lastHit) <= 0.55 }
            let earlierExchange = priorPair || priorPass
            guard earlierExchange || sample.time - lead >= 0.46 && after.count >= 2 else { continue }
            let finish = priorPair ? (rhythm.last ?? lastHit) : lastHit
            return (AnalysisRange(start: (lead + finish) / 2, end: sample.time), earlierExchange)
        }
        return nil
    }

    private static func recoverMarkedOpening(_ rallies: [Rally], at opening: Double, scope: AnalysisRange,
                                             signals: [RallySignal], movement: [PlayerMotion]) -> [Rally] {
        let reliable = rallies.first { $0.visualVerified || $0.softAudioRecovery != true }
        let limit = min(scope.end, opening + 30, reliable?.start ?? scope.end)
        guard limit - opening >= 5 else { return rallies }
        let samples = movement.filter { opening - 0.65 <= $0.time && $0.time < limit }
        let bouts = PlayerActivity(samples, nearFloor: 0.026, farFloor: 0.040).bouts
        let crossings = signals.filter { $0.kind == .crossing }.map(\.time).sorted()
        var recovered: [Rally] = []
        for (index, bout) in bouts.enumerated() {
            guard bout.duration >= 0.95 else { continue }
            // Require play on both ends around a crossing. A single moving player,
            // or foreground movement followed by a loose ball, is insufficient.
            let exchange = crossings.filter { time in
                guard bout.start <= time, time <= bout.end else { return false }
                let around = samples[samples.firstIndex(atOrAfter: time - 0.38, by: \.time)...]
                    .prefix { $0.time <= time + 0.38 }
                return around.count { $0.near >= 0.025 && $0.far >= 0.055 } >= 3 &&
                    !around.contains { max($0.near, $0.far) > 0.30 }
            }
            guard !exchange.isEmpty else { continue }
            let next = index + 1 < bouts.count ? bouts[index + 1].start - 0.45 : limit
            let arrival = min(bout.end + 1.1, next, limit)
            let last = crossings.last { bout.start <= $0 && $0 <= arrival } ?? bout.end
            let end = min(next, limit, max(bout.end, last) + 0.55)
            // After the opening serve, allow room for the next player's toss
            // before both players begin moving.
            let leadIn = index == 0 ? 0.65 : 1.65
            let start = max(scope.start, recovered.last?.end ?? scope.start, bout.start - leadIn)
            guard end - start >= 1.25 else { continue }
            recovered.append(Rally(start: start, end: end, score: 0, impulseCount: 0, isHighlightCandidate: false,
                                   included: false, softAudioRecovery: true, motionEnd: min(end, max(bout.end, last))))
        }
        // A weak audio group can start during ball retrieval and end on the next
        // actual exchange. Let the crossing-backed candidate replace it.
        return (recovered + rallies.filter { rally in
            rally.softAudioRecovery != true ||
                !recovered.contains { $0.start <= rally.pointTime && rally.pointTime <= $0.end }
        }).sorted { $0.start < $1.start }
    }

    // At a game or selection boundary a quiet serve can precede the first strong sound.
    // Review long gaps throughout the scope, and extend the lead-in near the opening.
    private static func reviewCoverage(_ detected: [Rally], scope: AnalysisRange, signals: [RallySignal],
                                      movement: [PlayerMotion], softImpacts: ArraySlice<Double>) -> [Rally] {
        let limit = min(scope.end, scope.start + 35)
        guard !movement.isEmpty else { return detected }
        let crossings = signals.filter { $0.kind == .crossing }.map(\.time)
        let hits = Array(softImpacts)
        let events = (hits + crossings).sorted()
        var groups: [[Double]] = []
        for time in events {
            if let last = groups.last?.last, time - last <= 1.85 {
                groups[groups.count - 1].append(time)
            } else {
                groups.append([time])
            }
        }
        var result = detected
        for group in groups {
            guard let first = group.first, let last = group.last, last - first >= 0.6 else { continue }
            let impacts = hits.filter { first <= $0 && $0 <= last }
            let hasCrossing = crossings.contains { first <= $0 && $0 <= last }
            guard impacts.count >= (hasCrossing ? 2 : 3),
                  movement[movement.firstIndex(atOrAfter: first - 0.35, by: \.time)...]
                      .prefix(while: { $0.time <= last + 0.35 }).contains(where: {
                      $0.near >= 0.015 && $0.far >= 0.06 }) else { continue }
            let overlaps = result.indices.filter { result[$0].start <= last && first <= result[$0].end }
            guard overlaps.count <= 1 else { continue }
            let previousEnd = result.filter { $0.end < first }.map(\.end).max() ?? scope.start
            let start = max(previousEnd, first - 2.9)
            if let i = overlaps.first {
                if first < limit, !result[i].visualVerified { result[i].start = min(result[i].start, start) }
            } else {
                let next = result.filter { $0.start > last }.map(\.start).min() ?? scope.end
                guard next - previousEnd >= 8 else { continue }
                result.append(Rally(start: start, end: min(next, last + 0.75), score: 0,
                                    impulseCount: impacts.count, isHighlightCandidate: false,
                                    lastImpact: impacts.last, detectedImpacts: impacts, softAudioRecovery: true))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func checkUnverifiedCuts(_ rallies: [Rally], scope: AnalysisRange,
                                            signals: [RallySignal], movement: [PlayerMotion],
                                            softImpacts: ArraySlice<Double>) -> [Rally] {
        guard !movement.isEmpty else { return rallies }
        func motion(_ start: Double, _ end: Double) -> ArraySlice<PlayerMotion> {
            movement[movement.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
        }
        func bothActive(_ sample: PlayerMotion) -> Bool {
            sample.near >= 0.018 && sample.far >= 0.065
        }

        let crossings = signals.filter { $0.kind == .crossing }.sorted { $0.time < $1.time }
        func withoutIsolatedPreparation(_ clip: Rally) -> Rally {
            let hits = clip.detectedImpacts
            guard clip.softAudioRecovery == true, !clip.visualVerified, clip.motionEnd == nil,
                  hits.count >= 4, hits[1] - hits[0] >= 2.8,
                  (0.40...1.6).contains(hits[3] - hits[1]) else { return clip }
            // An isolated tap before the exchange can come from returning the ball.
            let earlyPlay = signals.contains {
                clip.start <= $0.time && $0.time <= hits[0] + 0.8 && $0.kind != .crossing
            }
            let laterCrossings = crossings[crossings.firstIndex(atOrAfter: hits[1] - 0.14, by: \.time)...]
                .prefix { $0.time <= hits[3] + 0.35 }
            let engagedHits = hits[1...3].count { hit in
                motion(hit - 0.22, hit + 0.22).count(where: bothActive) >= 2
            }
            guard !earlyPlay, !laterCrossings.isEmpty || engagedHits >= 2 else { return clip }
            var trimmed = clip
            trimmed.start = max(clip.start, hits[1] - 1.15)
            trimmed.detectedImpacts.removeFirst()
            trimmed.impulseCount = trimmed.detectedImpacts.count
            return trimmed
        }
        var checked: [Rally] = rallies.enumerated().compactMap { index, clip in
            if clip.impulseCount == 0, clip.softAudioRecovery == true, !clip.visualVerified, index > 0,
               abs(clip.start - rallies[index - 1].end) < 0.08 {
                let inClip = softImpacts.filter { clip.start <= $0 && $0 <= clip.end }
                let visibleFinish = signals.contains { $0.kind == .finish && clip.start < $0.time && $0.time < clip.end }
                if inClip.count <= 1 && !visibleFinish { return nil }
            }
            guard !clip.visualVerified, clip.motionEnd == nil,
                  (1...5).contains(clip.impulseCount),
                  let first = clip.detectedImpacts.first, let last = clip.detectedImpacts.last else { return clip }
            let activity = motion(first - 0.35, last + 0.30)
            guard activity.count >= 8 else { return clip }
            let passes = crossings[crossings.firstIndex(atOrAfter: first - 0.45, by: \.time)...]
                .prefix { $0.time <= last + 0.40 }
            let reciprocal = passes.contains { pass in
                passes.contains { other in
                    let dt = other.time - pass.time
                    return (0.23...1.25).contains(dt) && other.fromSide != pass.fromSide
                }
            }
            let nearPeak = activity.map(\.near).max() ?? 0
            let farPeak = activity.map(\.far).max() ?? 0
            let visualFinish = signals.contains { $0.kind == .finish && first <= $0.time && $0.time <= last + 0.40 }
            if clip.softAudioRecovery == true, passes.isEmpty, !visualFinish,
               last - first >= 3, nearPeak < 0.065, farPeak < 0.18,
               zip(clip.detectedImpacts, clip.detectedImpacts.dropFirst()).contains(where: { $1 - $0 >= 1.45 }) {
                // Scattered sounds over several seconds of weak activity can
                // span both walking back and preparing to serve.
                return nil
            }
            guard clip.duration <= 7 else { return clip }
            if clip.softAudioRecovery == true, passes.isEmpty, nearPeak < 0.065, farPeak < 0.08,
               let nextHit = softImpacts.first(where: { last + 0.85 < $0 && $0 < last + 3.0 }),
               motion(nextHit, nextHit + 2.6).contains(where: { $0.near >= 0.14 && $0.far >= 0.18 }) {
                // The players stay quiet through these sounds and both engage
                // only after the next hit. The earlier sounds are preparation.
                return nil
            }
            let activeTogether = activity.count(where: bothActive)
            if !reciprocal, activeTogether <= 2, activity.contains(where: { $0.near >= 0.18 && $0.far < 0.02 }) {
                // A foreground walk can create multiple traces in the same direction.
                return nil
            }
            if clip.impulseCount == 2, passes.isEmpty, !visualFinish, activeTogether == 0,
               nearPeak < 0.025, farPeak < 0.075,
               !softImpacts.contains(where: { last + 0.10 <= $0 && $0 <= last + 0.30 }) {
                return nil
            }
            if clip.impulseCount == 2, passes.isEmpty, !visualFinish, last - first >= 0.55,
               nearPeak < 0.012, farPeak < 0.11, index + 1 < rallies.count {
                let next = rallies[index + 1]
                // Isolated sounds while waiting should not form a point before the next exchange.
                if next.start - clip.end <= 1.1,
                   crossings.contains(where: { next.start <= $0.time && $0.time < next.end }) { return nil }
            }
            guard activeTogether == 0 else { return clip }
            // Several sounds with a static player end are weak evidence even when
            // competing traces appear to reverse around the net.
            if nearPeak < 0.022, clip.impulseCount >= 3 { return nil }
            guard !reciprocal else { return clip }
            let obstruction = motion(clip.start, clip.end).contains { max($0.near, $0.far) > 0.55 }
            if farPeak < 0.05 || obstruction { return nil }
            var candidate = clip
            candidate.softAudioRecovery = true
            return candidate
        }

        // Recover exchanges where the visible two-player motion precedes the
        // reliable impact envelope, especially with a quiet or obscured ball.
        let sounds = Array(softImpacts)
        let activity = PlayerActivity(movement, nearFloor: 0.023, farFloor: 0.075)
        for bout in activity.bouts where (1.75...5.2).contains(bout.duration) {
            let samples = motion(bout.start, bout.end)
            guard samples.filter(bothActive).count >= 12,
                  samples.contains(where: { $0.near >= 0.04 }),
                  samples.contains(where: { $0.far >= 0.18 }),
                  !samples.contains(where: { $0.near > 0.22 || $0.far > 0.42 }) else { continue }
            let supportEnd = bout.end + 1.05
            let hits = sounds[sounds.firstIndex(atOrAfter: bout.start - 0.35, by: \.self)...]
                .prefix { $0 <= supportEnd }
            let passes = crossings[crossings.firstIndex(atOrAfter: bout.start, by: \.time)...]
                .prefix { $0.time <= supportEnd }
            let aligned = hits.filter { hit in
                hit <= bout.end + 0.18 && motion(hit - 0.24, hit + 0.24).count(where: bothActive) >= 2
            }
            let serve = signals.first { $0.kind == .serve && bout.start - 0.6 <= $0.time && $0.time < bout.end }
            let visibleExchange = serve.map { serve in
                passes.contains { pass in
                    serve.time < pass.time && pass.time - serve.time <= 1.15 &&
                    pass.fromSide == serve.fromSide && signals.contains {
                        $0.kind == .finish && pass.time < $0.time && $0.time <= supportEnd
                    }
                }
            } ?? false
            // Moving players and loose-ball traces can mimic an exchange during retrieval.
            // Require a tracked serve through finish or spaced contacts with both ends active.
            let supportedImpacts = aligned.first.map { (aligned.last ?? $0) - $0 >= 0.72 } ?? false
            guard visibleExchange || supportedImpacts else { continue }

            var index = checked.firstIndex { $0.end > bout.start } ?? checked.endIndex
            if index < checked.count, checked[index].end <= bout.start + 0.30,
               checked[index].pointTime < bout.start - 0.35 { index += 1 }
            let previousEnd = index > 0 ? checked[index - 1].end : scope.start
            let nextStart = index < checked.count ? checked[index].start : scope.end
            guard nextStart - previousEnd >= 6, bout.end <= nextStart else { continue }
            let start = max(previousEnd, bout.start - 0.85)
            let end = min(nextStart, bout.end + 1.15)
            let candidate = Rally(start: start, end: end, score: 0, impulseCount: 0,
                                  isHighlightCandidate: false, included: false,
                                  softAudioRecovery: true, motionEnd: bout.end)
            checked.insert(candidate, at: index)
        }
        return checked.enumerated().map { index, clip in
            guard !clip.visualVerified, clip.motionEnd == nil, clip.impulseCount == 1,
                  let last = clip.lastImpact else { return withoutIsolatedPreparation(clip) }
            let nextStart = index + 1 < checked.count ? checked[index + 1].start : scope.end
            let start = max(last + 0.25, clip.end - 0.18)
            let limit = min(nextStart, scope.end)
            let end = min(last + 1.30, limit - 0.24)
            let laterHits = sounds[sounds.firstIndex(atOrAfter: start, by: \.self)...]
                .prefix { $0 <= end }
            for time in laterHits.reversed() {
                let engaged = motion(time - 0.24, min(time + 0.24, limit))
                    .filter { $0.near >= 0.03 && $0.far >= 0.09 }
                guard engaged.count >= 2, let finish = engaged.last?.time else { continue }
                var extended = clip
                extended.end = min(limit, max(clip.end, finish + 0.30))
                extended.motionEnd = finish
                extended.softAudioRecovery = true
                return extended
            }
            return clip
        }
    }

    // A spurious sound cut may touch the preceding rally and span the next serve.
    // Move both boundaries only when the picture supports two separate exchanges.
    private static func repairAdjacentAudioCuts(_ rallies: [Rally], scope: AnalysisRange,
                                                signals: [RallySignal], movement: [PlayerMotion],
                                                softImpacts: ArraySlice<Double>) -> [Rally] {
        guard rallies.count >= 2, !movement.isEmpty else { return rallies }
        let ordered = signals.sorted { $0.time < $1.time }
        let crossings = ordered.filter { $0.kind == .crossing && $0.fromSide != nil }
        func motion(_ start: Double, _ end: Double) -> ArraySlice<PlayerMotion> {
            movement[movement.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
        }
        func passes(_ start: Double, _ end: Double) -> ArraySlice<RallySignal> {
            crossings[crossings.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
        }

        var result = rallies
        for i in 1..<result.count {
            var earlier = result[i - 1]
            var later = result[i]
            guard !earlier.visualVerified, earlier.motionEnd == nil, earlier.impulseCount == 1,
                  abs(earlier.end - later.start) <= 0.08,
                  !later.visualVerified, later.motionEnd == nil, later.softAudioRecovery == true,
                  (7...12).contains(later.duration), later.detectedImpacts.count == 2,
                  let firstNoise = later.detectedImpacts.first, let lastNoise = later.detectedImpacts.last,
                  lastNoise - firstNoise <= 0.85, (1.1...2.6).contains(firstNoise - later.start),
                  !passes(earlier.end - 1.5, earlier.end).isEmpty else { continue }

            // Keep the last movement of the preceding rally only if it carries
            // through the old cut and is followed by a visible lull on one end.
            let afterCut = motion(earlier.end, firstNoise - 0.4)
            let settled = afterCut.first { sample in
                guard sample.time >= earlier.end + 0.3, sample.near < 0.035 else { return false }
                let lull = motion(sample.time, sample.time + 0.38)
                return lull.count >= 4 && lull.allSatisfy { $0.near < 0.035 }
            }
            guard let settled, let finish = afterCut.last(where: {
                $0.time < settled.time && $0.near >= 0.035 && $0.far >= 0.12
            }), finish.time >= earlier.end + 0.30 else { continue }

            // Ignore conflicting simultaneous tracks and look for a chain of
            // returns after the isolated sounds, supported by both player regions.
            let lead = passes(lastNoise + 1.2, min(lastNoise + 3.8, later.end - 1.5))
            let next = i + 1 < result.count ? min(scope.end, result[i + 1].start) : scope.end
            for opening in lead {
                guard motion(opening.time - 0.16, opening.time + 0.24).contains(where: {
                    $0.near >= 0.12 && $0.far >= 0.09
                }) else { continue }
                let follow = passes(opening.time + 0.14, min(later.end, opening.time + 3.6))
                var last = opening
                var count = 1
                for pass in follow {
                    let gap = pass.time - last.time
                    if gap > 1.2 { break }
                    guard gap >= 0.14, pass.fromSide != last.fromSide,
                          !passes(pass.time - 0.09, pass.time + 0.09).contains(where: {
                              $0.fromSide != pass.fromSide
                          }) else { continue }
                    last = pass
                    count += 1
                }
                guard count >= 4, last.time - opening.time >= 1.05,
                      ordered.contains(where: { $0.kind == .finish && last.time < $0.time && $0.time <= last.time + 0.9 }),
                      let closing = motion(last.time, min(next - 0.25, later.end + 0.85)).last(where: {
                          $0.near >= 0.09 && $0.far >= 0.15
                      }) else { continue }
                let start = opening.time - 0.45
                guard start >= firstNoise + 0.5, closing.time > start + 1.5 else { continue }
                earlier.end = min(start, finish.time + 0.75)
                earlier.motionEnd = finish.time
                earlier.reactionStart = finish.time
                later.start = start
                later.end = min(next, closing.time + 0.70)
                later.motionEnd = closing.time
                later.reactionStart = closing.time
                later.detectedImpacts = softImpacts.filter { start <= $0 && $0 <= closing.time }
                later.impulseCount = later.detectedImpacts.count
                later.lastImpact = later.detectedImpacts.last
                result[i - 1] = earlier
                result[i] = later
                break
            }
        }
        return result
    }

    // Sound-based cuts can start at a return, or at a loose ball after the point.
    // Search the preceding gap for an exchange and a settled stance before it.
    private static func restoreServeStarts(_ rallies: [Rally], scope: AnalysisRange,
                                           signals: [RallySignal], movement: [PlayerMotion],
                                           softImpacts: ArraySlice<Double>) -> [Rally] {
        guard !movement.isEmpty else { return rallies }
        let ordered = signals.sorted { $0.time < $1.time }
        let passes = ordered.filter { $0.kind == .crossing && $0.fromSide != nil }
        let sounds = Array(softImpacts)
        func motion(_ start: Double, _ end: Double) -> ArraySlice<PlayerMotion> {
            movement[movement.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
        }
        func stanceBefore(_ time: Double, floor: Double, window: Double,
                          quietDuration: Double) -> Double? {
            var quietStart: Double?
            var lastQuiet: Double?
            var found: Double?
            for sample in motion(max(floor, time - window), time) {
                if sample.near <= 0.038 {
                    if lastQuiet.map({ sample.time - $0 > 0.18 }) ?? true { quietStart = sample.time }
                    lastQuiet = sample.time
                    if let quietStart, sample.time - quietStart >= quietDuration { found = quietStart }
                } else {
                    lastQuiet = nil
                }
            }
            return found.map { max(floor, $0 - 0.08) }
        }

        var result = rallies
        for i in result.indices {
            let clip = result[i]
            let floor = i == 0 ? scope.start : max(scope.start, result[i - 1].end)
            guard !clip.visualVerified, clip.motionEnd == nil, (1...3).contains(clip.impulseCount),
                  clip.start - floor >= 1.6 else { continue }
            let before = passes[passes.firstIndex(atOrAfter: max(floor + 0.5, clip.start - 2.0), by: \.time)...]
                .prefix { $0.time <= clip.start - 0.35 }

            if clip.impulseCount == 1, let noise = clip.lastImpact,
               motion(noise - 0.22, noise + 0.24).count(where: { $0.near > 0.11 && $0.far <= 0.06 }) >= 3,
               let serve = ordered.last(where: { $0.kind == .serve && max(floor + 0.55, clip.start - 4.2) <= $0.time &&
                   $0.time <= clip.start - 1.6 }),
               before.contains(where: { serve.time <= $0.time && $0.time <= serve.time + 0.85 && $0.fromSide == serve.fromSide }) {
                let hits = sounds.filter { serve.time + 0.3 <= $0 && $0 <= clip.start - 0.35 }
                let supported = hits.filter { hit in
                    motion(hit - 0.18, hit + 0.19).count { $0.near >= 0.075 && $0.far >= 0.11 } >= 3
                }
                if let first = supported.first, let last = supported.last, (0.32...1.55).contains(last - first),
                   let reset = motion(last + 0.30, clip.start).first(where: { sample in
                       let lull = motion(sample.time, sample.time + 0.26)
                       return lull.count >= 4 && lull.allSatisfy { $0.near <= 0.025 }
                   }), !ordered.contains(where: { $0.kind == .serve && serve.time < $0.time && $0.time <= clip.end }) {
                    let start = stanceBefore(serve.time, floor: floor, window: 1.7, quietDuration: 0.30)
                        ?? max(floor, serve.time - 1.65)
                    result[i].start = start
                    result[i].end = reset.time + 0.62
                    result[i].motionEnd = reset.time
                    result[i].reactionStart = reset.time
                    result[i].softAudioRecovery = true
                    result[i].lastImpact = last
                    result[i].detectedImpacts = hits
                    result[i].impulseCount = hits.count
                    continue
                }
            }
            for crossing in before.reversed() {
                guard motion(crossing.time - 0.25, crossing.time + 0.25).contains(where: {
                    $0.near >= 0.035 && $0.far >= 0.12
                }) else { continue }
                let from = sounds.firstIndex(atOrAfter: max(floor, crossing.time - 3.4), by: \.self)
                let hits = Array(sounds[from...].prefix { $0 < crossing.time })
                // A close pair just before an over-net flight can mark the serve.
                if clip.impulseCount >= 2, let contact = hits.last, crossing.time - contact <= 0.33,
                   hits.dropLast().last.map({ (0.19...0.42).contains(contact - $0) }) == true,
                   !ordered[ordered.firstIndex(atOrAfter: crossing.time, by: \.time)...]
                       .prefix(while: { $0.time <= clip.start }).contains(where: { $0.kind != .crossing }),
                   motion(clip.start, min(clip.end, clip.start + 0.65)).count(where: {
                       $0.near >= 0.035 && $0.far >= 0.12
                   }) >= 3,
                   let start = stanceBefore(contact, floor: floor, window: 1.55, quietDuration: 0.32),
                   clip.start - start >= 0.8 {
                    result[i].start = start
                    break
                }

                // A visible flight through the cut can supply the cue when the
                // corresponding hit is below the audio threshold.
                if clip.impulseCount >= 2, hits.last.map({ crossing.time - $0 > 0.55 }) ?? true,
                   (0.45...1.30).contains(clip.start - crossing.time),
                   !ordered[ordered.firstIndex(atOrAfter: crossing.time, by: \.time)...]
                       .prefix(while: { $0.time <= clip.start }).contains(where: { $0.kind != .crossing }),
                   motion(crossing.time - 0.10, clip.start + 0.45).count(where: {
                       $0.near >= 0.035 && $0.far >= 0.12
                   }) >= 10,
                   passes.contains(where: { clip.start <= $0.time && $0.time <= clip.end &&
                       motion($0.time - 0.18, $0.time + 0.18).contains { $0.near >= 0.045 && $0.far >= 0.12 } }),
                   let start = stanceBefore(crossing.time, floor: floor, window: 1.85, quietDuration: 0.32),
                   clip.start - start >= 0.8 {
                    result[i].start = start
                    break
                }

                // A lone late sound can more closely match a pickup than an
                // exchange. Use a separate preceding burst and a visible reset.
                guard clip.impulseCount == 1, clip.start - floor >= 5.0, hits.count >= 4,
                      let lastHit = hits.last, crossing.time - lastHit <= 1.25,
                      clip.detectedImpacts.contains(where: { hit in
                          motion(hit - 0.05, hit + 0.28).count(where: { $0.far <= 0.015 }) >= 3
                      }), motion(hits[1], crossing.time).contains(where: { $0.near >= 0.13 && $0.far >= 0.16 }),
                      let start = stanceBefore(hits[1], floor: floor, window: 0.9, quietDuration: 0.15),
                      let reset = motion(crossing.time + 0.30, clip.start).first(where: { sample in
                          let settled = motion(sample.time, sample.time + 0.24)
                          return settled.count >= 3 && settled.allSatisfy { $0.near <= 0.038 }
                      }), !passes[passes.firstIndex(atOrAfter: crossing.time + 0.18, by: \.time)...]
                          .contains(where: { $0.time <= reset.time }) else { continue }
                let finish = motion(crossing.time, reset.time).last(where: { $0.near > 0.038 })?.time ?? crossing.time
                var recovered = clip
                recovered.start = start
                recovered.end = min(clip.start, finish + 0.70)
                recovered.motionEnd = finish
                recovered.reactionStart = finish
                recovered.softAudioRecovery = true
                recovered.detectedImpacts = hits
                recovered.impulseCount = hits.count
                recovered.lastImpact = lastHit
                result[i] = recovered
                break
            }
        }
        return result
    }

    // A few sounds before a serve can form a short candidate. When the actual
    // exchange starts immediately afterwards, move the candidate onto that exchange.
    private static func recoverAfterPreparation(_ rallies: [Rally], signals: [RallySignal],
                                                movement: [PlayerMotion], softImpacts: ArraySlice<Double>,
                                                scope: AnalysisRange) -> [Rally] {
        rallies.enumerated().map { index, rally in
            guard rally.softAudioRecovery == true, !rally.visualVerified,
                  (2...4).contains(rally.impulseCount), rally.duration <= 6.5,
                  let firstHit = rally.detectedImpacts.first, let lastHit = rally.detectedImpacts.last,
                  !signals.contains(where: { $0.kind == .crossing && firstHit <= $0.time && $0.time <= rally.end })
            else { return rally }

            let next = index + 1 < rallies.count ? rallies[index + 1].start : scope.end
            let nearby = movement[movement.firstIndex(atOrAfter: firstHit, by: \.time)...]
                .prefix { $0.time < min(next, lastHit + 7.0) }
            let preparation = nearby.prefix { $0.time <= lastHit + 0.2 }
            guard !preparation.isEmpty,
                  preparation.allSatisfy({ $0.near < 0.09 && $0.far < 0.105 }),
                  let serveSound = softImpacts.first(where: { lastHit + 0.85 < $0 && $0 < lastHit + 3.0 }),
                  let exchange = nearby.first(where: {
                      serveSound < $0.time && $0.time < serveSound + 2.6 &&
                      $0.near >= 0.14 && $0.far >= 0.18
                  }),
                  let settled = nearby.first(where: {
                      exchange.time + 0.6 < $0.time &&
                      $0.near < 0.11 && $0.far < 0.19
                  }) else { return rally }
            let start = max(rally.start, serveSound - 1.4)
            let end = min(next, settled.time + 0.65)
            return Rally(start: start, end: end, score: 0, impulseCount: 1,
                         isHighlightCandidate: false, included: false, lastImpact: serveSound,
                         detectedImpacts: [serveSound], softAudioRecovery: true, motionEnd: settled.time)
        }
    }

    private static func splitAtVisualResets(_ rallies: [Rally], signals: [RallySignal],
                                             movement: [PlayerMotion]) -> [Rally] {
        rallies.flatMap { rally -> [Rally] in
            guard rally.softAudioRecovery == true, rally.duration >= 8,
                  rally.detectedImpacts.count >= 6 else { return [rally] }
            let samples = Array(movement[movement.firstIndex(atOrAfter: rally.start, by: \.time)...]
                .prefix { $0.time < rally.end })
            var breaks: [AnalysisRange] = []
            var quietStart: Double?
            var previous: Double?
            for sample in samples {
                if let last = previous, sample.time - last > 0.22 { quietStart = nil }
                previous = sample.time
                if sample.near < 0.022 && sample.far < 0.045 {
                    if quietStart == nil { quietStart = sample.time }
                    continue
                }
                if let start = quietStart, sample.time - start >= 0.90,
                   !signals.contains(where: { $0.kind == .crossing && start <= $0.time && $0.time < sample.time }) {
                    let before = samples.firstIndex(atOrAfter: start - 1.2, by: \.time)
                    let after = samples.firstIndex(atOrAfter: sample.time, by: \.time)
                    if samples[before...].prefix(while: { $0.time < start }).contains(where: { $0.far >= 0.10 }),
                       samples[after...].prefix(while: { $0.time < sample.time + 1.25 }).contains(where: { $0.far >= 0.10 }) {
                        breaks.append(AnalysisRange(start: start, end: sample.time))
                    }
                }
                quietStart = nil
            }
            var segments: [Rally] = []
            var start = rally.start
            func segment(_ start: Double, _ end: Double) -> Rally? {
                let impacts = rally.detectedImpacts.filter { start <= $0 && $0 <= end }
                guard impacts.count >= 3, let last = impacts.last else { return nil }
                return Rally(start: start, end: end, score: 0, impulseCount: impacts.count,
                             isHighlightCandidate: false, included: false, lastImpact: last,
                             detectedImpacts: impacts, softAudioRecovery: true)
            }
            for pause in breaks {
                guard let clip = segment(start, pause.start),
                      segment(pause.end, rally.end) != nil else { continue }
                segments.append(clip)
                start = pause.end
            }
            guard !segments.isEmpty, let tail = segment(start, rally.end) else { return [rally] }
            return segments + [tail]
        }
    }

    private static func recoverVisualGaps(_ rallies: [Rally], scope: AnalysisRange,
                                          signals: [RallySignal], movement: [PlayerMotion],
                                          softImpacts: ArraySlice<Double>) -> [Rally] {
        guard !movement.isEmpty else { return rallies }
        func motion(from start: Double, to end: Double) -> ArraySlice<PlayerMotion> {
            movement[movement.firstIndex(atOrAfter: start, by: \.time)...].prefix { $0.time <= end }
        }
        let accepted = rallies.filter { clip in
            guard clip.impulseCount == 1, !clip.visualVerified else { return true }
            return !motion(from: clip.start, to: clip.end).contains { max($0.near, $0.far) > 0.55 }
        }
        let ordered = signals.sorted { $0.time < $1.time }
        let crossings = ordered.filter { $0.kind == .crossing }
        var result = accepted

        // These are review candidates. Require an independent visual sequence or a
        // sustained exchange-sized burst on both sides with no foreground obstruction.
        func recover(from first: Double, through last: Double, lead: Double, tail: Double) {
            let previous = result.last { $0.end <= first }?.end ?? scope.start
            let next = result.first { $0.start > last }?.start ?? scope.end
            guard next - previous >= 8 else { return }
            let start = max(previous, first - lead)
            let end = min(next, last + tail)
            guard end - start >= 1.5,
                  !result.contains(where: { $0.start < end && start < $0.end }) else { return }
            let clip = Rally(start: start, end: end, score: 0, impulseCount: 0,
                             isHighlightCandidate: false, included: false, softAudioRecovery: true,
                             motionEnd: last)
            result.insert(clip, at: result.firstIndex { $0.start > start } ?? result.endIndex)
        }

        for signal in ordered where signal.kind == .serve {
            let follow = crossings[crossings.firstIndex(atOrAfter: signal.time + 0.18, by: \.time)...]
                .prefix { $0.time <= signal.time + 1.9 }
            let active = motion(from: signal.time - 1, to: signal.time + 1.3)
            guard let last = follow.last, active.contains(where: { $0.near >= 0.04 }),
                  active.contains(where: { $0.far >= 0.12 }),
                  !active.contains(where: { max($0.near, $0.far) > 0.50 }) else { continue }
            recover(from: signal.time, through: last.time, lead: 4.0, tail: 0.65)
        }
        for (first, second) in zip(crossings, crossings.dropFirst()) {
            let gap = second.time - first.time
            guard (0.24...0.85).contains(gap), let side = first.fromSide, second.fromSide == side.opposite,
                  let finish = ordered.first(where: { $0.kind == .finish && second.time < $0.time &&
                      $0.time <= second.time + 0.85 }) else { continue }
            let active = motion(from: first.time - 1.35, to: finish.time)
            guard active.contains(where: { $0.far >= 0.16 }),
                  !active.contains(where: { max($0.near, $0.far) > 0.45 }) else { continue }
            recover(from: first.time, through: finish.time, lead: 4.5, tail: 0.7)
        }

        let activity = PlayerActivity(movement, nearFloor: 0.023, farFloor: 0.075)
        for bout in activity.bouts where (1.6...4.2).contains(bout.duration) {
            let active = motion(from: bout.start, to: bout.end)
            let hits = softImpacts.filter { bout.start - 0.25 <= $0 && $0 <= bout.end + 0.50 }
            guard active.contains(where: { $0.near >= 0.04 }), active.contains(where: { $0.far >= 0.18 }),
                  !active.contains(where: { $0.near > 0.13 || $0.far > 0.40 }),
                  let after = motion(from: bout.end + 0.25, to: bout.end + 0.85).last, after.far < 0.045,
                  active.count(where: { $0.near >= 0.045 && $0.far >= 0.075 }) >= 4 ||
                  hits.count >= 2 || hits.contains(where: { $0 <= bout.start + 0.60 }) || ordered.contains(where: {
                      $0.kind != .serve && bout.end - 1.25 <= $0.time && $0.time <= bout.end + 0.55
                  }) else { continue }
            recover(from: bout.start, through: bout.end, lead: 1.8, tail: 1.2)
        }
        return result
    }

    // Short, directed tracks can disprove an early audio cut even when they do
    // not span the net. Keep them separate from scoring and event inference.
    static func endingFlights(_ tracks: [[BallSample]], table: TableLayout,
                              obstructions: [Double]) -> [EndingFlight] {
        guard let centre = table.sideViewNetCentre else { return [] }
        var windows: [EndingFlight] = []
        for track in tracks where track.count >= 5 {
            for i in 4..<track.count {
                let path = track[(i - 4)...i]
                let first = track[i - 4], last = track[i]
                let duration = last.time - first.time
                guard (0.055...0.30).contains(duration) else { continue }
                let travel = table.travel(from: first.point, to: last.point)
                guard abs(travel) >= table.length * 0.20,
                      path.contains(where: { table.contains($0.point, margin: table.length * 0.10) }),
                      path.contains(where: { abs(table.travel(from: centre, to: $0.point)) < table.length * 0.33 })
                else { continue }
                var slow = CGFloat.infinity, fast: CGFloat = 0
                for (a, b) in zip(path, path.dropFirst()) {
                    let dt = b.time - a.time
                    let step = table.travel(from: a.point, to: b.point)
                    guard dt > 0, dt <= 0.09, step * travel > 0,
                          abs(b.point.y - a.point.y) / table.frameAspect < abs(step) * 2 else {
                        slow = 0
                        break
                    }
                    slow = min(slow, abs(step) / dt)
                    fast = max(fast, abs(step) / dt)
                }
                guard slow > 0, fast <= 3.6 * slow,
                      obstructions.filter({ abs($0 - last.time) <= 0.75 }).count < 2 else { continue }
                windows.append(EndingFlight(start: first.time, end: last.time, from: travel > 0 ? .left : .right))
            }
        }
        return windows
    }

    // When both player regions overlap, the usual pose check cannot run. Short
    // apparent crossings from a passer-by can then look like a complete rally.
    // Use independent, directed tracks only in scopes with good tracking coverage.
    static func reconcileObliqueCuts(_ cuts: [Rally], scopes: [AnalysisRange], protected: [Rally],
                                     events: [TimelineEvent], flights: [EndingFlight],
                                     retained: Set<TimelineEvent.Key>, reviewed: [AnalysisRange]) -> [Rally] {
        var result = cuts
        for scope in scopes {
            let tracks = EndingFlight.coalesced(flights.filter {
                scope.start <= $0.start && $0.end <= scope.end
            }).filter { $0.end - $0.start >= 0.13 }
            let local = cuts.filter { scope.start <= $0.start && $0.end <= scope.end }.sorted { $0.start < $1.start }
            // Reanalysis omits confirmed rallies from the candidate set. They
            // still establish visibility on this table, but must never be edited.
            let localIDs = Set(local.map(\.id))
            let reference = local + protected.filter {
                scope.start <= $0.start && $0.end <= scope.end && !localIDs.contains($0.id)
            }
            guard reference.count >= 6, tracks.count >= reference.count,
                  reference.filter({ cut in tracks.contains { cut.start <= $0.start && $0.end <= cut.end } }).count * 2 >= reference.count,
                  tracks.contains(where: { $0.from == .left }), tracks.contains(where: { $0.from == .right }) else { continue }
            let cues = events.filter { $0.status == .observed && scope.start <= $0.time && $0.time < scope.end }
            func locked(_ start: Double, _ end: Double) -> Bool {
                protected.contains { $0.start < end && start < $0.end } ||
                reviewed.contains { $0.start < end && start < $0.end } ||
                retained.contains { start <= $0.time && $0.time <= end }
            }
            // A drop in tracking at the end of a rally can leave the final stroke
            // in the reaction buffer. Look for corroboration across channels or
            // a crossing followed by a landing on the receiving half. Do not
            // move an award or use a subsequent serve to prolong the clip.
            func followThrough(_ clip: inout Rally, before limit: Double) {
                let limit = min(limit, clip.reconstruction?.nextService ?? limit,
                                clip.reconstruction?.reactionEndLimit ?? limit)
                let edge = min(limit, max(clip.end, clip.pointTime + Rally.defaultReactionSeconds))
                let window = cues.filter { edge - 0.4 <= $0.time && $0.time < min(limit, edge + 1.4) }
                guard !window.contains(where: { [.serve, .serviceLet].contains($0.kind) }) else { return }
                let contact = window.first { hit in
                    [.impact, .softImpact].contains(hit.kind) && abs(hit.time - edge) <= 0.3 &&
                        window.contains { $0.kind == .strike && abs($0.time - hit.time) < 0.12 }
                }
                let landing = window.first { bounce in
                    bounce.kind == .bounce && bounce.side != nil &&
                    window.contains { pass in
                        pass.kind == .crossing && pass.side == bounce.side?.opposite &&
                            (0...0.25).contains(bounce.time - pass.time)
                    }
                }
                guard let event = landing ?? contact else { return }
                let pass = window.contains { $0.kind == .crossing && abs($0.time - event.time) < 0.15 }
                let until = min(limit, event.time + (pass ? 1.0 : 0) + Rally.defaultReactionSeconds)
                guard until > edge, !locked(clip.end, until),
                      !cues.contains(where: { clip.end <= $0.time && $0.time < until && $0.kind == .serve }) else { return }
                clip.extendForReaction(to: until)
                let notes = clip.reconstruction?.cutNotes ?? []
                clip.reconstruction?.cutNotes = notes + [landing != nil ? "末段过网后对侧落台，保留接球画面。" : "剪点附近击球与声音同步，补足收尾画面。"]
            }
            var removed = Set<UUID>()
            for (index, cut) in local.enumerated() {
                guard !cut.keepsTimingOnAnalysis, !cut.visualVerified, !locked(cut.start, cut.end) else { continue }
                let next = index + 1 < local.count ? local[index + 1].start : scope.end
                let limit = min(next, cut.end + 0.6)
                let nearby = tracks.filter { cut.start <= $0.start && $0.start < limit && !locked($0.start, $0.end) }
                let evidence = cues.filter { cut.start <= $0.time && $0.time < cut.end }
                let service = evidence.contains { $0.kind == .serve }
                let exchange = zip(nearby, nearby.dropFirst()).contains {
                    $0.from != $1.from && (0.16...1.6).contains($1.start - $0.start)
                }
                let sustained = nearby.contains { $0.end - $0.start >= 0.30 }
                let shortPoint = evidence.contains { $0.kind == .net || $0.kind == .long } ||
                    (service && (!nearby.isEmpty || evidence.contains { $0.kind == .bounce }))
                if !exchange && !sustained && !shortPoint {
                    // A local tracking dropout is inconclusive, even in a well-lit game.
                    let hasContext = tracks.contains { $0.end <= cut.start && cut.start - $0.end <= 15 } ||
                        tracks.contains { cut.end <= $0.start && $0.start - cut.end <= 15 }
                    if hasContext { removed.insert(cut.id) }
                    continue
                }
                // The first visible flight can begin well after the server settled.
                // Back up to the preparation cue only when a toss leads directly
                // into that flight, with no intervening pass or prior cut.
                if let first = nearby.first, first.start - cut.start < 1.2,
                   first.end - first.start >= 0.3,
                   let toss = cues.last(where: { [.serve, .toss].contains($0.kind) &&
                       (0.1...1.1).contains(first.start - $0.time) }),
                   let setup = cues.first(where: { $0.kind == .strike && $0.side == toss.side &&
                       (0.25...1.8).contains(toss.time - $0.time) && $0.time < cut.start }),
                   !cues.contains(where: { setup.time < $0.time && $0.time < toss.time &&
                       [.crossing, .tableExit, .serviceLet, .net, .long].contains($0.kind) }),
                   !locked(setup.time, cut.start),
                   !result.contains(where: { $0.id != cut.id && setup.time < $0.end && $0.start < cut.start }),
                   let i = result.firstIndex(where: { $0.id == cut.id }) {
                    result[i].start = setup.time
                    let notes = result[i].reconstruction?.cutNotes ?? []
                    result[i].reconstruction?.cutNotes = notes + ["抛球紧接连续球路，保留同侧发球准备动作。"]
                }
                // After a sustained exchange, a foreground crossing can keep the
                // machine alive through retrieval. Require either a synchronized
                // impact or a tracked landing and return followed by silence.
                func lastContact(at tail: EndingFlight) -> TimelineEvent? {
                    if let hit = evidence.last(where: {
                        [.impact, .softImpact].contains($0.kind) && abs($0.time - tail.end) < 0.18
                    }) { return hit }
                    guard nearby.count >= 5, let prior = nearby.dropLast().last,
                          prior.from != tail.from, (0...0.8).contains(tail.start - prior.end),
                          evidence.contains(where: { $0.kind == .bounce && $0.side == tail.from &&
                              abs($0.time - prior.end) <= 0.15 }) else { return nil }
                    return evidence.last { $0.kind == .strike && $0.side == prior.from &&
                        (0...0.25).contains($0.time - tail.end) }
                }
                if nearby.count >= 4, let tail = nearby.last,
                   cut.pointTime - tail.end > 3, tail.end < cut.end,
                   zip(nearby, nearby.dropFirst()).count(where: {
                       $0.from != $1.from && (0...1.2).contains($1.start - $0.end)
                   }) >= 3,
                   let hit = lastContact(at: tail),
                   !evidence.contains(where: { (0.2...3).contains($0.time - tail.end) &&
                       [.impact, .softImpact, .serviceLet, .net, .long, .tableExit].contains($0.kind) }),
                   let i = result.firstIndex(where: { $0.id == cut.id }) {
                    let finish = max(hit.time, tail.end) + 0.35
                    result[i].motionEnd = finish
                    result[i].reactionStart = finish
                    result[i].end = finish + Rally.defaultReactionSeconds
                    result[i].reconstruction?.last = finish
                    result[i].reconstruction?.endingReview = [RallyDecision(time: finish, title: "复查收尾",
                        detail: "连续往返后击球线索与末段轨迹相符，随后三秒没有新球路或击球声。", sources: [hit.id])]
                    continue
                }
                // A short automatic clip may stop at the first crossing. Keep the
                // receiver's stroke visible without moving the proposed score time.
                if let tail = nearby.last, tail.end >= cut.end - 0.9,
                   let i = result.firstIndex(where: { $0.id == cut.id }) {
                    let buffer = sustained && !exchange ? 0.8 : 0.35
                    let end = min(next, tail.end + buffer + Rally.defaultReactionSeconds)
                    if !locked(cut.start, end) { result[i].extendForReaction(to: end) }
                }
                if (exchange || sustained), let i = result.firstIndex(where: { $0.id == cut.id }) {
                    followThrough(&result[i], before: next)
                }
                // An audio-only tail can start in the middle of a continuous exchange.
                if index > 0, cut.reconstruction?.qualification == nil, !service, exchange,
                   let first = nearby.first, let last = nearby.last,
                   let i = result.firstIndex(where: { $0.id == local[index - 1].id }),
                   !removed.contains(result[i].id), !result[i].keepsTimingOnAnalysis, !result[i].visualVerified,
                   !locked(result[i].start, cut.end), (0...0.25).contains(cut.start - result[i].end),
                   last.end <= cut.end,
                   let prior = tracks.last(where: { result[i].start <= $0.start && $0.end <= result[i].end }),
                   prior.from != first.from, first.start - prior.end < 1.2,
                   !cues.contains(where: { prior.end <= $0.time && $0.time <= first.start &&
                       [.serve, .net, .long, .tableExit, .serviceLet].contains($0.kind) }) {
                    result[i].end = cut.end
                    result[i].motionEnd = last.end
                    result[i].reactionStart = last.end
                    result[i].reconstruction?.last = last.end
                    result[i].reconstruction?.continuation = RallyDecision(time: first.start,
                        title: "连续回球", detail: "剪点两侧球路连续反向，未见新发球，合并声音片段。")
                    removed.insert(cut.id)
                }
            }
            result.removeAll { removed.contains($0.id) }
            // Recover a serve and reply even when the initial crossing was lost.
            // Never resurrect a previously rejected gap or alter an existing cut.
            for (i, flight) in tracks.enumerated() {
                let start = max(scope.start, flight.start - 1.5)
                let reply = tracks.dropFirst(i + 1).prefix { $0.start - flight.end < 1.25 }
                    .first { $0.start >= flight.end && $0.from != flight.from }
                let finish: Double
                if let reply, cues.contains(where: { $0.kind == .crossing && $0.side == flight.from &&
                    flight.start - 0.15 <= $0.time && $0.time <= flight.end + 0.15 }) {
                    finish = reply.end
                } else if flight.end - flight.start >= 0.4,
                          cues.contains(where: { $0.kind == .strike && $0.side == flight.from &&
                              flight.start - 0.25 <= $0.time && $0.time <= flight.start + 0.1 }),
                          cues.contains(where: { $0.kind == .strike && $0.side == flight.from.opposite &&
                              flight.end - 0.06 <= $0.time && $0.time <= flight.end + 0.25 }) {
                    finish = flight.end + 0.85
                } else { continue }
                let end = min(scope.end, finish + 1.2)
                guard finish < end, !locked(start, end),
                      !events.contains(where: { start <= $0.time && $0.time <= end &&
                        ($0.status == .excluded || $0.kind == .serviceLet) }),
                      !cuts.contains(where: { $0.start < end && start < $0.end }),
                      !result.contains(where: { $0.start < end && start < $0.end }) else { continue }
                var clip = Rally(start: start, end: end, score: 0, impulseCount: 0, isHighlightCandidate: false, included: false)
                clip.motionEnd = finish
                clip.reactionStart = finish
                clip.reconstruction = RallyExplanation(existence: "空档复查 · 主桌球路", start: "首段球路前预留发球准备",
                    end: "按回球线索估计", outcome: "待判分", transitions: ["主桌连续球路与两端击球或反向回球相符。"],
                    first: flight.start, last: finish, requiresReview: true)
                let limit = result.filter { $0.start >= end }.map(\.start).min() ?? scope.end
                followThrough(&clip, before: limit)
                result.append(clip)
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    // Two samplings of the same pass are still one pass. In the short
    // reset between two reviewed points require independent play evidence.
    static func isUncorroboratedPass(_ cue: TimelineEvent, between previous: Rally?, and next: Rally?,
                                     events: [TimelineEvent], flights: [EndingFlight],
                                     retained: Set<TimelineEvent.Key>) -> Bool {
        guard let previous, let next, previous.isBoundaryConfirmed, next.isBoundaryConfirmed,
              previous.end < cue.time, cue.time < next.start, next.start - previous.end <= 6,
              let direction = cue.side else { return false }
        let range = previous.end..<next.start
        if retained.contains(where: { range.contains($0.time) }) { return false }
        // Ignore trailing noise from the preceding rally and unrelated
        // crossings near the next setup. Keep any explicit serve or ending.
        if events.contains(where: { event in
            guard range.contains(event.time), event.status == .observed else { return false }
            if [.serve, .net, .long, .doubleBounce, .serviceLet].contains(event.kind) { return true }
            guard abs(event.time - cue.time) <= 1.25 else { return false }
            return [.impact, .softImpact].contains(event.kind) ||
                (event.kind == .crossing && event.side == direction.opposite)
        }) { return false }
        return !flights.contains { range.contains($0.start) && $0.from == direction.opposite }
    }

    static func recheckRallyCuts(
        _ url: URL, cuts: [Rally], scopes: [AnalysisRange], protected: [Rally], evidence: [TimelineEvent],
        baselineFlights: [EndingFlight], retainedEvents: Set<TimelineEvent.Key> = [], reviewedGaps: [AnalysisRange] = [],
        recheckedServes: [TimelineEvent.Key: Double] = [:],
        table: TableLayout, turns: Int,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Rally] {
        if table.sideViewNetCentre != nil, table.playerBounds.isEmpty,
           let left = table.points.map(\.x).min(), let right = table.points.map(\.x).max(), right - left >= 0.15 {
            return reconcileObliqueCuts(cuts, scopes: scopes, protected: protected, events: evidence,
                flights: baselineFlights, retained: retainedEvents, reviewed: reviewedGaps)
        }
        guard table.sideViewNetCentre != nil, table.playerBounds.count == 2 else { return cuts }
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await video.load(.naturalSize, .preferredTransform)
        guard max(size.width, size.height) > 680 else { return cuts }
        let display = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: 0).rotated(turns).orientation
        let transform = DisplayTransform(source: size, rotation: display)
        let visual = evidence.filter { $0.status == .observed }
        let audioEvents = visual.filter { [.impact, .softImpact].contains($0.kind) }
        let audio = audioEvents.map(\.time)
        let passes = visual.filter { $0.kind == .crossing }
        let localTosses = visual.filter { [.toss, .serve].contains($0.kind) }
        let crossingCues = evidence.filter { $0.kind == .crossing && $0.status != .inferred }
        let preservedTimes = retainedEvents.map(\.time)

        var checked = cuts
        var removed: Set<UUID> = []
        var rejectedRanges: [AnalysisRange] = []
        for (index, clip) in cuts.enumerated() {
            try Task.checkCancellation()
            await progress(0.65 * Double(index) / Double(cuts.count))
            guard let scope = scopes.first(where: { $0.start <= clip.start && clip.pointTime < $0.end }) else { continue }
            let before = index > 0 ? cuts[index - 1].endWithoutReaction : scope.start
            let reviewedBoundary = protected.filter { $0.start < clip.start }.map(\.end).max() ?? scope.start
            let lead = max(scope.start, reviewedBoundary, before, clip.start - 2.2)
            let nearbyPasses = passes.filter { clip.start <= $0.time && $0.time <= clip.pointTime }
            let hasRetainedEvidence = preservedTimes.contains { clip.start <= $0 && $0 <= clip.end }
            if !hasRetainedEvidence && isSupersededServiceClip(clip, starts: recheckedServes, scope: scope) {
                removed.insert(clip.id)
                rejectedRanges.append(.init(start: clip.start, end: clip.end))
                if index > 0, checked[index - 1].start >= scope.start {
                    checked[index - 1].reconstruction?.reactionEndLimit = clip.start
                }
                continue
            }
            if let opening = replacementServeCue(clip, tosses: localTosses, retained: preservedTimes) {
                let detail = try readVideo(asset, track: video, start: max(lead, opening.toss.time - 0.85),
                    end: min(clip.end, opening.impact + 3.55), search: table.searchBounds,
                    transform: transform, players: table.playerBounds, sampleSize: 1100, recoveryTable: table)
                let flights = EndingFlight.coalesced(endingFlights(detail.transients, table: table, obstructions: detail.obstructions))
                if let verified = recoverRealServe(clip, earlier: opening.earlier, toss: opening.toss,
                    impact: opening.impact, flights: flights, audio: audioEvents, lower: lead) {
                    checked[index] = verified
                    continue
                }
            }
            let weakCut = (1.8...9).contains(clip.duration) && clip.reconstruction?.hasExchange != true &&
                !hasRetainedEvidence &&
                !nearbyPasses.contains { pass in nearbyPasses.contains { $0.side == pass.side?.opposite } }
            if weakCut, let bounds = table.poseBounds,
               let cue = deliveryCue(in: clip, passes: nearbyPasses, flights: baselineFlights, impacts: visual) {
                let window = AnalysisRange(start: max(scope.start, cue.time - 1.40), end: min(clip.end, cue.time + 0.38))
                let poses = try await recheckPoses(asset, track: video, window: window, bounds: bounds, display: display)
                if let sender = cue.side, ServeActivityDetector.isCasualDelivery(in: poses, sender: sender, crossing: cue.time, bounds: bounds) {
                    removed.insert(clip.id)
                    rejectedRanges.append(.init(start: clip.start, end: clip.end))
                    // Removing a candidate must not add its dead time to the preceding point.
                    if index > 0, checked[index - 1].start >= scope.start {
                        checked[index - 1].reconstruction?.reactionEndLimit = clip.start
                    }
                    continue
                }
            }
            let possibleLead = clip.start - lead >= 0.5 && localTosses.contains { lead <= $0.time && $0.time <= clip.start + 0.30 }
            guard weakCut || possibleLead else { continue }
            let stop = min(scope.end, weakCut ? clip.endWithoutReaction : clip.start + 2.8)
            guard stop - lead >= 0.9 else { continue }
            let detail = try readVideo(asset, track: video, start: lead, end: stop, search: table.searchBounds,
                                       transform: transform, players: table.playerBounds, sampleSize: 1100, recoveryTable: table)
            let events = detail.traces.flatMap { timelineEvents(in: $0, table: table) }
            let stable = detailedCrossings(flights: detail.flights, transients: detail.transients, table: table)

            let blockedVisual = weakCut && obstructedVisualFallback(clip, evidence: evidence, stable: stable,
                                                                    flights: baselineFlights, obstructions: detail.obstructions)
            if blockedVisual || (weakCut && obstructedAudioFallback(clip, crossings: crossingCues, stable: stable,
                                                                   flights: baselineFlights, motion: detail.movement,
                                                                   obstructions: detail.obstructions)) {
                removed.insert(clip.id)
                rejectedRanges.append(.init(start: clip.start, end: clip.end))
                if index > 0, checked[index - 1].start >= scope.start {
                    checked[index - 1].reconstruction?.reactionEndLimit = clip.start
                }
                continue
            }
            if weakCut && foregroundOnly(clip, events: events, stable: stable, movement: detail.movement,
                                         obstructions: detail.obstructions, audio: audio) {
                removed.insert(clip.id)
                continue
            }
            guard possibleLead else { continue }
            let related = events.filter { pass in
                pass.kind == .crossing && pass.status == .observed && crossingCues.contains { cue in
                    pass.side == cue.side && abs(pass.time - cue.time) <= 0.12
                }
            }
            let flights = EndingFlight.coalesced(endingFlights(detail.transients, table: table, obstructions: detail.obstructions))
            guard let start = recheckedServeLead(clip, limit: lead, tosses: localTosses, detailed: events,
                passes: stable + related, flights: flights, movement: detail.movement, audio: audio) else { continue }
            checked[index].start = start
            let note = "局部原画复查找到发球前动作，剪点提前至 " + sequenceTime(start) + "。"
            checked[index].reconstruction?.cutNotes = (clip.reconstruction?.cutNotes ?? []) + [note]
        }

        checked.removeAll { removed.contains($0.id) }
        // Search only where the initial scan has a real flight cue that no cut covers.
        // Silence cannot rule out a short point when the return is missed or very soft.
        let anchors = crossingCues.filter { cue in
            cue.status != .excluded && baselineFlights.contains { agrees($0, with: cue) } &&
                !rejectedRanges.contains { $0.start <= cue.time && cue.time <= $0.end }
        }
        for (index, cue) in anchors.enumerated() {
            try Task.checkCancellation()
            await progress(0.65 + 0.27 * Double(index) / Double(anchors.count))
            guard let scope = scopes.first(where: { $0.start <= cue.time && cue.time < $0.end }) else { continue }
            let occupied = checked + protected
            guard !occupied.contains(where: { $0.start - 0.18 <= cue.time && cue.time <= $0.end + 0.28 }) else { continue }
            guard !reviewedGaps.contains(where: { $0.start <= cue.time && cue.time < $0.end }) else { continue }
            let previous = occupied.filter { $0.end < cue.time }.max { $0.end < $1.end }
            let lower = max(scope.start, previous?.end ?? scope.start, cue.time - 2.1)
            let next = occupied.filter { $0.start > cue.time }.min(by: { $0.start < $1.start })
            if let previous, let next, scope.start <= previous.start, next.end <= scope.end,
               isUncorroboratedPass(cue, between: previous, and: next, events: visual,
                                    flights: baselineFlights, retained: retainedEvents) { continue }
            let nextIndex = next.flatMap { neighbor in checked.firstIndex(where: { $0.id == neighbor.id }) }
            var boundary = next?.start ?? scope.end
            if let next, nextIndex != nil, let proof = next.reconstruction, proof.hasExchange == true {
                let first = min(proof.first, next.detectedImpacts.first ?? proof.first)
                // The next cut may begin in unused padding. Allow a look past that
                // cut's start when its own first evidence leaves room for a separate point.
                if first - max(cue.time, next.start) >= 2,
                   !preservedTimes.contains(where: { next.start <= $0 && $0 <= first }) {
                    boundary = max(boundary, min(next.start + 1.25, first - 0.95))
                }
            }
            let upper = min(scope.end, boundary, cue.time + 2.25)
            guard cue.time - lower >= 0.85, upper - cue.time >= 0.8 else { continue }
            let detail = try readVideo(asset, track: video, start: lower, end: upper, search: table.searchBounds,
                                       transform: transform, players: table.playerBounds, sampleSize: 1100, recoveryTable: table)
            let incoming = localMovement(detail.movement, from: cue.time - 0.65, to: cue.time)
            let response = localMovement(detail.movement, from: cue.time, to: cue.time + 0.65)
            guard incoming.count(where: bothPlayersActive) >= 4, response.count(where: bothPlayersActive) >= 4,
                  detail.obstructions.count(where: { abs($0 - cue.time) <= 0.65 }) < 2 else { continue }
            let flights = EndingFlight.coalesced(endingFlights(detail.transients, table: table, obstructions: detail.obstructions))
            guard let flight = flights.first(where: { agrees($0, with: cue) }) else { continue }
            let hasCrossing = detailedCrossings(flights: detail.flights, transients: detail.transients, table: table)
                .contains { $0.side == cue.side && abs($0.time - cue.time) <= 0.16 } ||
                (cue.status == .observed && detail.traces.contains { path in
                    rallySignals(in: path, table: table).contains {
                        $0.kind == .crossing && $0.fromSide == cue.side && abs($0.time - cue.time) <= 0.16
                    }
                })
            // A marginal crossing may still have a continuous directed flight
            // in both scans. Keep this as a provisional short rally for review.
            let continuous = cue.status == .uncertain && flight.end - flight.start >= 0.39 &&
                baselineFlights.contains { agrees($0, with: cue) && $0.end - $0.start >= 0.39 }
            guard hasCrossing || continuous else { continue }
            let start = max(lower, cue.time - 1.45)
            // End at the first sustained break in two-player motion, bounded by neighbours.
            let recoveryTail = localMovement(detail.movement, from: cue.time + 0.42, to: min(upper, cue.time + 1.55))
            let stopped = recoveryTail.indices.first { i in
                let after = recoveryTail[i...].prefix(5)
                guard after.count == 5, let last = after.last else { return false }
                return last.time - recoveryTail[i].time <= 0.43 &&
                    after.count(where: bothPlayersActive) <= 1
            }.map { recoveryTail[$0].time }
            let ending = min(upper - 0.15, stopped ?? cue.time + 1.55)
            let reason = "两种采样精度看到同方向过网，过网前后双方都有动作。短回合起止待核对。"
            let review = RallyExplanation(existence: "原画补回 · 短回合待核对", start: "保留过网前的准备",
                end: "估计在双方动作减弱后结束", outcome: "待判分", transitions: [reason], first: cue.time,
                last: ending, requiresReview: true, qualification: .init(time: cue.time, title: "双重画面核实", detail: reason, sources: [cue.id]))
            let end = min(upper, ending + 0.55)
            if let nextIndex, checked[nextIndex].start < end {
                let notes = checked[nextIndex].reconstruction?.cutNotes ?? []
                checked[nextIndex].reconstruction?.cutNotes = notes + ["独立短回合结束于 " + sequenceTime(end) + "，缩去本段重叠的前垫。"]
                checked[nextIndex].start = end
            }
            checked.append(Rally(start: start, end: end, score: 0, impulseCount: 0,
                isHighlightCandidate: false, included: false, reviewSuggestion: RallyReviewSuggestion(shortRally: true),
                motionEnd: ending, reconstruction: review))
        }
        if let bounds = table.poseBounds {
            let occupied = (checked + protected).map { AnalysisRange(start: $0.start, end: $0.end) } + rejectedRanges + reviewedGaps
            let gaps = uncoveredRanges(in: scopes, subtracting: occupied)
            let candidates = quietServeCandidates(in: gaps, events: visual)
            for (index, candidate) in candidates.enumerated() {
                try Task.checkCancellation()
                await progress(0.92 + 0.04 * Double(index) / Double(candidates.count))
                let window = AnalysisRange(start: max(candidate.gap.start, candidate.contact.time - 1.55),
                                           end: min(candidate.gap.end, candidate.response.time + 0.25))
                let poses = try await recheckPoses(asset, track: video, window: window, bounds: bounds, display: display)
                guard let serve = ServeActivityDetector.shortServe(in: poses, contact: candidate.contact.time,
                                                                  end: candidate.response.time, bounds: bounds) else { continue }
                let start = max(candidate.gap.start, serve.toss - 0.82)
                let point = min(candidate.gap.end, candidate.response.time + 0.17)
                let tail = min(candidate.gap.end, point + 0.35)
                guard !checked.contains(where: { $0.start < tail && start < $0.end }),
                      !protected.contains(where: { $0.start < tail && start < $0.end }) else { continue }
                let reason = "空档里看到了抛球、挥拍和接发侧动作，两个弱声响与画面相符。"
                let decision = RallyDecision(time: serve.toss, title: "原画补回 · 发球与接发动作", detail: reason,
                                             sources: [candidate.activity.id, candidate.contact.id, candidate.response.id])
                let review = RallyExplanation(existence: decision.title, start: "从抛球前的准备开始",
                    end: "估计在接发动作后结束，剪点待核对", outcome: "待判分", transitions: [reason],
                    first: serve.toss, last: point, requiresReview: false, decisions: [decision], qualification: decision,
                    proposedRange: .init(start: start, end: tail))
                checked.append(Rally(start: start, end: tail, score: 0, impulseCount: 2, isHighlightCandidate: false,
                    lastImpact: candidate.response.time, detectedImpacts: [candidate.contact.time, candidate.response.time],
                    observedServeSide: serve.side, motionEnd: point, reconstruction: review))
            }
        }
        let occupied = (checked + protected).map { AnalysisRange(start: $0.start, end: $0.end) } + rejectedRanges + reviewedGaps
        let gaps = uncoveredRanges(in: scopes, subtracting: occupied)
        let exchanges = alternatingFlightCandidates(in: gaps, events: evidence, flights: baselineFlights)
        for (index, candidate) in exchanges.enumerated() {
            try Task.checkCancellation()
            await progress(0.96 + 0.02 * Double(index) / Double(exchanges.count))
            let window = candidate.window
            guard !checked.contains(where: { $0.start < window.end && window.start < $0.end }) else { continue }
            let detail = try readVideo(asset, track: video, start: window.start, end: window.end, search: table.searchBounds,
                                       transform: transform, players: table.playerBounds, sampleSize: 1100, recoveryTable: table)
            let verified = EndingFlight.coalesced(endingFlights(detail.transients, table: table, obstructions: detail.obstructions))
            guard confirmsAlternatingFlights(candidate.flights, with: verified, movement: detail.movement,
                                             obstructions: detail.obstructions),
                  let last = candidate.flights.last else { continue }
            let point = min(window.end - 0.15, last.end + 0.55)
            let reason = "两次画面采样都看到了三段方向交替的短球路，前面有发球线索，交手时双方都有动作。"
            let decision = RallyDecision(time: candidate.toss.time, title: "原画补回 · 短球路往返",
                                         detail: reason, sources: [candidate.toss.id, candidate.activity.id])
            let range = AnalysisRange(start: window.start, end: min(window.end, point + 0.25))
            let review = RallyExplanation(existence: decision.title, start: "保留抛球前的准备",
                end: "保留末段球路和收拍，待核对", outcome: "待判分", transitions: [reason],
                first: candidate.toss.time, last: point, requiresReview: true, decisions: [decision],
                qualification: decision, proposedRange: range, hasExchange: true)
            checked.append(Rally(start: range.start, end: range.end, score: 0, impulseCount: 0,
                isHighlightCandidate: false, included: false, motionEnd: point, reconstruction: review))
        }
        if table.exchangeBounds.isEmpty {
            checked.removeAll {
                isClippedFallbackTail($0, protected: protected, flights: baselineFlights, retained: retainedEvents)
            }
            let blocked = rejectedRanges + reviewedGaps + protected.map { AnalysisRange(start: $0.start, end: $0.end) }
            let short = shortExchanges(in: scopes, cuts: checked, blocked: blocked, events: evidence,
                                       flights: baselineFlights, retained: retainedEvents)
            for (index, candidate) in short.enumerated() {
                try Task.checkCancellation()
                await progress(0.98 + 0.02 * Double(index) / Double(short.count))
                let window = candidate.range
                guard !checked.contains(where: {
                    $0.id != candidate.replacing && $0.start < window.end && window.start < $0.end
                }) else { continue }
                let detail = try readVideo(asset, track: video, start: window.start, end: window.end,
                    search: table.searchBounds, transform: transform, players: table.playerBounds,
                    sampleSize: 1100, recoveryTable: table)
                let flights = endingFlights(detail.transients, table: table, obstructions: detail.obstructions)
                if let clip = verifyShortExchange(candidate, detail: EndingFlight.coalesced(flights),
                    movement: detail.movement, obstructions: detail.obstructions,
                    events: detail.traces.flatMap({ timelineEvents(in: $0, table: table) })) {
                    checked.removeAll { $0.id == candidate.replacing }
                    checked.append(clip)
                }
            }
        }
        let unavailable = (checked + protected).map { AnalysisRange(start: $0.start, end: $0.end) } + rejectedRanges + reviewedGaps
        let free = uncoveredRanges(in: scopes, subtracting: unavailable)
        let probes = activityProbes(gaps: free, events: visual, flights: baselineFlights)
        for probe in probes {
            try Task.checkCancellation()
            let window = probe.window
            guard !checked.contains(where: { $0.start < window.end && window.start < $0.end }) else { continue }
            let detail = try readVideo(asset, track: video, start: window.start, end: window.end,
                search: table.searchBounds, transform: transform, players: table.playerBounds,
                sampleSize: 1100, recoveryTable: table)
            let paths = endingFlights(detail.transients, table: table, obstructions: detail.obstructions)
            guard let clip = verifyActivity(probe, flights: EndingFlight.coalesced(paths),
                details: detail.traces.flatMap { timelineEvents(in: $0, table: table) },
                obstructions: detail.obstructions) else { continue }
            if let preceding = checked.filter({ $0.end <= window.start }).max(by: { $0.end < $1.end }),
               scopes.contains(where: { $0.start <= preceding.start && window.end <= $0.end }),
               !protected.contains(where: { $0.start < window.start && preceding.start < $0.end }),
               isSetupPass(preceding, before: probe, events: visual, flights: baselineFlights, retained: retainedEvents) {
                checked.removeAll { $0.id == preceding.id }
            }
            checked.append(clip)
        }
        checked.sort { $0.start < $1.start }
        let sortedFlights = baselineFlights.sorted { $0.start < $1.start }
        let sortedEvidence = visual.sorted { $0.time < $1.time }
        for i in checked.indices {
            let cut = checked[i]
            guard let scope = scopes.first(where: { $0.start <= cut.start && cut.end <= $0.end }),
                  !protected.contains(where: { $0.start < cut.end && cut.start < $0.end }) else { continue }
            let next = i + 1 < checked.count ? checked[i + 1].start : scope.end
            let fixed = protected.filter { $0.start >= cut.end }.map(\.start).min() ?? scope.end
            let limit = min(scope.end, next, fixed, cut.reconstruction?.reactionEndLimit ?? next)
            guard !reviewedGaps.contains(where: { $0.start < min(limit, cut.end + 2) && cut.start < $0.end }) else { continue }
            refineExchangeEnd(&checked[i], limit: limit, evidence: sortedEvidence, flights: sortedFlights, retained: retainedEvents)
        }
        await progress(1)
        return checked
    }

    // Reconcile the last crossing with the actual burst of alternating flights.
    // A weak single crossing may be followed by a return hidden by the net.
    // Conversely, isolated overlapping traces after a long rally can be retrieval.
    static func refineExchangeEnd(_ clip: inout Rally, limit: Double, evidence: [TimelineEvent],
                                  flights: [EndingFlight], retained: Set<TimelineEvent.Key>) {
        guard !clip.keepsTimingOnAnalysis, !clip.visualVerified, var proof = clip.reconstruction,
              proof.endingReview == nil, proof.qualification != nil,
              proof.hasExchange == false && clip.duration < 3 || proof.hasExchange == true && clip.duration >= 9
        else { return }
        let stop = min(limit, clip.end + 2)
        guard !retained.contains(where: { clip.start <= $0.time && $0.time <= stop }) else { return }
        let index = flights.firstIndex(atOrAfter: clip.start, by: \.start)
        let local = flights[index...].prefix { $0.start < stop }.filter { $0.end <= stop && $0.end - $0.start >= 0.13 }
        guard local.count >= 3 else { return }
        let first = evidence.firstIndex(atOrAfter: clip.start, by: \.time)
        let cues = evidence[first...].prefix { $0.time < stop }
        let finish: Double
        let note: String
        let source: TimelineEvent
        if proof.hasExchange == false {
            let a = local[0], b = local[1], c = local[2]
            guard proof.qualification?.sources.first?.kind == .toss,
                  a.from == proof.qualification?.sources.first?.side,
                  a.start <= clip.pointTime, a.end >= clip.pointTime - 0.15,
                  a.from != b.from, b.from != c.from,
                  (-0.08...0.7).contains(b.start - a.end), (-0.08...0.7).contains(c.start - b.end),
                  c.end > clip.pointTime + 0.45,
                  let pause = cues.first(where: { $0.kind == .pause && (0...0.65).contains($0.time - c.end) }),
                  cues.contains(where: { $0.kind == .strike && $0.side == c.from.opposite &&
                      c.end <= $0.time && $0.time <= pause.time }),
                  !cues.contains(where: { [.pause, .serve, .serviceLet].contains($0.kind) &&
                      a.start < $0.time && $0.time < c.end }) else { return }
            finish = pause.time
            source = pause
            note = "首次过网后仍有两段反向球路和接球动作，保留至双方停拍。"
            proof.hasExchange = true
        } else {
            let chain = local.prefix { $0.start <= clip.pointTime }
            guard chain.count >= 8, let split = zip(chain, chain.dropFirst()).first(where: {
                $1.start - $0.end >= 1.8
            }), split.0.end - clip.start >= 6, clip.pointTime - split.0.end > 2,
            let hit = cues.last(where: { $0.kind == .impact && abs($0.time - split.0.end) < 0.5 }),
            !cues.contains(where: { $0.time > split.0.end + 0.5 && $0.time <= clip.end &&
                [.impact, .bounce, .serve, .net, .tableExit].contains($0.kind) }) else { return }
            let run = chain.prefix { $0.start < split.1.start }
            let tail = chain.dropFirst(run.count)
            guard zip(run, run.dropFirst()).count(where: { $0.from != $1.from }) >= 6,
                  tail.count >= 2, tail.allSatisfy({ $0.end - $0.start < 0.3 }),
                  zip(tail, tail.dropFirst()).contains(where: { $0.from != $1.from && $1.start < $0.end - 0.06 }),
                  !zip(tail, tail.dropFirst()).contains(where: { $0.from != $1.from && $1.start >= $0.end }) else { return }
            finish = split.0.end + 0.25
            source = hit
            note = "连续对拉结束后球路中断，后续短轨迹同时反向重叠，未见新的落台或强击球声。"
        }
        let decision = RallyDecision(time: finish, title: "复查收尾", detail: note, sources: [source.id])
        proof.endingReview = [decision]
        proof.end = note
        proof.last = finish
        proof.cutNotes = (proof.cutNotes ?? []) + [note]
        clip.reconstruction = proof
        clip.motionEnd = finish
        clip.reactionStart = finish
        clip.end = finish
    }


    // Reconciliation clips weak detections at protected boundaries. A leftover
    // sound or pickup after the cut is not evidence of a second service.
    static func isClippedFallbackTail(_ clip: Rally, protected: [Rally], flights: [EndingFlight],
                                      retained: Set<TimelineEvent.Key>) -> Bool {
        guard clip.softAudioRecovery == true, !clip.visualVerified, clip.reconstruction?.qualification == nil,
              !flights.isEmpty, let original = clip.reconstruction?.first, original <= clip.start - 0.75,
              protected.contains(where: { $0.end == clip.start && $0.start <= clip.start - 0.75 }),
              !retained.contains(where: { clip.start <= $0.time && $0.time < clip.end }) else { return false }
        return !flights.contains { $0.start >= clip.start && $0.end <= clip.end && $0.end > clip.start + 0.4 }
    }

    // On an oblique table the two exchange regions may overlap. The wider
    // player regions still work, but are only useful alongside directed flights.
    struct ShortExchange {
        let outbound: EndingFlight
        let lead: TimelineEvent
        let contact: TimelineEvent
        let returns: [EndingFlight]
        let range: AnalysisRange
        let replacing: UUID?
    }

    static func shortExchanges(in scopes: [AnalysisRange], cuts: [Rally], blocked: [AnalysisRange],
                               events: [TimelineEvent], flights: [EndingFlight],
                               retained: Set<TimelineEvent.Key>) -> [ShortExchange] {
        let ordered = flights.sorted { $0.start < $1.start }
        let cues = events.filter { $0.status == .observed }.sorted { $0.time < $1.time }
        var result: [ShortExchange] = []
        for (index, flight) in ordered.enumerated() {
            let t = flight.start
            guard (0.16...0.75).contains(flight.end - t),
                  let scope = scopes.first(where: { $0.start <= t && flight.end < $0.end }) else { continue }
            let nearby = cues[cues.firstIndex(atOrAfter: max(scope.start, t - 1.4), by: \.time)...]
                .prefix { $0.time < min(t + 1.55, scope.end) }
            let replies = ordered.dropFirst(index + 1).prefix { $0.start <= t + 1.55 }.filter {
                $0.from != flight.from && $0.start >= flight.end - 0.05 && $0.end < scope.end
            }
            let toss = nearby.last {
                $0.side == flight.from && [.serve, .toss].contains($0.kind) && $0.time <= t - 0.10
            }
            let hit = nearby.first {
                $0.side == flight.from && $0.kind == .strike && (-0.45...0.12).contains($0.time - t)
            }
            // A sound can locate the serve only when multiple return traces already exist.
            let impact = replies.count >= 2 && flight.end - t >= 0.35 ? nearby.last {
                $0.kind == .impact && (-0.65...0).contains($0.time - t)
            } : nil
            guard let lead = toss ?? hit ?? impact,
                  let contact = nearby.first(where: {
                      $0.side != nil && $0.side != flight.from && [.strike, .bounce].contains($0.kind) &&
                          (0.18...1.5).contains($0.time - t)
                  }),
                  !replies.isEmpty || (hit != nil && nearby.contains {
                      $0.kind == .strike && $0.side == flight.from && $0.time > contact.time + 0.22
                  }) else { continue }

            let overlap = cuts.filter { $0.start <= t && t < $0.end }
            guard overlap.count <= 1 else { continue }
            if let cut = overlap.first {
                guard !cut.keepsTimingOnAnalysis, !cut.visualVerified, cut.reconstruction?.hasExchange != true,
                      cut.softAudioRecovery == true || cut.reconstruction?.requiresReview == true,
                      !retained.contains(where: { cut.start <= $0.time && $0.time < cut.end }),
                      !ordered.dropFirst(index + 1).prefix(while: { $0.start < cut.endWithoutReaction })
                        .contains(where: { $0.start > t + 2.2 }) else { continue }
            }
            let other = cuts.filter { $0.id != overlap.first?.id }
            let lower = max(scope.start, other.filter { $0.end <= t }.map(\.end).max() ?? scope.start)
            let upper = min(scope.end, other.filter { $0.start > t }.map(\.start).min() ?? scope.end)
            let range = AnalysisRange(start: max(lower, min(t - 1.45, lead.time - 0.5)), end: min(upper, t + 2.85))
            guard range.start <= lead.time, t - range.start >= 0.7, range.end >= contact.time + 0.4,
                  !blocked.contains(where: { $0.start < range.end && range.start < $0.end }) else { continue }
            result.append(ShortExchange(outbound: flight, lead: lead, contact: contact, returns: replies,
                                        range: range, replacing: overlap.first?.id))
        }
        return result
    }

    static func verifyShortExchange(_ candidate: ShortExchange, detail: [EndingFlight], movement: [PlayerMotion],
                                    obstructions: [Double], events: [TimelineEvent]) -> Rally? {
        let flight = candidate.outbound, t = flight.start
        let interval = (t - 0.3)...(t + 1.4)
        guard obstructions.count(where: interval.contains) < 2,
              movement.count(where: { interval.contains($0.time) && $0.near >= 0.025 && $0.far >= 0.04 }) >= 5,
              let outward = detail.first(where: {
                  $0.from == flight.from && abs($0.start - t) <= 0.18 &&
                      min($0.end, flight.end) - max($0.start, t) >= 0.10
              }),
              let reply = detail.first(where: {
                  $0.from != flight.from && (0.32...1.45).contains($0.start - t) &&
                      $0.start >= outward.end - 0.05 && $0.end - $0.start >= 0.13 &&
                      abs($0.start - candidate.contact.time) <= 0.75
              }) else { return nil }
        let matchingReturn = candidate.returns.contains {
            abs($0.start - reply.start) < 0.32 && min($0.end, reply.end) - max($0.start, reply.start) > 0.035
        }
        // If only the second pass sees the return, require an independent
        // visual service cue and receiver stroke, not just adjacent sounds.
        guard matchingReturn || (candidate.returns.isEmpty &&
            events.contains { $0.kind == .toss && $0.side == flight.from && (0.08...0.9).contains(t - $0.time) } &&
            events.contains { $0.kind == .strike && $0.side == reply.from && abs($0.time - reply.start) <= 0.5 })
        else { return nil }
        let last = detail.filter { $0.start >= reply.start && $0.end <= t + 2.1 }.map(\.end).max() ?? reply.end
        let point = min(candidate.range.end - 0.18, last + 0.43)
        guard point >= reply.end, point >= candidate.contact.time else { return nil }
        let reason = "主桌出球经两次采样核实，接球一侧有触球线索，随后球路折返，双方都有动作。"
        let decision = RallyDecision(time: t, title: "原画补回 · 短回合往返", detail: reason,
                                     sources: [candidate.lead.id, candidate.contact.id])
        let range = AnalysisRange(start: candidate.range.start, end: min(candidate.range.end, point + 0.35))
        let review = RallyExplanation(existence: decision.title, start: "从出球前的准备开始",
            end: "保留回击后的收拍动作", outcome: "待判分", transitions: [reason], first: t, last: point,
            requiresReview: false, decisions: [decision], qualification: decision, proposedRange: range, hasExchange: true,
            recoveredReturn: true)
        return Rally(start: range.start, end: range.end, score: 0, impulseCount: 0, isHighlightCandidate: false,
                     motionEnd: point, reconstruction: review)
    }

    static func isSupersededServiceClip(_ clip: Rally, starts: [TimelineEvent.Key: Double], scope: AnalysisRange) -> Bool {
        guard let proof = clip.reconstruction, proof.requiresReview == true, proof.hasExchange == false,
              let cue = proof.qualification?.sources.first,
              [.toss, .serve].contains(cue.kind), cue.time == proof.first,
              let start = starts[cue], start < scope.end, clip.endWithoutReaction <= start else { return false }
        return true
    }

    static func deliveryCue(in clip: Rally, passes: [TimelineEvent], flights: [EndingFlight],
                            impacts: [TimelineEvent]) -> TimelineEvent? {
        guard let service = clip.reconstruction?.qualification?.sources.first,
              [.toss, .serve].contains(service.kind), let side = service.side,
              let pass = passes.first(where: { $0.side == side && (0.22...0.85).contains($0.time - service.time) }),
              flights.contains(where: { $0.from == side && (0.13...0.26).contains($0.end - $0.start) &&
                  $0.start <= pass.time && pass.time <= $0.end }),
              !flights.contains(where: { $0.from != side && (-0.15...0.92).contains($0.start - pass.time) }),
              !impacts.contains(where: { $0.kind == .impact && (-0.53...0.27).contains($0.time - pass.time) }) else { return nil }
        return pass
    }

    private static func uncoveredRanges(in scopes: [AnalysisRange], subtracting occupied: [AnalysisRange]) -> [AnalysisRange] {
        let occupied = occupied.sorted { $0.start < $1.start }
        return scopes.flatMap { scope -> [AnalysisRange] in
            var gaps: [AnalysisRange] = []
            var cursor = scope.start
            for range in occupied where range.start < scope.end && range.end > scope.start {
                if range.start - cursor >= 3.4 { gaps.append(.init(start: cursor, end: range.start)) }
                cursor = max(cursor, range.end)
            }
            if scope.end - cursor >= 3.4 { gaps.append(.init(start: cursor, end: scope.end)) }
            return gaps
        }
    }

    // A diagonal camera often loses the white ball against a player's shirt.
    // Look only inside uncovered activity bouts. A second, higher-resolution
    // decode must reproduce the flight and provide independent contact evidence.
    struct ActivityProbe {
        let activity: TimelineEvent
        let window: AnalysisRange
        let anchor: EndingFlight
        let cues: [TimelineEvent]
    }

    static func activityProbes(gaps: [AnalysisRange], events: [TimelineEvent], flights: [EndingFlight]) -> [ActivityProbe] {
        let ordered = events.filter { $0.status == .observed }.sorted { $0.time < $1.time }
        let paths = flights.sorted { $0.start < $1.start }
        var probes: [ActivityProbe] = []
        var seen = Set<Double>()
        for event in ordered where event.kind == .activity {
            guard let bout = event.continuity, (2.4...8).contains(bout.upperBound - bout.lowerBound),
                  let gap = gaps.first(where: { $0.start <= bout.lowerBound && bout.upperBound <= $0.end }),
                  seen.insert(bout.lowerBound).inserted else { continue }
            let first = paths.firstIndex(atOrAfter: bout.lowerBound - 0.1, by: \.start)
            guard first < paths.count else { continue }
            let path = paths[first]
            guard path.start <= bout.lowerBound + 3, path.end < bout.upperBound,
                  path.end - path.start >= 0.14 else { continue }
            let window = AnalysisRange(start: max(gap.start, bout.lowerBound - 1.5),
                                       end: min(gap.end, bout.upperBound + 0.5))
            let index = ordered.firstIndex(atOrAfter: window.start, by: \.time)
            let cues = ordered[index...].prefix { $0.time < window.end }
            guard cues.contains(where: { [.serve, .toss, .strike, .bounce].contains($0.kind) &&
                abs($0.time - path.start) < 2.5 }) else { continue }
            probes.append(ActivityProbe(activity: event, window: window, anchor: path, cues: Array(cues)))
        }
        return probes
    }

    static func verifyActivity(_ probe: ActivityProbe, flights: [EndingFlight], details: [TimelineEvent],
                               obstructions: [Double]) -> Rally? {
        let path = probe.anchor, time = path.start
        guard let bout = probe.activity.continuity,
              let match = flights.first(where: { $0.from == path.from && abs($0.start - time) <= 0.18 &&
                  min($0.end, path.end) - max($0.start, time) >= 0.07 }),
              obstructions.count(where: { abs($0 - time) <= 0.45 }) < 2 else { return nil }
        let cues = probe.cues
        let response = flights.first { $0.from != path.from && (-0.05...1.05).contains($0.start - match.end) }
        let toss = cues.last { [.toss, .serve].contains($0.kind) && $0.side == path.from &&
            (0.12...2.45).contains(time - $0.time) }
        let contact = cues.first { [.strike, .bounce].contains($0.kind) && $0.side == path.from.opposite &&
            (0.05...1.3).contains($0.time - time) }
        let crossing = cues.first { $0.kind == .crossing && $0.side == path.from &&
            (-0.15...0.65).contains($0.time - time) }
        let detailed = details.filter { $0.status == .observed }
        let receivingEnd = detailed.contains { $0.side == path.from.opposite && [.strike, .bounce].contains($0.kind)
            && (0.18...1.4).contains($0.time - time) }
        let repeatToss = toss.map { cue in detailed.contains { $0.kind == .toss && $0.side == cue.side &&
            abs($0.time - cue.time) <= 0.18 } } ?? false
        let heldFlight = flights.contains { $0.from == path.from && (0.22...0.5).contains($0.start - time)
            && $0.start > match.end && $0.end - $0.start >= 0.14 }
        let impact = cues.first { [.softImpact, .impact].contains($0.kind) &&
            (0.15...1.35).contains($0.time - time) }
        let detail: String
        if response != nil, toss != nil, (toss?.time ?? time) >= bout.lowerBound - 0.8 {
            detail = "抛球后，原画复查找到反向回球。"
        } else if crossing != nil, contact != nil, receivingEnd,
                  cues.contains(where: { $0.kind == .strike && $0.side == path.from && abs($0.time - time) < 0.4 }) {
            detail = "两次采样都找到了过网附近的球路和接球端动作。"
        } else if heldFlight, receivingEnd, impact != nil, contact?.kind == .bounce {
            detail = "原画复查补齐同向球路，接球端有落台和声响。"
        } else if repeatToss, let toss, (1.55...2.45).contains(time - toss.time),
                  bout.upperBound - match.end < 0.9,
                  cues.contains(where: { [.softImpact, .impact].contains($0.kind) &&
                      (0...0.65).contains($0.time - toss.time) }) {
            detail = "两次采样均看到了抛球与同侧后续球路，中间轨迹中断，需核对。"
        } else { return nil }
        let endOfPlay = min(bout.upperBound, max(match.end + 1.1, (response?.end ?? match.end) + 1.65))
        let range = AnalysisRange(start: probe.window.start, end: min(probe.window.end, endOfPlay + 0.85))
        let sources = [probe.activity, toss, contact, crossing, impact].compactMap { $0?.id }
        let decision = RallyDecision(time: time, title: "空档复查 · 局部球路", detail: detail, sources: sources)
        let explanation = RallyExplanation(existence: decision.title, start: "双方活动前的准备",
            end: "末段球路附近，待核对", outcome: "待判分", transitions: [detail], first: toss?.time ?? time,
            last: endOfPlay, requiresReview: true, decisions: [decision], qualification: decision,
            proposedRange: range, hasExchange: response != nil)
        return Rally(start: range.start, end: range.end, score: 0, impulseCount: 0, isHighlightCandidate: false,
                     included: false, motionEnd: endOfPlay, reconstruction: explanation)
    }

    // The player handing the ball over can look like a one-shot serve.
    // Only displace a bare toss/crossing when the receiver subsequently
    // serves in a separate verified bout. Never infer deletion from silence.
    static func isSetupPass(_ clip: Rally, before probe: ActivityProbe, events: [TimelineEvent],
                            flights: [EndingFlight], retained: Set<TimelineEvent.Key>) -> Bool {
        guard !clip.keepsTimingOnAnalysis, !clip.visualVerified, clip.impulseCount == 0,
              clip.duration < 3, clip.reconstruction?.hasExchange == false,
              let keys = clip.reconstruction?.qualification?.sources, keys.count == 2,
              keys[0].kind == .toss, keys[1].kind == .crossing,
              let side = keys[0].side, keys[1].side == side,
              (0.15...0.55).contains(keys[1].time - keys[0].time),
              !retained.contains(where: { clip.start <= $0.time && $0.time <= clip.end }),
              !flights.contains(where: { $0.start < clip.end && $0.end > clip.start }),
              probe.anchor.from == side.opposite, probe.window.start >= clip.end,
              let serve = probe.cues.first(where: { [.toss, .serve].contains($0.kind) &&
                  $0.side == side.opposite && $0.time < probe.anchor.start }),
              (1...6).contains(serve.time - clip.end) else { return false }
        return !events.contains {
            clip.start <= $0.time && $0.time <= clip.end && $0.status == .observed &&
                ([.strike, .bounce, .serve, .net, .tableExit].contains($0.kind) ||
                 ($0.kind == .crossing && $0.side == side.opposite) ||
                 ($0.kind == .impact && abs($0.time - keys[1].time) < 0.50))
        }
    }

    struct QuietServeCandidate {
        let gap: AnalysisRange
        let activity: TimelineEvent
        let contact: TimelineEvent
        let response: TimelineEvent
    }

    struct AlternatingFlightCandidate {
        let window: AnalysisRange
        let toss: TimelineEvent
        let activity: TimelineEvent
        let flights: [EndingFlight]
    }

    static func alternatingFlightCandidates(in gaps: [AnalysisRange], events: [TimelineEvent],
                                            flights: [EndingFlight]) -> [AlternatingFlightCandidate] {
        let ordered = flights.sorted { $0.start < $1.start }
        func switches(_ a: EndingFlight, _ b: EndingFlight) -> Bool {
            a.from != b.from && (0.045...0.75).contains(b.start - a.end)
        }
        return gaps.flatMap { gap -> [AlternatingFlightCandidate] in
            let local = ordered.filter { gap.start <= $0.start && $0.end <= gap.end }
            let observations = events.filter { gap.start <= $0.time && $0.time < gap.end }
            return zip(zip(local, local.dropFirst()), local.dropFirst(2)).compactMap { pair, third in
                let (first, second) = pair
                let sequence = [first, second, third]
                guard switches(first, second), switches(second, third),
                      (0.8...2.3).contains(third.end - first.start),
                      sequence.allSatisfy({ (0.14...0.55).contains($0.end - $0.start) }),
                      observations.contains(where: { $0.kind == .crossing && $0.status == .excluded &&
                          $0.side == first.from && (-0.35...0.25).contains($0.time - first.start) }),
                      let toss = observations.last(where: {
                          [.serve, .toss].contains($0.kind) && $0.status == .observed &&
                              $0.side == first.from && (0.38...1.65).contains(first.start - $0.time)
                      }),
                      let activity = observations.first(where: { event in
                          guard event.kind == .activity, event.status == .observed, let bout = event.continuity else { return false }
                          return bout.lowerBound <= first.start && third.end <= bout.upperBound + 0.12
                      }) else { return nil }
                return AlternatingFlightCandidate(
                    window: AnalysisRange(start: max(gap.start, toss.time - 0.70), end: min(gap.end, third.end + 0.85)),
                    toss: toss, activity: activity, flights: sequence)
            }
        }
    }

    static func confirmsAlternatingFlights(_ expected: [EndingFlight], with detailed: [EndingFlight],
                                          movement: [PlayerMotion], obstructions: [Double]) -> Bool {
        guard expected.count == 3, let first = expected.first, let last = expected.last else { return false }
        let interval = (first.start - 0.18)...(last.end + 0.17)
        guard obstructions.count(where: interval.contains) < 2,
              movement.count(where: { interval.contains($0.time) && $0.near >= 0.060 && $0.far >= 0.042 }) >= 5
        else { return false }
        return expected.allSatisfy { prior in
            detailed.contains { new in
                new.from == prior.from && new.end - new.start >= 0.14 &&
                    min(new.end, prior.end) - max(new.start, prior.start) >= 0.04 &&
                    abs((new.start + new.end - prior.start - prior.end) / 2) <= 0.16
            }
        }
    }

    static func quietServeCandidates(in gaps: [AnalysisRange], events: [TimelineEvent]) -> [QuietServeCandidate] {
        gaps.flatMap { gap in
            let nearby = events.filter { $0.status == .observed && gap.start <= $0.time && $0.time < gap.end }
            let sounds = nearby.filter { [.impact, .softImpact].contains($0.kind) }
            return nearby.compactMap { onset -> QuietServeCandidate? in
                guard onset.kind == .activity, let continuity = onset.continuity,
                      gap.start + 0.3 <= onset.time, onset.time <= gap.end - 1.6,
                      !nearby.contains(where: { $0.kind == .crossing && onset.time - 0.2 <= $0.time &&
                          $0.time <= min(continuity.upperBound, onset.time + 2.45) }) else { return nil }
                for contact in sounds where (0.52...1.40).contains(contact.time - onset.time) {
                    if let response = sounds.first(where: { (0.48...1.15).contains($0.time - contact.time) &&
                        $0.time <= min(gap.end - 0.2, continuity.upperBound + 0.1) }) {
                        return QuietServeCandidate(gap: gap, activity: onset, contact: contact, response: response)
                    }
                }
                return nil
            }
        }
    }

    private static func recheckPoses(_ asset: AVURLAsset, track: AVAssetTrack, window: AnalysisRange,
                                     bounds: ServePoseBounds, display: CGAffineTransform) async throws -> [ServeActivityDetector.Frame] {
        do {
            return try await ServeActivityDetector.readPoses(asset, track: track, scope: window, bounds: bounds, display: display) { _ in }
        } catch {
            try Task.checkCancellation()
            return []
        }
    }

    // An early toss and a short track can come from returning the ball. Recheck
    // only weak service proposals that end well before a separate run of contacts.
    private static func replacementServeCue(_ clip: Rally, tosses: [TimelineEvent], retained: [Double])
        -> (earlier: TimelineEvent, toss: TimelineEvent, impact: Double)? {
        guard let proof = clip.reconstruction, proof.requiresReview == true, proof.hasExchange != true,
              clip.end - proof.last >= 3, clip.detectedImpacts.count >= 4,
              !retained.contains(where: { clip.start <= $0 && $0 <= clip.end }),
              let first = proof.qualification?.sources.first,
              [.toss, .serve].contains(first.kind), let side = first.side,
              let earlier = tosses.first(where: { $0.id == first }) else { return nil }
        let hits = clip.detectedImpacts.sorted()
        for i in hits.indices.dropLast(2) {
            let hit = hits[i]
            guard hit - proof.last >= 1.35, hits[i + 2] < clip.end,
                  i == 0 || hit - hits[i - 1] >= 1.08,
                  (0.19...1.06).contains(hits[i + 1] - hit),
                  (0.19...1.06).contains(hits[i + 2] - hits[i + 1]),
                  let cue = tosses.last(where: {
                      $0.side == side.opposite && $0.time >= proof.last + 0.95 && (0.18...0.72).contains(hit - $0.time)
                  }) else { continue }
            return (earlier, cue, hit)
        }
        return nil
    }

    static func recoverRealServe(_ clip: Rally, earlier: TimelineEvent, toss: TimelineEvent,
        impact: Double, flights: [EndingFlight], audio: [TimelineEvent], lower: Double) -> Rally? {
        guard let first = flights.first(where: {
            $0.from == toss.side && (0.035...0.42).contains($0.start - impact) && $0.end - $0.start >= 0.11
        }), let reply = flights.last(where: { flight in
            flight.from == toss.side?.opposite && (0.18...3.15).contains(flight.start - first.end) &&
                clip.detectedImpacts.contains { (-0.21...0.15).contains($0 - flight.start) }
        }) else { return nil }
        let start = max(lower, toss.time - 0.72)
        let end = min(clip.end - 0.15, reply.end + 0.22)
        guard start > clip.start + 0.65, end > toss.time else { return nil }
        let impactKey = audio.first { abs($0.time - impact) <= 0.08 }?.id
        let repair = ServiceStartRepair(earlier: earlier.id, toss: toss.id, impact: impactKey)
        let note = "前段只有较早的抛球候选。原画复查在 " + sequenceTime(toss.time) +
            " 找到另一侧抛球，随后有击球声和主桌附近的往返轨迹，起点改到本球发球准备。"
        let decision = RallyDecision(time: toss.time, title: "原画复查 · 发球准备", detail: note,
                                     sources: [toss.id] + [impactKey].compactMap { $0 })
        var revised = clip
        revised.start = start
        revised.motionEnd = end
        revised.reactionStart = end
        revised.observedServeSide = toss.side
        revised.detectedImpacts = clip.detectedImpacts.filter { impact <= $0 && $0 <= end }
        revised.impulseCount = revised.detectedImpacts.count
        revised.lastImpact = revised.detectedImpacts.last
        revised.reconstruction = RallyExplanation(existence: ServiceStartRepair.exchangeSummary, start: "从发球准备开始",
            end: "按末段球路估计，待核对", outcome: "待判分", transitions: [note], first: toss.time, last: end,
            requiresReview: false, decisions: [decision], qualification: decision,
            proposedRange: .init(start: start, end: clip.end), cutNotes: (clip.reconstruction?.cutNotes ?? []) + [note],
            hasExchange: true, serviceStartRepair: repair)
        return revised
    }

    private static func detailedCrossings(flights: [[BallSample]], transients: [[BallSample]], table: TableLayout) -> [TimelineEvent] {
        var stable = transientCrossings(transients, table: table, existing: [])
        _ = additionalCrossings(in: flights, table: table, existing: []) { signal, samples in
            let crossing = TimelineEvent.flight(signal, samples: samples, table: table)
            if crossing.status == .observed { stable.append(crossing) }
        }
        return stable
    }

    private static func agrees(_ flight: EndingFlight, with crossing: TimelineEvent) -> Bool {
        flight.from == crossing.side && flight.end - flight.start >= 0.24 &&
            flight.start + 0.035 <= crossing.time && crossing.time <= flight.end - 0.035
    }

    private static func bothPlayersActive(_ motion: PlayerMotion) -> Bool {
        motion.near >= 0.035 && motion.far >= 0.065
    }

    static func obstructedVisualFallback(_ clip: Rally, evidence: [TimelineEvent], stable: [TimelineEvent],
                                         flights: [EndingFlight], obstructions: [Double]) -> Bool {
        guard clip.visualVerified, let proof = clip.reconstruction, proof.qualification == nil,
              proof.first <= clip.pointTime else { return false }
        let interval = proof.first...clip.pointTime
        let passes = evidence.filter { $0.kind == .crossing && interval.contains($0.time) }
        func blocked(_ time: Double) -> Bool {
            obstructions.count { abs($0 - time) <= 0.75 } >= 2
        }
        // The initial tracker can pair movement at the end of one point with
        // foreground tracks while the players walk away from the table.
        guard passes.count >= 4, passes.allSatisfy({ $0.status == .excluded && blocked($0.time) }),
              evidence.contains(where: { $0.kind == .serve && $0.status == .excluded &&
                  (0...1.1).contains($0.time - proof.first) && blocked($0.time) }) else { return false }
        let clear = stable.filter { interval.contains($0.time) && !blocked($0.time) }
        // A single track from the finer scan can still come from a moving
        // player. Look for a return, a matching flight in the first scan or a contact.
        return !clear.contains { pass in
            flights.contains { agrees($0, with: pass) } ||
                clear.contains { $0.side == pass.side?.opposite && (0.16...1.7).contains($0.time - pass.time) } ||
                evidence.contains { $0.kind == .impact && $0.status == .observed &&
                    (-0.53...0.10).contains($0.time - pass.time) && !blocked($0.time) }
        }
    }

    static func obstructedAudioFallback(_ clip: Rally, crossings: [TimelineEvent], stable: [TimelineEvent],
                                        flights: [EndingFlight], motion: [PlayerMotion], obstructions: [Double]) -> Bool {
        guard !clip.visualVerified, let proof = clip.reconstruction, proof.qualification == nil else { return false }
        let interval = clip.start...clip.endWithoutReaction
        let passes = crossings.filter { interval.contains($0.time) }
        func blocked(_ time: Double) -> Bool {
            obstructions.count { abs($0 - time) <= 0.32 } >= 2
        }
        guard let first = passes.first, passes.count >= 4,
              passes.allSatisfy({ $0.status == .excluded && blocked($0.time) }),
              !stable.contains(where: { interval.contains($0.time) && !blocked($0.time) }),
              !flights.contains(where: { interval.contains($0.start) && interval.contains($0.end) && !blocked($0.end) }) else { return false }
        // A player returning across the camera can create several contradictory
        // passes. Require one-sided approach motion before suppressing the audio fallback.
        let approach = motion.filter { interval.contains($0.time) && (0.05...0.60).contains(first.time - $0.time) }
        let nearOnly = approach.count { $0.near >= 0.18 && $0.far < 0.04 }
        let farOnly = approach.count { $0.far >= 0.18 && $0.near < 0.04 }
        return max(nearOnly, farOnly) >= 4
    }

    private static func foregroundOnly(_ clip: Rally, events: [TimelineEvent], stable: [TimelineEvent],
                                       movement: [PlayerMotion], obstructions: [Double], audio: [Double]) -> Bool {
        let interval = clip.start...clip.endWithoutReaction
        let crossings = events.filter { $0.kind == .crossing && $0.status == .observed && interval.contains($0.time) }
        guard !crossings.isEmpty, Set(crossings.compactMap(\.side)).count == 1,
              !stable.contains(where: { interval.contains($0.time) }),
              !crossings.contains(where: { pass in audio.contains { (-0.34...0.14).contains($0 - pass.time) } }),
              crossings.contains(where: { pass in obstructions.count(where: { abs($0 - pass.time) <= 0.6 }) >= 2 }) else { return false }
        let motion = localMovement(movement, from: clip.start, to: clip.endWithoutReaction)
        let nearOnly = motion.count { $0.near >= 0.18 && $0.far < 0.04 }
        let farOnly = motion.count { $0.far >= 0.18 && $0.near < 0.04 }
        return motion.count >= 18 && max(nearOnly, farOnly) * 4 >= motion.count
    }

    private static func recheckedServeLead(_ clip: Rally, limit: Double, tosses: [TimelineEvent], detailed: [TimelineEvent],
                                           passes: [TimelineEvent], flights: [EndingFlight], movement: [PlayerMotion],
                                           audio: [Double]) -> Double? {
        for pass in passes.sorted(by: { $0.time < $1.time }) where pass.time <= clip.start + 1.05 {
            guard let toss = tosses.filter({ cue in
                cue.side == pass.side && (0.16...0.85).contains(pass.time - cue.time) &&
                    limit <= cue.time && cue.time <= clip.start + 0.15 && detailed.contains { high in
                        high.status == .observed && high.side == cue.side && [.serve, .toss].contains(high.kind) &&
                            abs(high.time - cue.time) <= 0.19
                    }
            }).min(by: { $0.time < $1.time }),
                  flights.contains(where: { flight in
                      flight.from == pass.side && toss.time - 0.05 <= flight.start &&
                          (-0.12...0.37).contains(pass.time - flight.end)
                  }) || audio.contains(where: { max(toss.time, pass.time - 0.32) <= $0 && $0 <= pass.time + 0.10 }),
                  localMovement(movement, from: toss.time, to: pass.time + 0.48)
                    .count(where: bothPlayersActive) >= 3 else { continue }
            let start = max(limit, toss.time - 0.72)
            if start <= clip.start - 0.36 { return start }
        }
        return nil
    }

    static func scanTimelineEvents(
        _ url: URL, duration: Double, ranges: [AnalysisRange], gameStarts: [Double],
        table: TableLayout, turns: Int, progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> (events: [TimelineEvent], flights: [EndingFlight], coordinated: [AnalysisRange], reaches: [AnalysisRange], individual: [AnalysisRange]) {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await video.load(.naturalSize, .preferredTransform)
        guard size.width > 0, size.height > 0 else { throw MediaError.cannotTrackVideo }
        let display = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: 0).rotated(turns).orientation
        let transform = DisplayTransform(source: size, rotation: display)
        let scopes = analysisScopes(duration: duration, ranges: ranges, gameStarts: gameStarts)
        let total = scopes.reduce(0) { $0 + $1.duration }
        var completed = 0.0
        var events: [TimelineEvent] = []
        var flights: [EndingFlight] = []
        var coordinated: [AnalysisRange] = []
        var reaches: [AnalysisRange] = []
        var individual: [AnalysisRange] = []
        for scope in scopes {
            var start = scope.start
            var candidates: [TimelineEvent] = []
            var movement: [PlayerMotion] = []
            var checks: [PlayerMotion] = []
            var inside: [PlayerMotion] = []
            var wideMovement: [PlayerMotion] = []
            while start < scope.end {
                try Task.checkCancellation()
                let end = min(scope.end, start + 16)
                let batch = try readVideo(asset, track: video, start: max(scope.start, start - 1.6),
                                          end: min(scope.end, end + 1.6), search: table.searchBounds,
                                          transform: transform, players: table.exchangeBounds.map {
                                              $0.insetBy(dx: -table.length * 0.26, dy: 0)
                                          }, exchangePlayers: table.exchangeBounds,
                                          fartherExchangePlayers: table.verificationBounds, receiverReach: table.receiverReach,
                                          recoveryTable: table)
                inside += batch.reachMotion.filter { start <= $0.time && $0.time < end }
                checks += batch.fartherExchangeMotion.filter { start <= $0.time && $0.time < end }
                wideMovement += batch.movement.filter { start <= $0.time && $0.time < end }
                movement += batch.exchangeMotion.filter { start <= $0.time && $0.time < end }
                let ordinary = batch.traces.flatMap { timelineEvents(in: $0, table: table) }
                let crossings = ordinary.filter { $0.kind == .crossing }.map {
                    RallySignal(time: $0.time, kind: .crossing, fromSide: $0.side)
                }
                var extra: [TimelineEvent] = []
                _ = additionalCrossings(in: batch.flights, table: table, existing: crossings) { signal, window in
                    extra.append(TimelineEvent.flight(signal, samples: window, table: table))
                }
                flights += endingFlights(batch.transients, table: table, obstructions: batch.obstructions)
                    .filter { start <= $0.end && $0.end < end }
                let recovered = transientCrossings(batch.transients, table: table, existing: ordinary + extra)
                for var event in ordinary + extra + recovered where start <= event.time && event.time < end {
                    if batch.obstructions.filter({ abs($0 - event.time) <= 0.75 }).count >= 2 {
                        event.status = .excluded
                        event.reason = "网下前景连续大面积移动，主桌可能被遮挡，暂不采用这条轨迹。可逐帧核对后人工保留。" + event.reason
                    }
                    candidates.append(event)
                }
                completed += end - start
                await progress(min(1, completed / total))
                start = end
            }
            coordinated += PlayerMotion.coordinated(checks)
            individual += PlayerMotion.individualMotion(checks)
            reaches += PlayerMotion.coordinated(inside, minimum: 0.045)
            // Players can retreat outside the close zones during a long exchange.
            // Wider motion can corroborate continuity, but never starts a point alone.
            let wide = PlayerActivity.wideActivity(wideMovement)
            for bout in PlayerActivity(movement, nearFloor: 0.045, farFloor: 0.04).bouts {
                let span = wide.filter { $0.start <= bout.end && $0.end >= bout.start }.max { a, b in
                    min(a.end, bout.end) - max(a.start, bout.start) < min(b.end, bout.end) - max(b.start, bout.start)
                }
                candidates.append(TimelineEvent(time: bout.start, kind: .activity,
                    reason: "主桌两端的画面变化持续增强，可能进入准备或交手。",
                    continuity: span.map { $0.start...$0.end }))
                candidates.append(TimelineEvent(time: bout.end, kind: .pause, reason: "两端持续活动到这里减弱，结合后续球路判断是否停拍。"))
            }
            let grouped = Dictionary(grouping: candidates) { TimelineEvent.Key(time: 0, kind: $0.kind, side: $0.side) }
            for group in grouped.values {
                var last = -Double.infinity
                for event in group.sorted(by: { $0.time < $1.time }) where event.time - last >= 0.12 {
                    events.append(event)
                    last = event.time
                }
            }
        }
        return (events.sorted { $0.time < $1.time }, EndingFlight.coalesced(flights), coordinated, reaches, individual)
    }

    // A separate track uses highlights visible in the middle of three frames only.
    // It cannot generate tosses, landings or endings. Require a smooth, directed
    // flight spanning the main net, with support close to the calibrated tabletop.
    static func transientCrossings(_ tracks: [[BallSample]], table: TableLayout,
                                   existing: [TimelineEvent]) -> [TimelineEvent] {
        guard let centre = table.sideViewNetCentre else { return [] }
        var result: [TimelineEvent] = []
        let known = existing.filter { $0.kind == .crossing }
        for samples in tracks where samples.count >= 5 {
            for i in 2..<(samples.count - 1) {
                let a = samples[i - 1], b = samples[i]
                guard (a.point.x < centre.x) != (b.point.x < centre.x) else { continue }
                let t = (centre.x - a.point.x) / (b.point.x - a.point.x)
                let time = a.time + t * (b.time - a.time)
                let height = (centre.y - a.point.y - t * (b.point.y - a.point.y)) / table.frameAspect
                guard (-0.05...0.43).contains(height / table.length) else { continue }
                let lo = samples.firstIndex(atOrAfter: time - 0.16, by: \.time)
                let hi = samples.firstIndex(atOrAfter: time + 0.16, by: \.time)
                let window = samples[lo..<hi]
                guard window.count >= 5, i - lo >= 2, hi - i >= 2,
                      let first = window.first, let last = window.last else { continue }
                let travel = table.travel(from: first.point, to: last.point)
                let sign: CGFloat = travel > 0 ? 1 : -1
                let side: MatchSide = travel > 0 ? .left : .right
                guard abs(travel) >= table.length * 0.32,
                      sign * (centre.x - first.point.x) > table.length * 0.10,
                      sign * (last.point.x - centre.x) > table.length * 0.10,
                      zip(window, window.dropFirst()).allSatisfy({ u, v in
                          v.time - u.time <= 0.105 && sign * table.travel(from: u.point, to: v.point) > 0
                      }),
                      samples.contains(where: { abs($0.time - time) < 0.32 && table.contains($0.point, margin: table.length * 0.09) }),
                      !(known + result).contains(where: { abs($0.time - time) < ($0.side == side ? 0.35 : 0.14) }) else { continue }
                let signal = RallySignal(time: time, kind: .crossing, fromSide: side)
                var event = TimelineEvent.flight(signal, samples: window, table: table)
                guard event.status == .observed else { continue }
                event.transientFlight = true
                event.reason = "前后帧对照补检。网区有 \(window.count) 个短暂亮点沿球台长轴连续移动，轨迹靠近主桌。过网时刻按网区中心估计。"
                result.append(event)
            }
        }
        return result
    }

    static func timelineEvents(in samples: [BallSample], table: TableLayout) -> [TimelineEvent] {
        guard samples.count >= 11, let first = samples.first, let last = samples.last else { return [] }
        let centre = CGPoint(x: (table.net.0.x + table.net.1.x) / 2, y: (table.net.0.y + table.net.1.y) / 2)
        var events = rallySignals(in: samples, table: table).map { signal in
            let kind: TimelineEvent.Kind = switch signal.kind {
            case .serve: .serve
            case .crossing: .crossing
            case .finish: .tableExit
            }
            var event = TimelineEvent(time: signal.time, kind: kind, side: signal.fromSide)
            if kind == .serve, let launch = samples.first(where: { $0.time == signal.time }) {
                let sign: CGFloat = signal.fromSide == .right ? 1 : -1
                if sign * table.travel(from: centre, to: launch.point) < table.length * 0.28 {
                    event.status = .uncertain
                    event.reason = "抛球位置与发球端不吻合，可能来自邻桌。"
                }
            }
            return event
        }
        // A toss can end in a failed serve before any crossing is visible.
        for i in 3..<(samples.count - 3) {
            let top = samples[i], before = samples[i - 3], after = samples[i + 3]
            let distance = table.travel(from: centre, to: top.point)
            let rising = samples[(i - 3)...i]
            let falling = samples[i...(i + 3)]
            guard abs(distance) >= table.length * 0.38, abs(distance) <= table.length,
                  top.point.y < centre.y, before.point.y - top.point.y >= table.length * table.frameAspect * 0.045,
                  after.point.y - top.point.y >= table.length * table.frameAspect * 0.03,
                  zip(rising, rising.dropFirst()).allSatisfy({ $0.point.y >= $1.point.y - 0.004 }),
                  zip(falling, falling.dropFirst()).allSatisfy({ $0.point.y <= $1.point.y + 0.004 }),
                  samples[(i - 3)...(i + 3)].allSatisfy({ abs(table.travel(from: top.point, to: $0.point)) < table.length * 0.08 }),
                  continuousTrack(samples[(i - 3)...(i + 3)], gap: 0.075) else { continue }
            events.append(TimelineEvent(time: before.time, kind: .toss, side: distance > 0 ? .right : .left))
            break
        }
        var previousLanding: Int?
        for index in 2..<(samples.count - 2) {
            guard let side = bounceSide(in: samples, at: index, table: table),
                  samples[index + 2].time - samples[index - 2].time <= 0.20 else { continue }
            var landing = TimelineEvent(time: samples[index].time, kind: .bounce, side: side)
            if let prior = previousLanding {
                let path = samples[prior...index]
                let sign: CGFloat = side == .right ? 1 : -1
                if continuousTrack(path, gap: 0.08), zip(path, path.dropFirst()).allSatisfy({ a, b in
                    sign * table.travel(from: a.point, to: b.point) >= -0.01 * table.length
                }) { landing.previousLanding = samples[prior].time }
            }
            previousLanding = index
            events.append(landing)
        }
        for i in 3..<(samples.count - 3) {
            let point = samples[i].point
            let distance = table.travel(from: centre, to: point)
            let sign: CGFloat = distance > 0 ? 1 : -1
            guard abs(distance) >= table.length * 0.32,
                  sign * table.travel(from: samples[i - 1].point, to: point) > 0,
                  sign * table.travel(from: point, to: samples[i + 1].point) <= 0,
                  sign * table.travel(from: samples[i - 3].point, to: point) >= table.length * 0.12,
                  sign * table.travel(from: point, to: samples[i + 3].point) <= -table.length * 0.12,
                  continuousTrack(samples[(i - 3)...(i + 3)], gap: 0.075) else { continue }
            events.append(TimelineEvent(time: samples[i].time, kind: .strike, side: sign > 0 ? .right : .left))
        }
        if let ending = terminalEvidence(in: samples, table: table, from: first.time, through: last.time) {
            switch ending.kind {
            case .net: events.append(TimelineEvent(time: ending.time, kind: .net, side: ending.hitter))
            case .long: events.append(TimelineEvent(time: ending.time, kind: .long, side: ending.hitter))
            case .unreturned: break
            }
        }
        return events
    }

    private static func combinedSignals(traces: [[BallSample]], flights: [[BallSample]], table: TableLayout) -> [RallySignal] {
        let signals = traces.flatMap { rallySignals(in: $0, table: table) }
        return signals + additionalCrossings(in: flights, table: table, existing: signals)
    }

    // In a side view an airborne ball can pass above the entire projected net.
    // Estimate the crossing time at the net centre, requiring sustained travel on both sides.
    static func additionalCrossings(in flights: [[BallSample]], table: TableLayout, existing: [RallySignal],
                                    inspect: ((RallySignal, ArraySlice<BallSample>) -> Void)? = nil) -> [RallySignal] {
        guard let centre = table.sideViewNetCentre else { return [] }
        var crossings = existing.filter { $0.kind == .crossing }
        let originalCount = crossings.count
        for samples in flights where samples.count >= 6 {
            for index in 2..<(samples.count - 1) {
                let a = samples[index - 1], b = samples[index]
                guard (a.point.x < centre.x) != (b.point.x < centre.x) else { continue }
                let fraction = (centre.x - a.point.x) / (b.point.x - a.point.x)
                let height = (centre.y - a.point.y - fraction * (b.point.y - a.point.y)) / table.frameAspect
                guard height >= table.length * 0.04, height <= table.length * 0.48 else { continue }
                let time = a.time + fraction * (b.time - a.time)
                let start = samples.firstIndex(atOrAfter: time - 0.14, by: \.time)
                let end = samples.firstIndex(atOrAfter: time + 0.14, by: \.time)
                let window = samples[start..<end]
                guard window.count >= 6, let first = window.first, let last = window.last else { continue }
                let travel = table.travel(from: first.point, to: last.point)
                let direction: CGFloat = travel > 0 ? 1 : -1
                // Require movement across the centre on both sides. Reject tracks that
                // switch from a mostly vertical background movement to a sideways one.
                guard abs(travel) >= table.length * 0.32,
                      direction * (centre.x - first.point.x) >= table.length * 0.12,
                      direction * (last.point.x - centre.x) >= table.length * 0.12,
                      zip(window, window.dropFirst()).allSatisfy({ previous, next in
                          let step = next.point - previous.point
                          return next.time - previous.time <= 0.08 &&
                          direction * step.x >= 0.6 * abs(step.y) / table.frameAspect &&
                          direction * table.travel(from: previous.point, to: next.point) > 0
                      }) else { continue }
                let side: MatchSide = travel > 0 ? .left : .right
                // Require the same track to approach the main table before or after the flight.
                guard samples.contains(where: {
                    abs($0.time - time) <= 0.35 && table.contains($0.point, margin: table.length * 0.13)
                }) else { continue }
                guard !crossings.contains(where: {
                    abs($0.time - time) < ($0.fromSide == side ? 0.35 : 0.12)
                }) else { continue }
                let signal = RallySignal(time: time, kind: .crossing, fromSide: side)
                crossings.append(signal)
                inspect?(signal, window)
            }
        }
        return Array(crossings.dropFirst(originalCount))
    }

    static func rallySignals(in samples: [BallSample], table: TableLayout) -> [RallySignal] {
        guard samples.count >= 11 else { return [] }
        var result: [RallySignal] = []
        var crossings: [Int] = []
        for index in 2..<(samples.count - 2) {
            let time = samples[index].time
            guard crossings.last.map({ time - samples[$0].time > 0.13 }) ?? true,
                  let from = crossingSide(in: samples, at: index, table: table) else { continue }
            crossings.append(index)
            result.append(RallySignal(time: time, kind: .crossing, fromSide: from))
        }
        let finish = visibleFinish(in: samples, table: table, near: nil)
        if let crossing = crossings.first, let serve = serveTime(in: samples, crossing: crossing, table: table) {
            let server = table.side(at: samples[crossing - 1].point)
            var signal = RallySignal(time: serve, kind: .serve, fromSide: server)
            if crossings.count == 1, let exit = finish,
               exit.winner == server, (0.10...0.85).contains(exit.time - samples[crossing].time),
               (2..<crossing).contains(where: { i in
                   let bounce = samples[i].point
                   return samples[i].time > serve && table.contains(bounce) && table.side(at: bounce) == server &&
                       table.drops(from: samples[i-2].point, to: bounce) && table.drops(from: samples[i+2].point, to: bounce)
               }) {
                let track = samples.filter { serve <= $0.time && $0.time <= exit.time }
                let direction: CGFloat = server == .left ? 1 : -1
                if zip(track, track.dropFirst()).allSatisfy({ a, b in
                    b.time - a.time <= 0.10 && direction * table.travel(from: a.point, to: b.point) >= -table.length * 0.025
                }) { signal.unreturnedServeEnd = exit.time }
            }
            result.append(signal)
        }
        if let finish {
            result.append(RallySignal(time: finish.time, kind: .finish))
        }
        return result
    }

    private static func crossingSide(in samples: [BallSample], at index: Int, table: TableLayout) -> MatchSide? {
        let before = samples[index - 1]
        let after = samples[index]
        guard after.time - before.time <= 0.12, table.side(at: before.point) != table.side(at: after.point) else { return nil }
        let travel = table.travel(from: samples[index - 2].point, to: samples[index + 2].point)
        let from: MatchSide = travel > 0 ? .left : .right
        guard abs(travel) >= table.length * 0.065,
              table.side(at: before.point) == from,
              travel * table.travel(from: before.point, to: after.point) > 0,
              table.crossesNearNet(from: before.point, to: after.point),
              samples[max(0, index - 5)...min(samples.count - 1, index + 6)].contains(where: { table.contains($0.point) })
        else { return nil }
        return from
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
        combineRallies(signals: signals, audio: audio, scope: scope, rallyGap: rallyGap,
                     activity: PlayerActivity([]), softImpacts: [])
    }

    private static func combineRallies(signals: [RallySignal], audio: [Rally], scope: AnalysisRange,
                                      rallyGap: Double, activity: PlayerActivity,
                                      softImpacts: ArraySlice<Double>) -> [Rally] {
        let ordered = signals.sorted { $0.time < $1.time }
        let serves = distinctTimes(ordered, kind: .serve, separation: 0.24)
        let crossings = distinctTimes(ordered, kind: .crossing, separation: 0.12)
        let finishes = distinctTimes(ordered, kind: .finish, separation: 0.16)
        let impacts = audio.flatMap(\.detectedImpacts)
        let ballActivity = (crossings + impacts).sorted()
        var verified: [Rally] = []
        for (index, serve) in serves.enumerated() {
            let nextServe = index + 1 < serves.count ? serves[index + 1] : scope.end
            guard let finish = finishes.first(where: { end in
                guard end >= serve + 0.30, end < nextServe,
                      !crossings.contains(where: { end + 0.06 < $0 && $0 < min(nextServe, end + 0.48) }) else { return false }
                let evidence = [serve] + ballActivity.filter { serve < $0 && $0 < end } + [end]
                return crossings.contains { serve < $0 && $0 < end } &&
                    zip(evidence, evidence.dropFirst()).allSatisfy { $1 - $0 <= 1.95 }
            }) else { continue }
            let previousEnd = verified.last?.end ?? scope.start
            let start = max(previousEnd, serve - 0.30)
            let end = min(nextServe, scope.end, finish + 0.40)
            let hitCount = impacts.filter { serve <= $0 && $0 <= finish }.count
            let span = finish - serve
            if hitCount == 0 {
                // Separate crossings in time so competing traces around the net
                // cannot masquerade as successive hits.
                var exchanges: [RallySignal] = []
                for crossing in ordered where crossing.kind == .crossing &&
                    serve < crossing.time && crossing.time < finish {
                    guard let side = crossing.fromSide else { continue }
                    if let previous = exchanges.last {
                        guard previous.fromSide != side, crossing.time - previous.time >= 0.20 else { continue }
                    }
                    exchanges.append(crossing)
                }
                let completeServe = ordered.contains {
                    $0.kind == .serve && $0.time == serve && $0.unreturnedServeEnd == finish
                }
                if !completeServe {
                    guard exchanges.count >= 3, let first = exchanges.first, let last = exchanges.last,
                          last.time - first.time >= 0.75 else { continue }
                }
            }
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
        var bridgedStarts: Set<Double> = []
        var shortenedBridges: Set<Double> = []
        for candidate in candidates {
            if let previous = rallies.last, !bridgedStarts.contains(previous.start),
               !previous.visualVerified, !candidate.visualVerified,
               min(previous.impulseCount, candidate.impulseCount) == 1,
               let lastHit = previous.lastImpact, let firstHit = candidate.detectedImpacts.first,
               firstHit - lastHit <= rallyGap + 0.50, firstHit > lastHit,
               !ordered.contains(where: { $0.kind != .crossing && lastHit < $0.time && $0.time <= firstHit }) {
                let gap = firstHit - lastHit
                let lateImpact = previous.impulseCount >= 2 && gap <= rallyGap + 0.45
                let earlyMotion = (activity.strength(at: lastHit) ?? 0) >= 1
                let lateMotion = (activity.strength(at: firstHit) ?? 0) >= 1
                let pairOfHits = candidate.detectedImpacts.dropFirst().first.map { $0 - firstHit <= 0.45 } ?? false
                let softBridge = softImpacts.contains { lastHit + 0.25 < $0 && $0 < firstHit - 0.25 }
                let matchedMotion = earlyMotion && (lateMotion || pairOfHits) &&
                    (candidate.impulseCount >= 2 || softBridge) && gap <= 2.2
                if lateImpact || matchedMotion {
                    rallies[rallies.count - 1] = Rally(start: previous.start, end: candidate.end,
                        score: previous.score + candidate.score, impulseCount: previous.impulseCount + candidate.impulseCount,
                        isHighlightCandidate: previous.isHighlightCandidate || candidate.isHighlightCandidate ||
                            firstHit - previous.start >= 1.2,
                        lastImpact: candidate.lastImpact, detectedImpacts: previous.detectedImpacts + candidate.detectedImpacts)
                    bridgedStarts.insert(previous.start)
                    if lateImpact { shortenedBridges.insert(previous.start) }
                    continue
                }
            }
            rallies.append(candidate)
        }
        guard activity.bouts.count >= 2 else { return rallies }
        return refineWithPlayerActivity(rallies, in: scope, activity: activity, softImpacts: softImpacts,
                                        signals: ordered, bridgedStarts: bridgedStarts, shortenedBridges: shortenedBridges)
    }

    private static func refineWithPlayerActivity(
        _ rallies: [Rally], in scope: AnalysisRange, activity: PlayerActivity, softImpacts: ArraySlice<Double>,
        signals: [RallySignal], bridgedStarts: Set<Double>, shortenedBridges: Set<Double>
    ) -> [Rally] {
        let soft = Array(softImpacts)
        func impacts(from start: Double, to end: Double) -> ArraySlice<Double> {
            soft[soft.firstIndex(atOrAfter: start, by: \.self)...].prefix { $0 <= end }
        }
        var refined: [Rally] = rallies.enumerated().compactMap { index, original -> Rally? in
            guard !original.visualVerified, !original.detectedImpacts.isEmpty else { return original }
            let hits = original.detectedImpacts
            let visualEvidence = signals.contains { original.start <= $0.time && $0.time < original.end }
            if !visualEvidence, hits.count <= 3,
               hits.allSatisfy({ impact in activity.strength(at: impact).map { $0 < 0.9 } ?? false }) {
                return nil
            }
            var best: AnalysisRange?
            var mostHits = 0
            for bout in activity.bouts where bout.start <= original.end && bout.end >= original.start {
                let count = hits.count { bout.start - 0.38 <= $0 && $0 <= bout.end + 0.38 }
                if count > mostHits || (count > 0 && count == mostHits && bout.duration > (best?.duration ?? 0)) {
                    best = bout
                    mostHits = count
                }
            }
            guard let best else { return original }
            let nearby = impacts(from: best.start - 0.45, to: best.end + 0.55)
            guard let first = hits.first, let last = hits.last else { return original }
            let lower = index > 0 ? (rallies[index - 1].end + original.start) / 2 : scope.start
            let upper = index + 1 < rallies.count ? (original.end + rallies[index + 1].start) / 2 : scope.end
            var updated = original
            if nearby.count >= 2, (0.25...1.55).contains(original.start - best.start),
               best.start <= first, first - best.start <= 2.75 {
                updated.start = min(original.start, max(lower, best.start - 0.62))
            }
            if !bridgedStarts.contains(original.start), hits.count > 1,
               original.end - best.end > 2, hits.count(where: { $0 > best.end + 0.8 }) == 1,
               nearby.count >= 2, let lastSoft = nearby.last {
                let suggestedEnd = max(best.end, lastSoft) + 0.55
                if !signals.contains(where: { suggestedEnd < $0.time && $0.time <= original.end }) {
                    updated.end = min(original.end, suggestedEnd)
                }
            }
            if let lastSoft = nearby.last, best.end + 0.55 > original.end,
               best.end - original.end < 1.3, lastSoft > original.end - 0.55 {
                updated.end = max(updated.end, min(upper, best.end + 0.65, lastSoft + 0.78))
            }
            if shortenedBridges.contains(original.start) {
                updated.end = min(updated.end, last + 0.55)
            }
            guard updated.end - updated.start >= Rally.minimumLength else { return original }
            let retainedHits = hits.filter { $0 <= updated.end }
            guard retainedHits.count < hits.count else { return updated }
            guard let lastRetained = retainedHits.last else { return original }
            return Rally(start: updated.start, end: updated.end,
                         score: min(original.score, updated.duration * 5 + Double(retainedHits.count) * 2.6),
                         impulseCount: retainedHits.count, isHighlightCandidate: original.isHighlightCandidate && retainedHits.count >= 2,
                         lastImpact: lastRetained, detectedImpacts: retainedHits)
        }

        // A quiet exchange may be absent from the first scan. Require two timed sounds at
        // an active table, and leave the new candidate unverified for point-by-point review.
        for bout in activity.bouts {
            let hits = impacts(from: bout.start - 0.25, to: bout.end + 0.32)
            guard let first = hits.first, let last = hits.last, last - first >= 0.40,
                  zip(hits, hits.dropFirst()).contains(where: { (0.25...1.8).contains($1 - $0) }),
                  !rallies.contains(where: { min($0.end, bout.end + 0.48) - max($0.start, bout.start - 0.48) > 0.17 })
            else { continue }
            let start = max(scope.start, bout.start - 0.87)
            let end = min(scope.end, bout.end + 0.67)
            let lower = refined.filter { $0.end <= first }.map(\.end).max() ?? scope.start
            let upper = refined.filter { $0.start >= last }.map(\.start).min() ?? scope.end
            let safeStart = max(lower, start)
            let safeEnd = min(upper, end)
            guard safeStart <= first, last <= safeEnd, safeEnd - safeStart >= Rally.minimumLength,
                  !refined.contains(where: { $0.start < safeEnd && safeStart < $0.end }) else { continue }
            refined.append(Rally(start: safeStart, end: safeEnd,
                                 score: min(90, (last - first) * 5 + Double(hits.count) * 2.6),
                                 impulseCount: hits.count, isHighlightCandidate: hits.count >= 3,
                                 lastImpact: last, detectedImpacts: Array(hits), softAudioRecovery: true))
        }
        return refined.sorted { $0.start < $1.start }
    }

    private static func lossStage(in signals: [RallySignal], from serve: Double, to finish: Double) -> LossStage? {
        guard let crossings = rallyCrossings(in: signals, from: serve, to: finish),
              let first = crossings.first, let last = crossings.last,
              first.time - serve <= 1.05, finish - last.time <= 1.05 else { return nil }
        return LossStage.allCases[min(crossings.count, 5) - 1]
    }

    private static func rallyCrossings(in signals: [RallySignal], from serve: Double,
                                      to finish: Double) -> [(time: Double, side: MatchSide)]? {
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
        return crossings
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

    private static func bounceSide(in samples: [BallSample], at index: Int, table: TableLayout) -> MatchSide? {
        let bounce = samples[index].point
        guard table.contains(bounce) else { return nil }
        let side = table.side(at: bounce)
        let direction: CGFloat = side == .right ? 1 : -1
        let before = samples[index - 2].point
        let after = samples[index + 2].point
        guard table.drops(from: before, to: bounce), table.drops(from: after, to: bounce),
              direction * table.travel(from: before, to: bounce) >= table.length * 0.035,
              direction * table.travel(from: bounce, to: after) >= table.length * 0.035 else { return nil }
        return side
    }

    private static func visibleFinish(in samples: [BallSample], table: TableLayout,
                                      near rallyEnd: Double?) -> (time: Double, winner: MatchSide)? {
        guard samples.count >= 11 else { return nil }
        let length = table.length
        for index in stride(from: samples.count - 5, through: 4, by: -1) {
            let bounce = samples[index]
            guard rallyEnd.map({ abs(bounce.time - $0) < 1.15 }) ?? true,
                  let receiving = bounceSide(in: samples, at: index, table: table) else { continue }
            let direction: CGFloat = receiving == .right ? 1 : -1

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
        try readVideo(asset, track: track, start: start, end: end,
                      search: search, transform: transform).traces
    }

    private static func readVideo(
        _ asset: AVURLAsset, track: AVAssetTrack, start: Double, end: Double,
        search: CGRect, transform: DisplayTransform, players: [CGRect] = [],
        exchangePlayers: [CGRect] = [], fartherExchangePlayers: [CGRect] = [], receiverReach: CGRect? = nil, trackBall: Bool = true,
        motionInterval: Double = PlayerMotion.interval, sampleSize: Int = 680, recoveryTable: TableLayout? = nil,
        transientStart: Double? = nil, netReview: NetReview? = nil
    ) throws -> (traces: [[BallSample]], flights: [[BallSample]], movement: [PlayerMotion], exchangeMotion: [PlayerMotion],
                 fartherExchangeMotion: [PlayerMotion], reachMotion: [PlayerMotion], transients: [[BallSample]], obstructions: [Double]) {
        let reader = AnalysisVideoReader(asset, track: track, start: start, end: end)

        var previous: GrayFrame?
        var lastTime = -1.0
        var tracks = BallTracks()
        var flights = BallTracks(minimumSamples: 6)
        var transientTracks = BallTracks(minimumSamples: 5)
        var older: GrayFrame?
        var obstructions: [Double] = []
        // In a side view a player walking across the camera changes a broad
        // area below the net. A ball passing over the table cannot do that.
        let foreground = recoveryTable.flatMap { table -> CGRect? in
            guard let centre = table.sideViewNetCentre else { return nil }
            let span = table.length
            let box = CGRect(x: centre.x - span * 0.27, y: centre.y + span * table.frameAspect * 0.07,
                             width: span * 0.54, height: span * table.frameAspect * 0.19)
            let bounds = transform.sourceBounds(for: box)
            return bounds.isEmpty ? nil : bounds
        }
        let sourceBounds = transform.sourceBounds(for: search)
        func visibleBounds(for areas: [CGRect]) -> [CGRect] {
            let boxes = areas.map { transform.sourceBounds(for: $0) }
            guard boxes.count == 2, zip(areas, boxes).allSatisfy({ original, clipped in
                !clipped.isEmpty && clipped.width * clipped.height >= original.width * original.height * 0.70
            }) else { return [] }
            return boxes
        }
        let playerBounds = visibleBounds(for: players)
        let exchangeBounds = visibleBounds(for: exchangePlayers)
        let fartherExchangeBounds = visibleBounds(for: fartherExchangePlayers)
        let reach = receiverReach.flatMap { region -> CGRect? in
            let area = transform.sourceBounds(for: region)
            return area.width * area.height >= region.width * region.height * 0.70 ? area : nil
        }
        var reachMotion: [PlayerMotion] = []
        let nearIndex = players.count == 2 && players[0].height < players[1].height ? 1 : 0
        let background = transform.sourceBounds(for: CGRect(x: 0.08, y: 0.04, width: 0.84, height: 0.16))
        var motionFrame: GrayFrame?
        var motionTick = -1
        var movement: [PlayerMotion] = []
        var exchanges: [PlayerMotion] = []
        var fartherExchanges: [PlayerMotion] = []
        while let frame = try reader.next() {
            if reader.discontinuity {
                previous = nil
                older = nil
                motionFrame = nil
                motionTick = -1
                tracks.endSequences()
                flights.endSequences()
                transientTracks.endSequences()
                netReview?.resetHistory()
            }
            let time = frame.presentationTimeStamp.seconds
            guard time.isFinite, time >= start, time <= end, time - lastTime >= 1 / 74 else { continue }
            let tick = Int((time / motionInterval).rounded())
            guard trackBall || tick != motionTick,
                  let pixelBuffer = frame.imageBuffer, let gray = GrayFrame(pixelBuffer, maxDimension: sampleSize) else { continue }
            netReview?.sample(gray, time: time)
            if trackBall, let previous, gray.width == previous.width, gray.height == previous.height {
                let spots = gray.movingDots(comparedWith: previous, transform: transform, search: search,
                                           sourceBounds: sourceBounds)
                tracks.add(spots.dots, at: time)
                flights.add(spots.dots + spots.streaks, at: time)
                if recoveryTable != nil || time >= (transientStart ?? .infinity) {
                    if let older, older.width == gray.width, older.height == gray.height {
                        transientTracks.add(previous.transientDots(before: older, after: gray, transform: transform,
                                                                 sourceBounds: sourceBounds), at: lastTime)
                    }
                    older = previous
                }
            }
            if (!playerBounds.isEmpty || !exchangeBounds.isEmpty || !fartherExchangeBounds.isEmpty) && tick != motionTick {
                if let motionFrame, tick == motionTick + 1,
                   gray.width == motionFrame.width, gray.height == motionFrame.height {
                    let jitter = gray.changedFraction(from: motionFrame, in: background)
                    // The narrow verification windows may be the only visible
                    // pair on an oblique table. They must not switch on the
                    // side-view obstruction filter and erase real ball paths.
                    if let foreground, !exchangeBounds.isEmpty || !playerBounds.isEmpty,
                       gray.changedFraction(from: motionFrame, in: foreground) > 0.10 {
                        obstructions.append(time)
                    }
                    if jitter < 0.09 {
                        if !playerBounds.isEmpty {
                            let near = gray.changedFraction(from: motionFrame, in: playerBounds[nearIndex])
                            let far = gray.changedFraction(from: motionFrame, in: playerBounds[1 - nearIndex])
                            movement.append(PlayerMotion(time: time, near: near, far: far))
                        }
                        if let nearBounds = exchangeBounds.first ?? fartherExchangeBounds.first {
                            let near = gray.changedFraction(from: motionFrame, in: nearBounds)
                            if !exchangeBounds.isEmpty {
                                let far = gray.changedFraction(from: motionFrame, in: exchangeBounds[1])
                                exchanges.append(PlayerMotion(time: time, near: near, far: far))
                            }
                            if !fartherExchangeBounds.isEmpty {
                                let far = gray.changedFraction(from: motionFrame, in: fartherExchangeBounds[1])
                                let otherNear = fartherExchangeBounds[0] == nearBounds ? near
                                    : gray.changedFraction(from: motionFrame, in: fartherExchangeBounds[0])
                                fartherExchanges.append(PlayerMotion(time: time, near: otherNear, far: far))
                                if let reach {
                                    let response = gray.changedFraction(from: motionFrame, in: reach)
                                    reachMotion.append(PlayerMotion(time: time, near: otherNear, far: response))
                                }
                            }
                        }
                    }
                }
                motionFrame = gray
                motionTick = tick
            }
            previous = gray
            lastTime = time
        }
        try Task.checkCancellation()
        return (tracks.traces, flights.traces, movement, exchanges, fartherExchanges, reachMotion, transientTracks.traces, obstructions)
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

// A foreshortened table can have apparently longer end lines than sidelines.
// Look for the bright tape above a darker mesh, parallel to the projected net.
// No geometry is written back to the user's calibration.
private final class NetReview {
    private let transform: DisplayTransform
    private let options: [TableLayout]
    private var votes: [[Double]] = []
    private var previous: (GrayFrame, Double)?
    private var older: GrayFrame?
    private var frames: [(Double, [CGPoint])] = []
    private let start: Double
    private let bounds: CGRect

    init(corners: TableCorners, layout: TableLayout, transform: DisplayTransform, start: Double) {
        self.transform = transform
        self.start = start
        var other = corners
        other.ends = layout.ends.other
        options = corners.ends == nil ? [layout, other.layout ?? layout] : [layout]
        let box = layout.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        bounds = transform.sourceBounds(for: box.insetBy(dx: -box.width * 0.20, dy: -box.height * 0.65))
    }

    private func tape(_ frame: GrayFrame, _ layout: TableLayout) -> Double {
        let (a,b) = layout.net
        let span = abs(b.x-a.x) * layout.frameAspect
        guard span >= 0.12, abs(b.y-a.y) < span * 0.60 else { return 0 }
        func light(_ x: CGFloat, _ y: CGFloat) -> Int {
            let p = transform.sourceBounds(for: CGRect(x: x, y: y, width: 0.00001, height: 0.00001))
            guard !p.isNull, !p.isEmpty else { return 0 }
            let i = min(frame.width-1, Int(p.minX * Double(frame.width)))
            let j = min(frame.height-1, Int(p.minY * Double(frame.height)))
            return Int(frame.luma[j * frame.width + i])
        }
        var best = 0.0
        for level in 5...14 {
            var hits = 0
            for k in 1...15 {
                let t = CGFloat(k) / 16
                let x = a.x + t * (b.x-a.x)
                let y = a.y + t * (b.y-a.y) - span * Double(level) / 100
                let white = max(light(x,y), light(x,y + span * 0.009), light(x,y - span * 0.009))
                if white >= 155 && white - light(x,y + span * 0.044) >= 43 { hits += 1 }
            }
            best = max(best, Double(hits))
        }
        return best
    }

    func resetHistory() {
        older = nil
        previous = nil
    }

    func sample(_ frame: GrayFrame, time: Double) {
        if votes.count < 5 { votes.append(options.map { tape(frame, $0) }) }
        guard time >= start else { return }
        if let previous, let older {
            let dots = previous.0.transientDots(before: older, after: frame, transform: transform, sourceBounds: bounds)
            frames.append((previous.1, dots))
        }
        older = previous?.0
        previous = (frame, time)
    }

    var layout: TableLayout? {
        guard votes.count == 5 else { return nil }
        let scores = options.indices.map { i in votes.map { $0[i] }.sorted()[2] }
        let i = scores.count == 2 && scores[1] > scores[0] ? 1 : 0
        guard scores[i] >= 9, scores.count == 1 || scores[i] >= scores[1-i] + 4 else { return nil }
        return options[i]
    }

    func finish(near time: Double) -> RallyEndingEvidence? {
        guard let layout else { return nil }
        return Self.contact(frames, layout: layout, near: time)
    }

    static func contact(_ frames: [(Double, [CGPoint])], layout: TableLayout, near time: Double) -> RallyEndingEvidence? {
        let (a,b) = layout.net
        let span = abs(b.x-a.x)
        guard span > 0.05 else { return nil }
        let height = span * layout.frameAspect * 0.10
        let centre = CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
        let nearSide = layout.side(at: CGPoint(x: centre.x, y: centre.y + height))
        // Coordinates along the tape and down from the net's base, in net heights.
        struct Dot { let x, y: Double }
        let spots: [[Dot]] = frames.map { _, points -> [Dot] in
            points.map { p -> Dot in
                let x = (p.x-a.x)/(b.x-a.x)
                return Dot(x: Double(x), y: Double((p.y-a.y-x*(b.y-a.y))/height))
            }.filter { (-0.17...1.17).contains($0.x) && (-3.6...3.2).contains($0.y) }
        }
        let shakes = frames.indices.filter { i in
            let band = spots[i].filter { (-1.23 ... -0.61).contains($0.y) }.map(\.x)
            return band.count >= 4 && (band.max() ?? 0) - (band.min() ?? 0) > 0.36
        }
        var hits: [RallyEndingEvidence] = []
        for i in frames.indices where (time-1.55...time+0.36).contains(frames[i].0) {
            let t = frames[i].0
            let before = frames.indices.filter { (0.025...0.20).contains(t-frames[$0].0) }
            let after = frames.indices.filter { (0.025...0.22).contains(frames[$0].0-t) }
            guard before.count >= 3, after.count >= 3 else { continue }
            for p in spots[i].prefix(3) where (-1.32...1.05).contains(p.y) {
                func offsets(_ indices: [Int], width: Double) -> [Double] {
                    indices.compactMap { k in
                        spots[k].prefix(4).first { abs($0.x-p.x) <= width && abs($0.y-p.y) < 3.2 }.map { $0.y-p.y }
                    }
                }
                let prior = offsets(before, width: 0.26)
                let tail = offsets(after, width: 0.18)
                // Impact followed by recoil and a pulse along the tape. A serve
                // touching the net and continuing through is not a lost point.
                if shakes.contains(where: { abs(frames[$0].0-t) <= 0.17 }),
                   (-0.04...1.04).contains(p.x), prior.count >= 3, tail.count >= 2 {
                    for sign in [1.0, -1.0] {
                        let toward = prior.map { $0 * sign }
                        let back = tail.map { $0 * sign }
                        guard sign > 0 ? p.y < -0.55 : p.y > -0.70 && p.y < 0,
                              toward.suffix(3).contains(where: { $0 > 1.4 }), toward.suffix(3).allSatisfy({ $0 > -0.16 }),
                              toward.filter({ $0 > 0.45 }).count >= 2,
                              back.prefix(3).allSatisfy({ $0 > -0.15 }),
                              back.prefix(4).contains(where: { $0 > 0.48 }) else { continue }
                        let hitter = sign > 0 ? nearSide : nearSide.opposite
                        hits.append(.init(kind: .net, time: t, hitter: hitter))
                    }
                }
                // A softer return can die against the mesh without shaking it.
                // Require a near-side approach and two low, decaying bounces.
                guard (0.35...1.05).contains(p.y), abs(p.x-0.5) < 0.67,
                      prior.count >= 2, prior.suffix(2).allSatisfy({ $0 < -0.18 }), tail.count >= 4,
                      tail.prefix(3).allSatisfy({ $0 < -0.18 }) else { continue }
                let arc = frames.indices.filter { (0.05...0.60).contains(frames[$0].0-t) }.compactMap { k in
                    spots[k].prefix(3).first { abs($0.x-p.x) < 0.25 && (-0.98...0.34).contains($0.y) }
                }
                guard arc.count >= 10, let low = arc.indices.dropFirst(3).dropLast(3).max(by: { arc[$0].y < arc[$1].y }),
                      arc[low].y > -0.2, arc[..<low].contains(where: { $0.y < -0.46 }),
                      arc[(low+1)...].contains(where: { $0.y < -0.46 }),
                      zip(arc,arc.dropFirst()).allSatisfy({ abs($0.x-$1.x) < 0.065 && abs($0.y-$1.y) < 0.52 }) else { continue }
                hits.append(.init(kind: .net, time: t, hitter: nearSide))
            }
        }
        guard let hit = hits.last, hits.allSatisfy({ $0.hitter == hit.hitter && hit.time-$0.time < 0.25 }) else { return nil }
        return hit
    }
}

private struct GrayFrame {
    let width: Int
    let height: Int
    let luma: [UInt8]

    init?(_ image: CVPixelBuffer, maxDimension: Int = 680) {
        guard CVPixelBufferGetPlaneCount(image) > 0 else { return nil }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return nil }
        let rawWidth = CVPixelBufferGetWidthOfPlane(image, 0)
        let rawHeight = CVPixelBufferGetHeightOfPlane(image, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let longest = max(rawWidth, rawHeight)
        let scaled = min(1, Double(maxDimension) / Double(longest))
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

    func changedFraction(from before: Self, in bounds: CGRect) -> Double {
        guard !bounds.isEmpty else { return 1 }
        let xStart = max(1, Int(bounds.minX * Double(width)))
        let xEnd = min(width - 1, Int(bounds.maxX * Double(width)))
        let yStart = max(1, Int(bounds.minY * Double(height)))
        let yEnd = min(height - 1, Int(bounds.maxY * Double(height)))
        guard xStart < xEnd, yStart < yEnd else { return 1 }
        var total = 0
        var changed = 0
        for y in stride(from: yStart, to: yEnd, by: 3) {
            for x in stride(from: xStart, to: xEnd, by: 3) {
                let i = y * width + x
                let current = Int(luma[i - 1]) + 2 * Int(luma[i]) + Int(luma[i + 1])
                let earlier = Int(before.luma[i - 1]) + 2 * Int(before.luma[i]) + Int(before.luma[i + 1])
                if abs(current - earlier) > 4 * 20 { changed += 1 }
                total += 1
            }
        }
        return Double(changed) / Double(total)
    }

    func transientDots(before: Self, after: Self, transform: DisplayTransform, sourceBounds: CGRect) -> [CGPoint] {
        let r = max(4, min(width, height) / 64)
        let x0 = max(r, Int(sourceBounds.minX * CGFloat(width)))
        let x1 = min(width - r, Int(ceil(sourceBounds.maxX * CGFloat(width))))
        let y0 = max(r, Int(sourceBounds.minY * CGFloat(height)))
        let y1 = min(height - r, Int(ceil(sourceBounds.maxY * CGFloat(height))))
        guard x0 < x1, y0 < y1 else { return [] }
        let ring = [-r, r, -r * width, r * width, -r * width - r, -r * width + r, r * width - r, r * width + r]
        var found: [(point: CGPoint, strength: Int)] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = y * width + x
                let level = Int(luma[i])
                guard level >= 135 else { continue }
                let contrast = level - Int(max(before.luma[i], after.luma[i]))
                guard contrast >= 18 else { continue }
                // A small ball or blur changes the centre but leaves most of its surroundings stable.
                var moving = 0
                for offset in ring {
                    let j = i + offset
                    if abs(Int(luma[j]) - Int(before.luma[j])) > 22 ||
                        abs(Int(luma[j]) - Int(after.luma[j])) > 22 { moving += 1 }
                }
                guard moving <= 3 else { continue }
                let point = transform.map(CGPoint(x: Double(x) / Double(width), y: Double(y) / Double(height)))
                found.append((point, contrast * 2 + level - moving * 12))
            }
        }
        return distinctSpots(found)
    }

    func movingDots(comparedWith before: Self, transform: DisplayTransform, search: CGRect,
                    sourceBounds: CGRect) -> (dots: [CGPoint], streaks: [CGPoint]) {
        let rim = max(3, min(width, height) / 80)
        guard !sourceBounds.isEmpty else { return ([], []) }
        let xStart = max(rim, Int(sourceBounds.minX * CGFloat(width)))
        let xEnd = min(width - rim, Int(ceil(sourceBounds.maxX * CGFloat(width))))
        let yStart = max(rim, Int(sourceBounds.minY * CGFloat(height)))
        let yEnd = min(height - rim, Int(ceil(sourceBounds.maxY * CGFloat(height))))
        guard xStart < xEnd, yStart < yEnd else { return ([], []) }
        var found: [(point: CGPoint, strength: Int)] = []
        var streaks: [(point: CGPoint, strength: Int)] = []
        for y in yStart..<yEnd {
            for x in xStart..<xEnd {
                let index = y * width + x
                let level = Int(luma[index])
                let motion = level - Int(before.luma[index])
                guard level >= 173, motion >= 25 else { continue }
                let vertical = level - max(Int(luma[index - rim * width]), Int(luma[index + rim * width])) >= 17
                let horizontal = level - max(Int(luma[index - rim]), Int(luma[index + rim])) >= 17
                guard vertical || horizontal else { continue }
                let point = transform.map(CGPoint(x: Double(x) / Double(width), y: Double(y) / Double(height)))
                guard search.contains(point) else { continue }
                if vertical && horizontal {
                    found.append((point, motion + level))
                } else {
                    // Sample farther along the blurred dimension, including rotated footage.
                    let radius = 3 * rim
                    let coordinate = vertical ? x : y
                    let limit = vertical ? width : height
                    let offset = vertical ? radius : radius * width
                    if coordinate >= radius, coordinate + radius < limit,
                       level - Int(luma[index - offset]) >= 17, level - Int(luma[index + offset]) >= 17 {
                        streaks.append((point, motion + level))
                    }
                }
            }
        }
        return (distinctSpots(found), distinctSpots(streaks))
    }

    private func distinctSpots(_ found: [(point: CGPoint, strength: Int)]) -> [CGPoint] {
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
    let minimumSamples: Int
    var active: [[BallSample]] = []
    var finished: [[BallSample]] = []

    init(minimumSamples: Int = 11) { self.minimumSamples = minimumSamples }

    var traces: [[BallSample]] { finished + active.filter { $0.count >= minimumSamples } }

    mutating func endSequences() {
        finished.append(contentsOf: active.filter { $0.count >= minimumSamples })
        active.removeAll()
    }

    mutating func add(_ spots: [CGPoint], at time: Double) {
        var available = spots
        var next: [[BallSample]] = []
        for var track in active.sorted(by: { $0.count > $1.count }) {
            guard let last = track.last else { continue }
            let gap = time - last.time
            if gap > 0.105 {
                if track.count >= minimumSamples { finished.append(track) }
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

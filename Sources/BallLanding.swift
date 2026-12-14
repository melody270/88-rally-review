import Foundation
import simd

enum BallLanding {
    static func fuse(_ events: [TimelineEvent], tracks: [[BallSample]], table: TableLayout) throws -> [TimelineEvent] {
        try Task.checkCancellation()
        var additions: [TimelineEvent] = []
        for track in tracks where !track.isEmpty {
            let evidence = try candidates(in: track, table: table)
            additions += merge(rule: evidence.rule, tt3d: evidence.tt3d)
        }
        try Task.checkCancellation()
        return augment(events, with: additions)
    }

    // 保留两路独立结果，便于用相同球心和原始时间戳复核漏检。
    static func candidates(in track: [BallSample], table: TableLayout) throws
        -> (rule: [TimelineEvent], tt3d: [TimelineEvent]) {
        guard !track.isEmpty else { return ([], []) }
        let width = 1920 * min(1, table.frameAspect)
        let height = width / table.frameAspect
        let samples = track.map {
            TT3DSegmentation.Sample(time: $0.time, pixel: SIMD2($0.point.x * width, $0.point.y * height))
        }
        let changes = try TT3DSegmentation.detect(samples, imageSize: CGSize(width: width, height: height))
        let contacts = ContactFilter(table: table, width: width)
        let tt3d = changes.compactMap { change -> TimelineEvent? in
            let point = CGPoint(x: change.pixel.x / width, y: change.pixel.y / height)
            guard contacts.contains(point, table: table) else { return nil }
            return TimelineEvent(time: change.time, kind: .bounce, side: table.side(at: point))
        }

        var rule: [TimelineEvent] = []
        var start = 0
        for end in 1...track.count {
            guard end == track.count || track[end].time - track[end - 1].time > 0.105 else { continue }
            try Task.checkCancellation()
            if end - start >= 11 {
                let events = PointDetector.timelineEvents(in: Array(track[start..<end]), table: table)
                rule += events.filter { $0.kind == .bounce }
            }
            start = end
        }
        return (distinct(rule), distinct(tt3d))
    }

    private static func distinct(_ events: [TimelineEvent]) -> [TimelineEvent] {
        var last: [MatchSide: Double] = [:]
        return events.filter { event in
            guard let side = event.side, event.time - (last[side] ?? -.infinity) > 0.12 else { return false }
            last[side] = event.time
            return true
        }
    }

    // 每条证据只使用一次。按距离从小到大配对，防止较早事件抢占更近的匹配。
    private static func pairs(_ left: [TimelineEvent], _ right: [TimelineEvent]) -> [(Int, Int)] {
        var choices: [(i: Int, j: Int, delta: Double)] = []
        let tolerance = 0.067 // 开发集约两帧，时间戳单位为秒。
        for (i, event) in left.enumerated() where event.kind == .bounce && event.side != nil {
            var j = right.firstIndex(atOrAfter: event.time - tolerance, by: \.time)
            while j < right.count && right[j].time <= event.time + tolerance {
                if right[j].side == event.side {
                    choices.append((i, j, abs(right[j].time - event.time)))
                }
                j += 1
            }
        }
        var usedLeft: Set<Int> = [], usedRight: Set<Int> = []
        var result: [(Int, Int)] = []
        for pair in choices.sorted(by: { $0.delta < $1.delta }) {
            guard !usedLeft.contains(pair.i), !usedRight.contains(pair.j) else { continue }
            usedLeft.insert(pair.i)
            usedRight.insert(pair.j)
            result.append((pair.i, pair.j))
        }
        return result
    }

    static func merge(rule: [TimelineEvent], tt3d: [TimelineEvent]) -> [TimelineEvent] {
        let matches = pairs(rule, tt3d)
        let agreement = Set(matches.map { $0.0 }), used = Set(matches.map { $0.1 })
        var additions = rule
        for i in rule.indices {
            additions[i].status = agreement.contains(i) ? .observed : .uncertain
            additions[i].reason = agreement.contains(i) ? "BlurBall 球心，原规则与 TT3D 一致。" : "BlurBall 球心，仅原规则检出。"
        }
        for i in tt3d.indices where !used.contains(i) {
            var event = tt3d[i]
            event.status = .uncertain
            event.reason = "BlurBall 球心，仅 TT3D 检出。"
            additions.append(event)
        }
        return additions.sorted { $0.time < $1.time }
    }

    private static func augment(_ events: [TimelineEvent], with additions: [TimelineEvent]) -> [TimelineEvent] {
        guard !additions.isEmpty else { return events }
        let sorted = additions.sorted { $0.time < $1.time }
        var result = events
        var used: Set<Int> = []
        for (i, j) in pairs(events, sorted) {
            used.insert(j)
            guard !result[i].reason.contains(sorted[j].reason) else { continue }
            if !result[i].reason.isEmpty { result[i].reason += " " }
            result[i].reason += sorted[j].reason
        }
        for j in sorted.indices where !used.contains(j) {
            var event = sorted[j]
            event.supplementalLanding = true
            result.append(event)
        }
        return result.sorted { $0.time < $1.time }
    }

    // 四角投影仅用于过滤转折候选。沿用实验室图像边距和台面 4 cm 容差。
    private struct ContactFilter {
        let margin: Double
        let inverse: simd_double3x3

        init(table: TableLayout, width: Double) {
            let p = table.points.map { SIMD3<Double>($0.x, $0.y, 1) }
            let span = p.flatMap { a in p.map { b in hypot(a.x - b.x, (a.y - b.y) / table.frameAspect) } }.max() ?? 0
            margin = max(2 / width, span * 0.004)
            let i = table.ends.firstEdge
            let origin = p[i], short = p[i + 1], long = p[(i + 3) % 4]
            // 对角点在三个基点的齐次坐标决定透视缩放。
            let weights = simd_double3x3(columns: (origin, short, long)).inverse * p[i + 2]
            inverse = simd_double3x3(columns: (-weights.x * origin, weights.y * short, weights.z * long)).inverse
        }

        func contains(_ point: CGPoint, table: TableLayout) -> Bool {
            guard (0...1).contains(point.x), (0...1).contains(point.y), table.contains(point, margin: margin) else { return false }
            let p = inverse * SIMD3<Double>(point.x, point.y, 1)
            let sum = p.x + p.y + p.z
            return (-0.04...1.565).contains(1.525 * p.y / sum) && (-0.04...2.78).contains(2.74 * p.z / sum)
        }
    }
}

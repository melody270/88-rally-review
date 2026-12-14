import AVFoundation
import Foundation

/// 单侧向前或向上挥动的动作候选。仅凭姿态不能判定触球。
enum SwingDetector {
    struct Swing: Sendable, Codable {
        let time: Double
        let side: MatchSide
        let strength: Double
    }

    typealias Frame = ServeActivityDetector.Frame
    private typealias Pose = ServeActivityDetector.Pose
    private typealias Joint = ServeActivityDetector.Joint

    static func scan(_ source: URL, scopes: [AnalysisRange], table: TableLayout, turns: Int,
                     progress: @escaping @Sendable (Double) async -> Void) async throws -> [Swing] {
        try Task.checkCancellation()
        let ranges = scopes.filter { $0.start.isFinite && $0.end.isFinite && $0.duration > 0 }
        guard !ranges.isEmpty, let bounds = bounds(for: table) else { await progress(1); return [] }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, orientation) = try await track.load(.naturalSize, .preferredTransform)
        let display = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: 0)
            .rotated(((turns % 4) + 4) % 4).orientation
        let total = ranges.reduce(0) { $0 + $1.duration }
        var elapsed = 0.0
        var result: [Swing] = []
        for range in ranges {
            try Task.checkCancellation()
            let offset = elapsed
            let frames = try await ServeActivityDetector.readPoses(asset, track: track, scope: range,
                                                                  bounds: bounds, display: display) { fraction in
                await progress(min(1, (offset + range.duration * fraction) / total))
            }
            try Task.checkCancellation()
            // readPoses 多读前后 100 ms，不让相邻分析段为本段补足动作。
            result += detect(frames.filter { range.start <= $0.time && $0.time < range.end }, bounds: bounds)
            elapsed += range.duration
        }
        return result.sorted { $0.time < $1.time }
    }

    static func bounds(for table: TableLayout) -> ServePoseBounds? {
        func centre(_ i: Int) -> CGPoint {
            let a = table.points[i], b = table.points[(i + 1) % 4]
            return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        let a = centre(table.ends.firstEdge), b = centre(table.ends.firstEdge + 2)
        let xs = table.points.map(\.x)
        let span = (xs.max() ?? 0) - (xs.min() ?? 0)
        guard table.sideViewNetCentre != nil, span >= 0.15, abs(a.x - b.x) >= 0.45 * span else { return nil }
        let near = a.y > b.y ? a : b, far = a.y > b.y ? b : a
        let height = span * table.frameAspect
        // 让手臂能伸至台内，边缘裁剪到有效画面。Vision 坐标原点在左下角。
        func crop(_ end: CGPoint, close: Bool) -> CGRect {
            func snap(_ x: CGFloat) -> CGFloat { min(1, max(0, (x * 200).rounded() / 200)) }
            let inside = span * (close ? 0.16 : 0.19)
            let outside = span * (close ? 0.80 : 0.60)
            let onLeft = end.x < (a.x + b.x) / 2
            let left = snap(end.x - (onLeft ? outside : inside))
            let right = snap(end.x + (onLeft ? inside : outside))
            let top = snap(end.y - height * (close ? 0.455 : 0.35))
            let bottom = snap(end.y + height * (close ? 0.44 : 0.325))
            return CGRect(x: left, y: 1 - bottom, width: right - left, height: bottom - top)
        }
        let nearCrop = crop(near, close: true), farCrop = crop(far, close: false)
        guard !nearCrop.isEmpty, !farCrop.isEmpty else { return nil }
        return ServePoseBounds(near: nearCrop, far: farCrop,
                               nearOnLeft: near.x < far.x, aspect: table.frameAspect)
    }

    static func detect(_ frames: [Frame], bounds: ServePoseBounds) -> [Swing] {
        guard frames.count >= 3 else { return [] }
        var result: [Swing] = []
        for side in [MatchSide.left, .right] {
            let near = (side == .left) == bounds.nearOnLeft
            let body = frames.map { near ? $0.near : $0.far }
            let direction = side == .left ? 1.0 : -1.0
            var peaks: [Swing] = []
            for i in 2..<body.count {
                let dt = frames[i].time - frames[i - 2].time
                guard (0.08...0.19).contains(dt) else { continue }
                var strength = motion(body[i - 2], body[i], direction: direction, aspect: bounds.aspect)
                // 发球时持拍手可短暂藏在身后，最多跨过两帧找从身后向前的动作。
                if i >= 3, frames[i].time - frames[i - 3].time <= 0.22 {
                    strength = max(strength, motion(body[i - 3], body[i], direction: direction,
                                                    aspect: bounds.aspect, crossingOnly: true))
                }
                guard strength > 0 else { continue }
                let swing = Swing(time: frames[i - 1].time, side: side, strength: strength)
                if let last = peaks.last, swing.time - last.time < 0.42 {
                    if strength > last.strength { peaks[peaks.count - 1] = swing }
                } else { peaks.append(swing) }
            }
            result += peaks
        }
        return result.sorted { $0.time < $1.time }
    }

    private static func motion(_ a: Pose, _ b: Pose, direction: Double, aspect: Double, crossingOnly: Bool = false) -> Double {
        guard let n = a.neck, let m = b.neck, let r = a.root, let s = b.root,
              min(n.confidence, m.confidence, r.confidence, s.confidence) >= 0.28 else { return 0 }
        // 以颈髋距离为单位。躯干大小或位置跳变通常是切到了背景人物。
        let old = n.distance(from: r, aspect: aspect), new = m.distance(from: s, aspect: aspect)
        let scale = (old + new) / 2
        guard scale >= 0.055, min(old, new) >= 0.72 * max(old, new),
              min(r.y - n.y, s.y - m.y) > 0.38 * scale,
              n.distance(from: m, aspect: aspect) < 0.62 * scale,
              r.distance(from: s, aspect: aspect) < 0.55 * scale else { return 0 }
        // 将左右两端统一为朝球台为正，比较相对颈部的位移以去掉走动。
        let dx = direction * aspect / scale
        guard min((n.x - r.x) * dx, (m.x - s.x) * dx) >= -0.10 else { return 0 }
        func arm(_ wrist: KeyPath<Pose, Joint?>, _ elbow: KeyPath<Pose, Joint?>, otherElbow: Joint?, otherWrist: Joint?) -> Double {
            guard let e = a[keyPath: elbow], let f = b[keyPath: elbow],
                  min(e.confidence, f.confidence) > 0.27 else { return 0 }
            let forward = ((f.x - m.x) - (e.x - n.x)) * dx
            let up = ((e.y - n.y) - (f.y - m.y)) / scale
            let elbowTravel = hypot(forward, up)
            // 对侧手肘仍在身后引拍时，前手抬起多为抛球或保持平衡。
            if let otherElbow, otherElbow.confidence > 0.35, (otherElbow.x - m.x) * dx < -0.65 { return 0 }
            if let otherWrist, otherWrist.confidence > 0.35, (otherWrist.x - m.x) * dx < -0.70 { return 0 }
            if forward > 0.45, forward < 1.15, (e.x - n.x) * dx < -0.25,
               (f.x - m.x) * dx >= 0, let v = b[keyPath: wrist], v.confidence > 0.35,
               (v.x - m.x) * dx > 0.12 { return min(0.70, forward) }
            guard !crossingOnly, elbowTravel < 0.95, forward >= -0.14 else { return 0 }
            guard let w = a[keyPath: wrist], let v = b[keyPath: wrist],
                  min(w.confidence, v.confidence) > 0.27 else {
                // 球拍手被躯干遮挡时，保留较弱的伸肘证据。
                guard (f.x - m.x) * dx > 0.44, forward > -0.04, up > 0.14 else { return 0 }
                return min(0.40, 0.10 + elbowTravel)
            }
            let reach = (v.x - m.x) * dx
            let push = reach - (w.x - n.x) * dx
            let lift = ((w.y - n.y) - (v.y - m.y)) / scale
            let travel = hypot(push, lift)
            let drives = push > 0.17 && forward > 0.03 && lift > -0.12
            let lifts = lift > 0.17 && push > -0.24 && (up > 0.04 || forward > 0.10) && reach > 0.42
            guard reach >= 0.28, travel < 1.55, elbowTravel > 0.08, drives || lifts else { return 0 }
            let strength = 0.72 * travel + 0.28 * elbowTravel
            return strength >= 0.25 ? min(1, strength) : 0
        }
        return max(arm(\.leftWrist, \.leftElbow, otherElbow: b.rightElbow, otherWrist: b.rightWrist),
                   arm(\.rightWrist, \.rightElbow, otherElbow: b.leftElbow, otherWrist: b.leftWrist))
    }
}

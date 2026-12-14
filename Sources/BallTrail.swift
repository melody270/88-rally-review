import Foundation
import CoreGraphics

enum BallTrail {
    // 球心时间来自原片 PTS。相邻帧有观测时直接用实测坐标；仅插补同段内的短缺口。
    static func visible(in tracks: [[BallSample]], at time: Double, frameStep: Double = 1.0/30) -> [CGPoint] {
        guard let track = tracks.last(where: { ($0.first?.time ?? .infinity) <= time + 0.0001 }) else { return [] }
        let end = track.firstIndex(atOrAfter: time + 0.0001, by: \.time)
        guard end > 0 else { return [] }
        let last = track[end - 1]
        let age = time - last.time
        var first = end - 1
        while first > 0, time - track[first - 1].time <= 0.20, connected(track[first - 1], track[first]) {
            first -= 1
        }
        var points = track[first..<end].map(\.point)
        if age + 0.0005 >= frameStep {
            guard end < track.count, connected(last, track[end]) else { return [] }
            let delta = track[end].time - last.time
            let t = age / delta
            points.append(CGPoint(x: last.point.x + t * (track[end].point.x - last.point.x),
                                  y: last.point.y + t * (track[end].point.y - last.point.y)))
        }
        return points
    }

    private static func connected(_ a: BallSample, _ b: BallSample) -> Bool {
        let dt = b.time - a.time
        return dt > 0 && dt <= 0.15 && hypot(a.point.x-b.point.x, a.point.y-b.point.y) <= min(0.28, 4.0*dt + 0.02)
    }

    // 时间轴只补充未被观测覆盖的刷新时刻，不将可变帧率录像量化为整数帧号。
    static func ticks(in tracks: [[BallSample]], start: Double, end: Double, step: Double) -> [Double] {
        guard start < end, step.isFinite, step > 0 else { return [] }
        var result = [start]
        for track in tracks {
            guard let last = track.last, last.time + step >= start, let first = track.first, first.time < end else { continue }
            let lower = max(0, track.firstIndex(atOrAfter: start, by: \.time) - 1)
            for i in lower..<track.count {
                let t = track[i].time
                if t >= end { break }
                if t > result.last! + 0.0001 { result.append(t) }
                let limit = min(end, i + 1 < track.count ? track[i+1].time : t + step * 1.5)
                var tick = t + step
                while tick < limit - 0.0001 {
                    if tick > result.last! + 0.0001 { result.append(tick) }
                    if tick - t >= 0.46 { break }
                    tick += step
                }
            }
        }
        return result
    }

    // Apply the same leveling and crop as the AVVideoComposition after the detector's rotation.
    static func project(_ points: [CGPoint], geometry: VideoGeometry, leveling: VideoLeveling,
                        crop: FrameCrop, spanCrop: FrameCrop?) -> [CGPoint] {
        let bounds = geometry.uprightBounds
        let presentation = geometry.leveled(leveling)
        let base = crop.preservingScore(presentation.sourceScore)
        let box = (spanCrop ?? base).rect
        let render = presentation.geometry.renderSize(for: base)
        let scale = spanCrop == nil ? 1 : max(render.width / (box.width * bounds.width),
                                             render.height / (box.height * bounds.height))
        let change = geometry.orientation.inverted().concatenating(presentation.geometry.orientation)
        return points.map { point in
            let raw = CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.minY + point.y * bounds.height)
            let leveled = raw.applying(change)
            let x = leveled.x - presentation.geometry.uprightBounds.minX - box.minX * bounds.width
            let y = leveled.y - presentation.geometry.uprightBounds.minY - box.minY * bounds.height
            if spanCrop == nil { return CGPoint(x: x / render.width, y: y / render.height) }
            return CGPoint(x: 0.5 + (x - box.width * bounds.width / 2) * scale / render.width,
                           y: 0.5 + (y - box.height * bounds.height / 2) * scale / render.height)
        }
    }
}

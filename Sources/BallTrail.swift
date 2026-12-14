import Foundation
import CoreGraphics

enum BallTrail {
    // Times are source PTS, including when previewing folds or disjoint selections.
    static func visible(in tracks: [[BallSample]], at time: Double) -> [CGPoint] {
        guard let track = tracks.last(where: { ($0.first?.time ?? .infinity) <= time + 0.0001 }) else { return [] }
        let end = track.firstIndex(atOrAfter: time + 0.0001, by: \.time)
        guard end > 0, time - track[end - 1].time < 0.075 else { return [] }
        var first = end - 1
        while first > 0, time - track[first - 1].time <= 0.20,
              track[first].time - track[first - 1].time < 0.075 {
            first -= 1
        }
        return track[first..<end].map(\.point)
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

import AVFoundation
import Combine
import SwiftUI

/// 原片与两张球台图共用 AVPlayerItem 时基。只准备播放头附近的矢量路径，
/// 起播与变速时将图层的本地时间锚定到媒体时间。两次 UI 通知之间由合成器自行播放。
struct BallPlayback: NSViewRepresentable {
    @ObservedObject var model: StudioModel
    var camera: CourtCamera? = nil

    func makeNSView(context: Context) -> Overlay { Overlay() }

    func updateNSView(_ view: Overlay, context: Context) {
        view.update(model, camera: camera)
    }

    final class Overlay: NSView {
        private weak var model: StudioModel?
        private var playhead: AnyCancellable?
        private weak var item: AVPlayerItem?
        private var synced: CALayer?
        private var camera: CourtCamera?
        private var revision = -1
        private var lastRate: Float = 0
        private var pausedAt: Double?
        private var renderedSize = CGSize.zero
        private var covered: Range<Double> = 0..<0

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            if let model, renderedSize != bounds.size { update(model, camera: camera) }
        }

        func update(_ model: StudioModel, camera: CourtCamera?, seekTime: Double? = nil) {
            if self.model !== model {
                self.model = model
                // 暂停逐帧时视频会先换帧，直接同步到目标时间，不等编辑器下一轮布局。
                playhead = model.$position.dropFirst().sink { [weak self, weak model] time in
                    guard let self, let model, model.player.rate == 0, model.operation == nil else { return }
                    self.update(model, camera: self.camera, seekTime: time)
                }
            }
            let cameraChanged = self.camera != camera
            self.camera = camera
            guard let item = model.player.currentItem, model.playbackReady, bounds.width > 0, bounds.height > 0 else {
                synced?.removeFromSuperlayer()
                synced = nil
                return
            }
            let clock = item.currentTime().seconds
            guard clock.isFinite else { return }
            let rate = model.player.timeControlStatus == .playing ? model.player.rate : 0
            let now = rate != 0 ? clock : (seekTime ?? model.position)
            let changed = self.item !== item || revision != model.playbackRevision ||
                renderedSize != bounds.size || cameraChanged
            if !changed, let synced {
                if rate == 0, pausedAt == now { return }
                if rate != 0, pausedAt == nil, covered.contains(now) {
                    let drift = abs(synced.convertTime(CACurrentMediaTime(), from: nil) - clock)
                    if lastRate != rate || drift > 0.008 { align(synced, to: item, rate: rate) }
                    return
                }
            }
            // 暂停和逐帧定位只画当前帧。此时播放器可能还在 seek，不能沿用旧时钟。
            pausedAt = rate == 0 ? now : nil
            self.item = item
            revision = model.playbackRevision
            renderedSize = bounds.size
            let start = max(0, now - 0.45), end = now + 3
            covered = start..<(end - 0.7)
            let times = rate == 0 ? [now] : model.playbackTicks(from: start, to: end) + [end]
            let keyTimes = times.map { NSNumber(value: ($0 - start) / (end - start)) }
            let video = AVMakeRect(aspectRatio: model.cropSize, insideRect: bounds)
            let styles = camera == nil ? Ink.video(width: video.width) : Ink.court
            var paths = Array(repeating: [CGPath](), count: styles.count)
            for time in times {
                let drawing: [CGPath]
                if let camera {
                    drawing = camera.paths(for: model.flights(at: time))
                } else {
                    drawing = Self.videoPaths(model.ballTrail(at: time), rect: video)
                }
                for i in drawing.indices { paths[i].append(drawing[i]) }
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            wantsLayer = true
            let group = CALayer()
            group.frame = camera == nil ? video : bounds
            group.masksToBounds = true
            for (i, style) in styles.enumerated() where paths[i].contains(where: { !$0.isEmpty }) {
                let shape = CAShapeLayer()
                shape.frame = group.bounds
                shape.strokeColor = style.stroke?.cgColor
                shape.fillColor = style.fill?.cgColor
                shape.lineWidth = style.width
                shape.lineJoin = .round
                shape.lineCap = .round
                shape.lineDashPattern = style.dash
                group.addSublayer(shape)
                if rate == 0 {
                    shape.path = paths[i][0]
                    continue
                }
                let animation = CAKeyframeAnimation(keyPath: "path")
                animation.values = paths[i]
                animation.keyTimes = keyTimes
                animation.calculationMode = .discrete
                animation.beginTime = start > 0 ? start : AVCoreAnimationBeginTimeAtZero
                animation.duration = end - start
                animation.isRemovedOnCompletion = false
                shape.add(animation, forKey: "ballPath")
            }
            synced?.removeFromSuperlayer()
            synced = group
            layer?.addSublayer(group)
            if rate != 0 { align(group, to: item, rate: rate) }
        }

        private func align(_ group: CALayer, to item: AVPlayerItem, rate: Float) {
            guard let parent = group.superlayer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let host = CACurrentMediaTime()
            group.beginTime = parent.convertTime(host, from: nil)
            group.timeOffset = item.currentTime().seconds
            group.speed = rate
            lastRate = rate
            CATransaction.commit()
        }

        private static func videoPaths(_ points: [CGPoint], rect: CGRect) -> [CGPath] {
            let paths = (0..<5).map { _ in CGMutablePath() }
            guard let head = points.last else { return paths + [paths[4]] }
            func pixel(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x * rect.width, y: point.y * rect.height)
            }
            for i in 1..<points.count {
                let path = paths[min(3, i * 4 / points.count)]
                path.move(to: pixel(points[i-1]))
                path.addLine(to: pixel(points[i]))
            }
            let p = pixel(head), radius = max(4, rect.width / 190)
            paths[4].addEllipse(in: CGRect(x: p.x-radius, y: p.y-radius, width: radius*2, height: radius*2))
            return paths + [paths[4]]
        }
    }

    struct Ink {
        var stroke: NSColor?
        var fill: NSColor? = nil
        var width: CGFloat = 1.5
        var dash: [NSNumber]? = nil
        static let yellow = NSColor(srgbRed: 1, green: 0.88, blue: 0.16, alpha: 1)
        static func video(width: CGFloat) -> [Self] {
            (1...4).map { Self(stroke: yellow.withAlphaComponent(CGFloat($0)/5), width: max(4,width/190)*0.72) }
            + [Self(stroke: .black.withAlphaComponent(0.6), width: 3), Self(stroke: yellow, width: 1.8)]
        }
        static let court = [
            Self(stroke: .white.withAlphaComponent(0.7), width: 1.4, dash: [3,3]),
            Self(stroke: yellow, width: 2),
            Self(stroke: yellow, width: 2, dash: [3,4]),
            Self(stroke: yellow, fill: yellow),
            Self(stroke: .systemOrange),
            Self(stroke: yellow, width: 1),
            Self(stroke: .white.withAlphaComponent(0.6), width: 1, dash: [2,2]),
            Self(stroke: .white, fill: yellow, width: 1.2),
            Self(stroke: .white, width: 1.2)
        ]
    }
}

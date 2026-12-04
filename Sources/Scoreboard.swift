import AVFoundation
import CoreText
import Foundation
import QuartzCore

struct MatchScore: Equatable, Sendable {
    var left = 0
    var right = 0
}

struct ScoreCue: Identifiable, Equatable, Sendable {
    let time: Double
    let score: MatchScore
    var id: Double { time }
}

struct PointAward: Equatable, Identifiable, Sendable {
    let id: UUID
    let time: Double
    let winner: MatchSide
    let automatic: Bool
}

enum ScoreboardPosition: String, CaseIterable, Hashable, Sendable {
    case bottomLeft = "左下", bottomRight = "右下", topLeft = "左上", topRight = "右上"

    static let defaultPosition: Self = .topRight

    func rect(in video: CGSize) -> CGRect {
        guard video.width > 0, video.height > 0 else { return .zero }
        let style = ScoreboardRendering.artboard
        let referenceWidth: CGFloat = video.width >= video.height ? 1_140 : 870
        let scale = min(video.width / referenceWidth, video.height / 640)
        let width = style.width * scale, height = style.height * scale
        let xInset = video.width * 0.035, yInset = video.height * 0.052
        let x = self == .topRight || self == .bottomRight ? video.width - width - xInset : xInset
        let y = self == .topLeft || self == .topRight ? yInset : video.height - height - yInset
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

struct Scoreboard: Equatable, Sendable {
    var enabled = false
    var leftName = "选手 A"
    var rightName = "选手 B"
    var openingScore = MatchScore()
    var position: ScoreboardPosition = .defaultPosition
    private(set) var cues: [ScoreCue] = []
    private(set) var awards: [PointAward] = []
    private var nonPoints: [UUID: Double] = [:]

    func score(at time: Double) -> MatchScore {
        allChanges.last { $0.time <= time }?.score ?? openingScore
    }

    mutating func set(_ score: MatchScore, at time: Double) {
        let second = max(0, (time * 60).rounded(.down) / 60)
        if self.score(at: second) == score { return }
        cues.removeAll { $0.time == second }
        cues.append(ScoreCue(time: second, score: score))
        cues.sort { $0.time < $1.time }
    }

    mutating func remove(_ cue: ScoreCue) {
        cues.removeAll { $0.id == cue.id }
    }

    func award(for rally: Rally) -> PointAward? {
        awards.first { $0.id == rally.id } ??
            awards.first { abs($0.time - pointTime(for: rally)) < 0.28 }
    }

    func isNonPoint(_ rally: Rally) -> Bool {
        nonPoints[rally.id] != nil || nonPoints.values.contains { abs($0 - pointTime(for: rally)) < 0.28 }
    }

    func isReviewed(_ rally: Rally) -> Bool { isNonPoint(rally) || award(for: rally) != nil }

    mutating func setWinner(_ winner: MatchSide, for rally: Rally, automatic: Bool) {
        if automatic && isNonPoint(rally) { return }
        setNonPoint(rally, ignored: false)
        if let old = award(for: rally) {
            if automatic && !old.automatic { return }
            awards.removeAll { $0.id == old.id }
        }
        awards.append(PointAward(id: rally.id, time: pointTime(for: rally), winner: winner, automatic: automatic))
    }

    mutating func removeAward(_ id: UUID) {
        awards.removeAll { $0.id == id }
    }

    mutating func setNonPoint(_ rally: Rally, ignored: Bool) {
        if ignored {
            if let award = award(for: rally) { removeAward(award.id) }
            nonPoints[rally.id] = pointTime(for: rally)
        } else {
            nonPoints = nonPoints.filter { $0.key != rally.id && abs($0.value - pointTime(for: rally)) >= 0.28 }
        }
    }

    mutating func applyInferred(_ points: [UUID: MatchSide], to rallies: [Rally]) {
        awards.removeAll { $0.automatic }
        for rally in rallies {
            if let winner = points[rally.id] { setWinner(winner, for: rally, automatic: true) }
        }
    }

    var allChanges: [ScoreCue] {
        if awards.isEmpty { return cues }
        let orderedPoints = awards.sorted { $0.time < $1.time }
        var points = orderedPoints[...]
        var changes = cues[...]
        var score = openingScore
        var result: [ScoreCue] = []
        while !points.isEmpty || !changes.isEmpty {
            let pointTime = points.first?.time ?? .infinity
            let changeTime = changes.first?.time ?? .infinity
            if pointTime <= changeTime, let point = points.popFirst() {
                switch point.winner {
                case .left: score.left += 1
                case .right: score.right += 1
                }
                result.append(ScoreCue(time: point.time, score: score))
            } else if let change = changes.popFirst() {
                score = change.score
                result.append(change)
            }
        }
        return result
    }

    private func pointTime(for rally: Rally) -> Double {
        max(rally.start, rally.end - 0.18)
    }

    /// Rebase source timestamps onto the exported movie and carry in the score at every cut.
    func timeline(for ranges: [CMTimeRange]) -> [ScoreCue] {
        var result: [ScoreCue] = []
        var outputStart = 0.0
        let changes = allChanges
        for range in ranges {
            let start = range.start.seconds
            let end = range.end.seconds
            let startCue = ScoreCue(time: outputStart, score: changes.last { $0.time <= start }?.score ?? openingScore)
            if result.last?.score != startCue.score { result.append(startCue) }
            for cue in changes where cue.time > start && cue.time < end {
                let rebased = ScoreCue(time: outputStart + cue.time - start, score: cue.score)
                if result.last?.time == rebased.time { result.removeLast() }
                if result.last?.score != rebased.score { result.append(rebased) }
            }
            outputStart += range.duration.seconds
        }
        return result
    }
}

enum ScoreboardRendering {
    static let artboard = CGSize(width: 276, height: 76)

    static func addOverlay(
        _ board: Scoreboard,
        ranges: [CMTimeRange],
        duration: CMTime,
        to composition: AVMutableVideoComposition
    ) {
        let size = composition.renderSize
        let overlay = CALayer()
        overlay.frame = CGRect(origin: .zero, size: size)
        let video = CALayer()
        video.frame = overlay.bounds
        overlay.addSublayer(video)

        let cues = board.timeline(for: ranges)
        let placement = board.position.rect(in: size)
        let frame = CGRect(x: placement.minX, y: size.height - placement.maxY,
                           width: placement.width, height: placement.height)
        let pixelScale = min(4, max(2, ceil(frame.width / artboard.width)))
        for (index, cue) in cues.enumerated() {
            let score = CALayer()
            score.frame = frame
            score.contents = image(left: board.leftName, right: board.rightName, score: cue.score, pixelScale: pixelScale)
            score.contentsScale = pixelScale
            if cues.count > 1 {
                score.opacity = 0
                let end = index + 1 < cues.count ? cues[index + 1].time : duration.seconds
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.beginTime = AVCoreAnimationBeginTimeAtZero + cue.time
                animation.duration = end - cue.time
                animation.fromValue = 1
                animation.toValue = 1
                animation.isRemovedOnCompletion = false
                score.add(animation, forKey: "score")
            }
            overlay.addSublayer(score)
        }

        composition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: video, in: overlay
        )
    }

    static func image(left: String, right: String, score: MatchScore, pixelScale: CGFloat = 2) -> CGImage? {
        let size = artboard
        let width = Int(ceil(size.width * pixelScale))
        let height = Int(ceil(size.height * pixelScale))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: pixelScale, y: pixelScale)
        context.textMatrix = .identity
        let panel = CGMutablePath()
        panel.addLines(between: [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: size.height),
            CGPoint(x: size.width - 9, y: size.height),
            CGPoint(x: size.width, y: size.height - 9),
            CGPoint(x: size.width, y: 0),
        ])
        panel.closeSubpath()
        context.addPath(panel)
        context.clip()

        let rowHeight = size.height / 2
        let scoreWidth: CGFloat = 65
        let scoreX = size.width - scoreWidth
        let nameFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 21, nil)
        let digitsFont = CTFontCreateWithName("Menlo-Bold" as CFString, 28, nil)
        let rows = [(left, score.left, score.right), (right, score.right, score.left)]
        for (index, (name, points, opponent)) in rows.enumerated() {
            let y = CGFloat(1 - index) * rowHeight
            let row = CGRect(x: 0, y: y, width: size.width, height: rowHeight)
            context.setFillColor(index == 0 ? color(26, 18, 43) : color(19, 15, 33))
            context.fill(row)

            // A compact color key distinguishes the two names without implying serve order.
            let marker = CGRect(x: 10, y: y + 9, width: 4, height: rowHeight - 18)
            context.setFillColor(index == 0 ? color(177, 112, 255) : color(255, 105, 165))
            context.fill(marker)

            let tile = CGRect(x: scoreX, y: y, width: scoreWidth, height: rowHeight)
            if points > opponent, let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [color(98, 42, 160), color(153, 39, 115)] as CFArray,
                locations: nil
            ) {
                context.saveGState()
                context.clip(to: tile)
                context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.minY),
                                           end: CGPoint(x: tile.maxX, y: tile.midY), options: [])
                context.restoreGState()
            } else {
                context.setFillColor(color(54, 38, 84))
                context.fill(tile)
            }

            draw(name, font: nameFont, in: CGRect(x: 24, y: y, width: scoreX - 35, height: rowHeight),
                 centered: false, context: context)
            draw(String(points), font: digitsFont, in: tile, centered: true, context: context)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.15))
        context.fill(CGRect(x: 0, y: rowHeight - 0.5, width: size.width, height: 1))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
        context.setLineWidth(1.5)
        context.addPath(panel)
        context.strokePath()
        return context.makeImage()
    }

    private static func draw(_ value: String, font: CTFont, in frame: CGRect, centered: Bool, context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(250, 247, 255),
        ]
        let raw = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        let glyph = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let line = CTLineCreateTruncatedLine(raw, Double(frame.width), .end, glyph) ?? raw
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let offset = centered ? max(0, (frame.width - textWidth) / 2) : 0
        context.saveGState()
        context.clip(to: frame)
        context.textPosition = CGPoint(x: frame.minX + offset, y: frame.minY + (frame.height - ascent + descent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
    }
}

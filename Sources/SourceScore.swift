import AVFoundation
import SwiftUI
import Vision

struct SourceScoreRegion: Codable, Equatable, Sendable {
    var rect: CGRect     // Top-left origin in the rotated, uncropped picture.
    var followsEnds: Bool?
    var readingTurns: Int?
    var first: MatchSide // Left digit, or top digit for a vertical scoreboard.
}

enum SourceScoreReader {
    struct Pair: Equatable { var first: Int; var second: Int }
    static func generator(_ url: URL, turns: Int, leveling: VideoLeveling = VideoLeveling()) async throws -> AVAssetImageGenerator {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        if turns == 0 && leveling.degrees == 0 { generator.appliesPreferredTrackTransform = true }
        else {
            let info = try await VideoInfo.load(url)
            generator.videoComposition = info.geometry.rotated(turns).leveled(leveling).geometry
                .composition(trackID: info.trackID, crop: .full, duration: info.duration)
        }
        generator.requestedTimeToleranceBefore = CMTime(value:1,timescale:30)
        generator.requestedTimeToleranceAfter = CMTime(value:1,timescale:30)
        return generator
    }

    static func preview(_ url: URL, turns: Int, at time: Double, maximumSize: CGSize = .zero,
                        leveling: VideoLeveling = VideoLeveling()) async throws -> CGImage {
        let g = try await generator(url, turns: turns, leveling: leveling)
        g.maximumSize = maximumSize
        return try await g.image(at:CMTime(seconds:time,preferredTimescale:600)).image
    }

    // A one-frame tolerance can return the same image for all three requests.
    static func adjacentFrames(_ url: URL, turns: Int, leveling: VideoLeveling, center: Double,
                               step: Double, duration: Double) async throws -> [CGImage] {
        let reader = try await generator(url, turns: turns, leveling: leveling)
        reader.maximumSize = CGSize(width: 256, height: 256)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        var frames: [CGImage] = []
        for offset in [-1.0, 0, 1] {
            try Task.checkCancellation()
            let seconds = max(0, min(duration - 1.0 / 60_000, center + offset * step))
            let instant = CMTime(seconds: seconds, preferredTimescale: 60_000)
            frames.append(try await reader.image(at: instant).image)
        }
        return frames
    }

    static func read(_ image: CGImage, rect: CGRect) throws -> Pair? {
        let pixels = rect.applying(CGAffineTransform(scaleX:CGFloat(image.width),y:CGFloat(image.height))).integral
        guard let crop = image.cropping(to:pixels) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage:crop).perform([request])
        var blocks: [(CGRect,[Int])] = []
        for item in request.results ?? [] {
            guard let text = item.topCandidates(1).first else { continue }
            let numbers = text.string.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if numbers.isEmpty { continue }
            let plain = text.string.trimmingCharacters(in:.whitespacesAndNewlines)
            let cleanPair = plain.range(of: #"^[0-9]{1,3}\s*[:：–-]\s*[0-9]{1,3}$"#, options:.regularExpression) != nil
            let onlyScores = plain.range(of: #"^[0-9\s:：–-]+$"#,options:.regularExpression) != nil
            guard onlyScores, text.confidence >= (cleanPair ? 0.50 : 0.65), numbers.allSatisfy({ (0...999).contains($0) }) else { return nil }
            blocks.append((item.boundingBox,numbers))
        }
        if blocks.count == 2 {
            let a = blocks[0].0, b = blocks[1].0
            if a.maxY < b.minY || b.maxY < a.minY { blocks.sort { $0.0.midY > $1.0.midY } }
            else { blocks.sort { $0.0.midX < $1.0.midX } }
        }
        let digits = blocks.flatMap { $0.1 }
        return digits.count == 2 ? Pair(first:digits[0],second:digits[1]) : nil
    }

    static func stable(_ values: [Pair]) -> Pair? {
        guard values.count >= 2, let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    static func winner(before: Pair?, after: Pair?, first: MatchSide) -> MatchSide? {
        guard let before, let after else { return nil }
        switch (after.first-before.first, after.second-before.second) {
        case (1,0): return first
        case (0,1): return first.opposite
        default: return nil
        }
    }

    static func scan(_ url: URL, board: Scoreboard, rallies: [Rally], duration: Double, ranges: [AnalysisRange] = [], only ids: Set<UUID>? = nil,
                     progress: @escaping @Sendable (Double) async -> Void) async throws -> [UUID:MatchSide] {
        guard let region = board.sourceRegion else { return [:] }
        let readingTurns = region.readingTurns ?? board.turns
        let generator = try await generator(url,turns:readingTurns)
        var readingRect = region.rect
        for _ in 0..<((readingTurns-board.turns+4)%4) {
            readingRect = CGRect(x:1-readingRect.maxY,y:readingRect.minX,width:readingRect.height,height:readingRect.width)
        }
        let ordered = rallies.filter { !$0.excludedAsDuplicate }.sorted { $0.start < $1.start }
        var result: [UUID:MatchSide] = [:]
        func sample(_ times: [Double], within scope: AnalysisRange) async throws -> Pair? {
            var pairs: [Pair] = []
            var seen = Set<Int64>()
            for time in times {
                try Task.checkCancellation()
                guard let frame = try? await generator.image(at:CMTime(seconds:time,preferredTimescale:600)),
                      frame.actualTime.seconds >= scope.start, frame.actualTime.seconds < scope.end,
                      seen.insert(CMTimeConvertScale(frame.actualTime,timescale:600,method:.default).value).inserted else { continue }
                if let pair = try read(frame.image,rect:readingRect) { pairs.append(pair) }
            }
            return stable(pairs)
        }
        for (i,r) in ordered.enumerated() {
            let scope = ranges.isEmpty ? AnalysisRange(start: 0, end: duration) :
                ranges.first { $0.start <= r.pointTime && r.pointTime < $0.end }
            if let scope, ids?.contains(r.id) != false, !board.isNonPoint(r),
               board.award(for:r)?.automatic != false || board.award(for:r)?.fromSourceScore == true {
                let start = max(scope.start, r.start)
                let last = min(scope.end - 0.05, i+1 < ordered.count ? ordered[i+1].start-0.08 : duration-0.05,
                               board.games.first(where: { $0.start > r.pointTime }) .map { $0.start-0.08 } ?? duration,
                               max(r.end,r.pointTime)+2.4)
                let preEnd = min(start+0.5,r.pointTime-0.10)
                let postStart = max(r.pointTime+0.12,start)
                if preEnd-start >= 0.14, last-postStart >= 0.2 {
                    let before = try await sample([start,(start+preEnd)/2,preEnd], within: scope)
                    let after = try await sample([max(postStart,last-0.65),max(postStart,last-0.28),last], within: scope)
                    var first = region.first
                    if region.followsEnds == true, board.kind == .team || board.format.pointTarget != nil {
                        let boardStartSwapped = board.firstGameLeftPlayer == .right
                        if board.swapsEnds(at: r.pointTime, score: MatchScore()) != boardStartSwapped {
                            first = first.opposite
                        }
                    } else if region.followsEnds == true, let before {
                        let index = max(0,board.games.prefix { $0.start <= r.pointTime }.count-1)
                        let deciding = index == 2*(board.format.winsRequired-1) && board.format.showsGames
                        if !index.isMultiple(of:2) { first = first.opposite }
                        if deciding && max(before.first,before.second) >= 5 { first = first.opposite }
                        if deciding, let after, max(before.first,before.second) < 5 && max(after.first,after.second) >= 5 {
                            continue // The graphics may change order on the scoring frame.
                        }
                    }
                    result[r.id] = winner(before:before,after:after,first:first)
                }
            }
            await progress(Double(i+1)/Double(ordered.count))
        }
        return result
    }
}

struct SourceScorePicker: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var frame: CGImage?
    @State private var rect = CGRect.zero
    @State private var first = MatchSide.left
    @State private var followsEnds = false
    @State private var time = 0.0
    @State private var error = ""
    @State private var zoom = 1.0
    @State private var center = CGPoint(x: 0.5, y: 0.5)
    @State private var moving = false
    @State private var panOrigin: CGPoint?

    private var viewport: CGRect {
        let side = 1 / zoom
        let x = min(1 - side, max(0, center.x - side / 2))
        let y = min(1 - side, max(0, center.y - side / 2))
        return CGRect(x: x, y: y, width: side, height: side)
    }

    var body: some View {
        let clock = model.frameSelectionClock
        return VStack(alignment:.leading,spacing:12) {
            Text("框选原片比分").font(.title2.bold())
            Text("只圈住双方的本局分数。数字太小时，可先放大画面。").foregroundStyle(.secondary)
            GeometryReader { proxy in
                if let frame {
                    let scale = min(proxy.size.width/CGFloat(frame.width),proxy.size.height/CGFloat(frame.height))
                    scoreFrame(frame, width: CGFloat(frame.width) * scale, height: CGFloat(frame.height) * scale)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if error.isEmpty { ProgressView() } else { Text(error) }
            }
            HStack(spacing: 8) {
                Label("放大画面", systemImage: "magnifyingglass")
                Slider(value: Binding(get: { zoom }, set: { value in
                    if zoom == 1 && value > 1 && !rect.isEmpty {
                        center = CGPoint(x: rect.midX, y: rect.midY)
                    }
                    zoom = value
                    if zoom == 1 { moving = false }
                }), in: 1...5, step: 0.25)
                .accessibilityLabel("画面放大倍数")
                .frame(width: 136)
                Text("\(Int(zoom * 100))%").monospacedDigit()
                Spacer(minLength: 6)
                if zoom > 1 {
                    Picker("拖动时", selection: $moving) {
                        Text("框比分").tag(false)
                        Text("移动画面").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            .controlSize(.small)
            if let clock {
                HStack {
                    Text(model.frameSelectionLabel).font(.caption)
                    Slider(value: $time, in: 0...max(0.001, clock.duration))
                        .accessibilityLabel("选择显示比分的画面")
                }
            }
            Picker(followsEnds ? "第一局开局左侧或上方数字属于" : "左侧或上方数字属于",selection:$first) {
                Text(model.scoreboard.leftName).tag(MatchSide.left)
                Text(model.scoreboard.rightName).tag(MatchSide.right)
            }
            Toggle("原记分牌随双方换边调整姓名顺序",isOn:$followsEnds)
            HStack { Spacer();Button("取消") { dismiss() };Button("使用这个区域") {
                model.configureSourceScore(SourceScoreRegion(rect:rect,followsEnds:followsEnds,readingTurns:model.scoreboard.turns,first:first));dismiss()
            }.buttonStyle(.borderedProminent).disabled(frame == nil || rect.width<0.01 || rect.height<0.01) }
        }.padding(20).frame(width:690,height:490)
        .onAppear { time=clock?.offset(at: model.position) ?? 0;rect=model.scoreboard.sourceRegion?.rect ?? .zero;first=model.scoreboard.sourceRegion?.first ?? .left;followsEnds=model.scoreboard.sourceRegion?.followsEnds ?? false }
        .task(id:time) {
            guard let url = model.source, let clock else { return }
            do {
                let result = try await PointDetector.calibrationFrame(url, at: clock.frameTime(at: time), turns: model.scoreboard.turns)
                try Task.checkCancellation();frame=result;error=""
            } catch { if !Task.isCancelled {frame=nil;self.error="这一帧无法显示，请拖动时间轴。"} }
        }
    }

    private func scoreFrame(_ frame: CGImage, width: CGFloat, height: CGFloat) -> some View {
        let scaledWidth = max(1, width * zoom)
        let scaledHeight = max(1, height * zoom)
        let origin = viewport.origin
        return ZStack(alignment: .topLeading) {
            Image(decorative: frame, scale: 1).resizable()
                .frame(width: scaledWidth, height: scaledHeight)
            Rectangle().strokeBorder(.yellow, lineWidth: 3).background(.yellow.opacity(0.12))
                .frame(width: rect.width * scaledWidth, height: rect.height * scaledHeight)
                .offset(x: rect.minX * scaledWidth, y: rect.minY * scaledHeight)
        }
        .offset(x: -origin.x * scaledWidth, y: -origin.y * scaledHeight)
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
            if moving {
                let start = panOrigin ?? CGPoint(x: viewport.midX, y: viewport.midY)
                panOrigin = start
                let half = 0.5 / zoom
                center = CGPoint(
                    x: min(1 - half, max(half, start.x - drag.translation.width / scaledWidth)),
                    y: min(1 - half, max(half, start.y - drag.translation.height / scaledHeight))
                )
            } else {
                func normalized(_ point: CGPoint) -> CGPoint {
                    CGPoint(x: min(1, max(0, origin.x + point.x / scaledWidth)),
                            y: min(1, max(0, origin.y + point.y / scaledHeight)))
                }
                let a = normalized(drag.startLocation), b = normalized(drag.location)
                rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            }
        }.onEnded { _ in panOrigin = nil })
    }
}

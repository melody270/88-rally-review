import AVFoundation
import Combine
import CoreText
import Foundation
import ImageIO
import QuartzCore
import Synchronization
import UniformTypeIdentifiers
import VideoToolbox

struct Rally: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var start: Double
    var end: Double
    let score: Double
    var impulseCount: Int
    var isHighlightCandidate = true
    var highlightReview: Bool?
    // Existing confirmed highlights are single stars. The optional upgrade
    // leaves manual 1–5 ratings and inclusion in the export independent.
    var doubleHighlight: Bool?
    var highlightStars: Int { highlightReview == true ? (doubleHighlight == true ? 2 : 1) : 0 }
    var starRating: Int?
    var labelColor: RallyLabelColor?
    var framing: CGRect?
    var included = true
    var lastImpact: Double?
    var timingEdited = false
    var visualEnd: Double?
    var detectedImpacts: [Double] = []
    var excludedAsDuplicate = false
    var serveFramesReviewed: Bool?
    var observedServeSide: MatchSide?
    var serverOverride: MatchSide?
    // Older projects omit the offset. A manual selection starts a turn by default.
    var serviceRunOffset: Int?
    var serviceRunRevision: Int?
    var suggestedLossStage: LossStage?
    var reviewSuggestion: RallyReviewSuggestion?
    var serveReceiveNote: ServeReceiveNote?
    var lossStage: LossStage?
    var boundariesConfirmed: Bool?
    var softAudioRecovery: Bool?
    var reactionStart: Double?
    var motionEnd: Double?
    var reconstruction: RallyExplanation?
    // Absent in older projects. All stored times remain in source seconds.
    var clipSpeed: ClipSpeed?
    var speed: ClipSpeed { clipSpeed ?? .normal }

    static let minimumLength = 0.15
    static let defaultReactionSeconds = 1.2
    static let reactionOptions = 0.0...3.0
    static let starRatings = 1...5
    var duration: Double { end - start }
    var endWithoutReaction: Double { max(start, min(end, reactionStart ?? end)) }
    var pointTime: Double {
        max(start, min(endWithoutReaction, visualEnd ?? motionEnd ?? lastImpact.map { $0 + 0.18 } ?? endWithoutReaction - 0.18))
    }
    // Never replace the normal replay with an uncertain event. Cover both
    // if tracking stops early or continues beyond the estimated point time.
    func finishPreview(awardTime: Double?) -> (range: AnalysisRange, cue: RallyFinishCue?) {
        let anchor = awardTime ?? reviewSuggestion?.ending?.time ?? reviewSuggestion?.finish
        let moment = anchor.flatMap { (start...end).contains($0) ? $0 : nil } ?? pointTime
        let upper = min(end, max(start + 3.2, moment + 1.6))
        let window = AnalysisRange(start: max(start, min(moment - 2.4, upper - 3.2)), end: upper)
        guard anchor == nil, reviewSuggestion?.restart == nil,
              let cue = reviewSuggestion?.cue, start <= cue.time, cue.time < end else { return (window, nil) }
        let extended = AnalysisRange(start: max(start, min(window.start, cue.time - 0.85)),
                                     end: min(end, max(window.end, cue.time + 1.15)))
        return (extended, cue)
    }

    // Reserve reading time for automatic cues, without forcing short clips to score near the start.
    var latestDefaultScoreTime: Double { end - min(1.5, max(0, duration / 2)) }

    var defaultScoreTime: Double {
        if let motionEnd { return min(latestDefaultScoreTime, scoreTime(withinClip: motionEnd + 0.06)) }
        let boundary = endWithoutReaction
        let finish = visualEnd.map { $0 + 0.06 } ?? lastImpact.map { $0 + 0.50 } ?? boundary - 0.20
        let tail = min(0.09, (boundary - start) / 3)
        return min(latestDefaultScoreTime, boundary - tail, max(start, finish))
    }
    func scoreTime(withinClip time: Double) -> Double {
        // Leave frames after the cue so an exported clip can show its own resulting score.
        let tail = min(0.09, max(0, duration / 3))
        return min(end - tail, max(start, time))
    }
    var visualVerified: Bool { visualEnd != nil }
    var hasVisualHighlightEvidence: Bool {
        isHighlightCandidate && (visualVerified || motionEnd != nil)
    }
    var isAutomatic: Bool { impulseCount > 0 || visualVerified || motionEnd != nil }
    var isBoundaryConfirmed: Bool { boundariesConfirmed == true }
    var keepsTimingOnAnalysis: Bool { timingEdited || isBoundaryConfirmed || !isAutomatic }

    func repeatsReviewedExchange(_ reviewed: Rally) -> Bool {
        guard reviewed.isBoundaryConfirmed else { return false }
        let overlap = min(endWithoutReaction, reviewed.end) - max(start, reviewed.start)
        let playLength = endWithoutReaction - start
        guard overlap > 0.45 else { return false }
        if abs(pointTime - reviewed.pointTime) <= 0.60,
           overlap >= min(playLength, reviewed.duration) * 0.65 { return true }
        guard !visualVerified else { return false }

        // The inferred ending can drift into a reaction or a pickup. Compare
        // the active part of the new cut with the interval the user reviewed.
        if overlap >= playLength * 0.72, pointTime <= reviewed.end + 0.95 { return true }
        guard overlap >= reviewed.duration * 0.75, pointTime <= reviewed.end + 2.0 else { return false }
        let sharedContacts = reviewed.detectedImpacts.count { time in
            reviewed.start <= time && time <= reviewed.end &&
                detectedImpacts.contains { abs($0 - time) <= 0.17 }
        }
        return sharedContacts >= (pointTime <= reviewed.end + 1.6 ? 2 : 3)
    }

    mutating func extendForReaction(to seconds: Double) {
        guard seconds.isFinite, seconds > end else { return }
        reactionStart = endWithoutReaction
        end = seconds
    }
}

enum RallyLabelColor: String, CaseIterable, Codable, Sendable {
    case yellow = "黄色"
    case blue = "蓝色"
    case green = "绿色"
    case purple = "紫色"
}

enum LossStage: String, CaseIterable, Codable, Sendable {
    case serve = "发球 ①"
    case receive = "接发 ②"
    case third = "发球后第三板 ③"
    case fourth = "接发后第四板 ④"
    case fifthOrLater = "第五板及以后"
    case unclear = "看不清拍次"
}

struct RallyReviewSuggestion: Equatable, Codable, Sendable {
    var exchange: AnalysisRange?
    var finish: Double?
    var winnerEnd: MatchSide?
    var lastCrossing: LossStage?
    var sourceWinner: MatchSide?
    var restart: Double?
    var fastPasses: Int?
    var deepReturn: Bool?
    var reactionStrength: Double?
    var shortRally: Bool?
    var ending: RallyEndingEvidence?
    var observedServer: MatchSide?
    var verifiedNet: Bool?
    var cue: RallyFinishCue?
}

// Kept separate from finish, which is used by score and reason inference.
// A nil kind means only the last exchange was visible.
struct RallyFinishCue: Equatable, Codable, Sendable {
    let time: Double
    let kind: RallyEndingEvidence.Kind?

    var label: String {
        switch kind {
        case .net: "看网前"
        case .long: "看出界"
        case .unreturned: "看落台"
        case nil: "看最后过网"
        }
    }
}

struct RallyEndingEvidence: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case net, long, unreturned
    }
    let kind: Kind
    let time: Double
    let hitter: MatchSide
    var strokes: Int?
    var server: MatchSide?
    // Relative to the physical final hitter, not the order of the scoreboard.
    var finalHand: ReviewStroke.CourtPosition?
    var priorHand: ReviewStroke.CourtPosition?

    var winner: MatchSide { kind == .unreturned ? hitter : hitter.opposite }
}

enum HighlightFocus: String, CaseIterable, Identifiable, Sendable {
    case exchange = "多拍相持"
    case fast = "快速攻防"
    case defense = "救球候选"

    var id: Self { self }

    func visualScore(_ suggestion: RallyReviewSuggestion) -> Double? {
        guard let exchange = suggestion.exchange else { return nil }
        switch self {
        case .exchange: return exchange.duration * 8
        case .fast:
            guard let passes = suggestion.fastPasses, passes >= 3 else { return nil }
            return Double(passes) * 7 + exchange.duration * 2
        case .defense:
            guard suggestion.deepReturn == true else { return nil }
            return exchange.duration * 6 + Double(suggestion.fastPasses ?? 0)
        }
    }

    func score(_ suggestion: RallyReviewSuggestion) -> Double? {
        visualScore(suggestion).map { $0 + min(1.5, max(0, suggestion.reactionStrength ?? 0)) }
    }
}

struct AnalysisRange: Identifiable, Equatable, Codable, Sendable {
    let start: Double
    let end: Double

    var id: Double { start }
    var duration: Double { end - start }

    static let minimumLength = 0.2

    static func parseTime(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), let last = parts.last,
              !last.isEmpty, last.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let seconds = Double(last), seconds.isFinite, parts.count == 1 || seconds < 60 else { return nil }
        var leading = 0.0
        for (index, part) in parts.dropLast().enumerated() {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Double(part),
                  value.isFinite, index == 0 || value < 60 else { return nil }
            leading = leading * 60 + value
        }
        let total = leading * 60 + seconds
        return total.isFinite ? total : nil
    }

    static func merged(_ ranges: [Self]) -> [Self] {
        var result: [Self] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, range.start <= last.end {
                result[result.count - 1] = Self(start: last.start, end: max(last.end, range.end))
            } else {
                result.append(range)
            }
        }
        return result
    }
}

struct RallyTrimLimits {
    let original: AnalysisRange
    let available: AnalysisRange
    var scoreTime: Double?

    // Limit the trim, never move a recorded point to make it fit the cut.
    func keepingScore(in range: AnalysisRange) -> AnalysisRange {
        guard let cue = scoreTime, original.start <= cue, cue < original.end else { return range }
        return AnalysisRange(start: min(range.start, cue), end: max(range.end, min(original.end, cue + 0.09)))
    }

    // Slider, frame stepping and restore share the same neighbor and score limits.
    func edgeRange(start: Bool) -> ClosedRange<Double> {
        if start { return available.start...moving(start: true, to: original.end).start }
        return moving(start: false, to: original.start).end...available.end
    }

    // Measure every update against the original track, even as the handles move.
    func dragging(start: Bool, translation: Double, width: Double, trackDuration: Double? = nil) -> AnalysisRange {
        guard width.isFinite, width > 0 else { return original }
        let edge = start ? original.start : original.end
        return moving(start: start, to: edge + translation * (trackDuration ?? original.duration) / width)
    }

    func moving(start: Bool, to time: Double) -> AnalysisRange {
        guard time.isFinite else { return original }
        let minimum = min(Rally.minimumLength, original.duration)
        if start {
            return keepingScore(in: AnalysisRange(start: max(available.start, min(time, original.end - minimum)), end: original.end))
        }
        return keepingScore(in: AnalysisRange(start: original.start, end: min(available.end, max(time, original.start + minimum))))
    }
}

struct VideoRangeClock {
    private struct Span {
        let source: AnalysisRange
        let start: Double
        var end: Double { start + source.duration }
    }

    private let spans: [Span]
    var duration: Double { spans.last?.end ?? 0 }
    var seams: [Double] { spans.dropFirst().map(\.start) }

    init?(_ ranges: [AnalysisRange]) {
        var result: [Span] = []
        for range in AnalysisRange.merged(ranges.filter { $0.end > $0.start }) {
            result.append(Span(source: range, start: result.last?.end ?? 0))
        }
        guard !result.isEmpty else { return nil }
        spans = result
    }

    func offset(at time: Double) -> Double {
        let index = spans.firstIndex(atOrAfter: time, by: \.source.end)
        guard index < spans.endIndex else { return duration }
        let span = spans[index]
        return span.start + max(0, time - span.source.start)
    }

    func contains(_ time: Double) -> Bool {
        let index = spans.firstIndex(atOrAfter: time, by: \.source.end)
        return index < spans.endIndex && time >= spans[index].source.start
    }

    func window(_ visible: AnalysisRange, keeping time: Double, at previousOffset: Double) -> AnalysisRange {
        let shift = offset(at: time) - previousOffset
        return AnalysisRange(start: visible.start + shift, end: visible.end + shift)
    }

    func frameTime(at offset: Double) -> Double {
        let time = sourceTime(at: offset)
        let index = min(spans.endIndex - 1, spans.firstIndex(atOrAfter: time, by: \.source.end))
        let span = spans[index].source
        return min(time, max(span.start, span.end - 0.05))
    }

    func sourceTime(at offset: Double, preferPreviousEnd: Bool = false) -> Double {
        let offset = min(duration, max(0, offset))
        var index = spans.firstIndex(atOrAfter: offset, by: \.end)
        if !preferPreviousEnd, index + 1 < spans.endIndex, spans[index].end == offset {
            index += 1
        }
        let span = spans[min(index, spans.endIndex - 1)]
        return min(span.source.end, span.source.start + offset - span.start)
    }
}

struct FrameZoom {
    private(set) var scale = 1.0
    private(set) var center = CGPoint(x: 0.5, y: 0.5)

    var viewport: CGRect {
        let side = 1 / scale
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    func sourcePoint(_ point: CGPoint, in display: CGSize) -> CGPoint {
        let visible = viewport
        return CGPoint(x: min(1, max(0, visible.minX + point.x / max(1, display.width) / scale)),
                       y: min(1, max(0, visible.minY + point.y / max(1, display.height) / scale)))
    }

    mutating func setScale(_ requested: Double, around point: CGPoint? = nil) {
        scale = min(6, max(1, requested))
        moveCenter(to: point ?? center)
    }

    mutating func moveCenter(to point: CGPoint) {
        let inset = 0.5 / scale
        center = CGPoint(x: min(1 - inset, max(inset, point.x)), y: min(1 - inset, max(inset, point.y)))
    }
}

@MainActor
final class ServeStudyPlayback: ObservableObject {
    @Published private(set) var players: [UUID: AVPlayer] = [:]
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var failure: String?
    private var clips: [ClipCropDraft] = []
    private var timer: Task<Void, Never>?

    var duration: Double { clips.map(\.range.duration).max() ?? 0 }

    func prepare(_ selection: [ClipCropDraft]) async {
        pause()
        failure = nil
        players = [:]
        position = 0
        clips = []
        guard let first = selection.first else { return }
        do {
            let info = try await VideoInfo.load(first.source)
            let asset = AVURLAsset(url: first.source)
            var prepared: [UUID: AVPlayer] = [:]
            for clip in selection {
                try Task.checkCancellation()
                let item = AVPlayerItem(asset: asset)
                if clip.turns != 0 || !clip.crop.isFullFrame || clip.leveling.degrees != 0 {
                    item.videoComposition = info.geometry.rotated(clip.turns).leveled(clip.leveling).geometry
                        .composition(trackID: info.trackID, crop: clip.crop, duration: info.duration)
                }
                item.forwardPlaybackEndTime = time(clip.range.end)
                let player = AVPlayer(playerItem: item)
                player.automaticallyWaitsToMinimizeStalling = false
                player.isMuted = selection.count > 1
                let positioned = await player.seek(to: time(clip.range.start), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                guard positioned else { throw MediaError.cannotTrackVideo }
                prepared[clip.id] = player
            }
            clips = selection
            players = prepared
        } catch {
            if !Task.isCancelled { failure = "部分样本无法播放。可以改选其他回合。" }
        }
    }

    func seek(to seconds: Double) {
        pause()
        position = min(duration, max(0, seconds))
        for clip in clips {
            let lastFrame = max(0, clip.range.duration - 1 / 120.0)
            players[clip.id]?.seek(to: time(clip.range.start + min(position, lastFrame)),
                                   toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func play(speed: Float) {
        guard !players.isEmpty, ServeStudySettings.speeds.contains(speed) else { return }
        pause()
        let end = duration
        if position >= end - 0.015 { seek(to: 0) }
        let from = position
        let clock = CMClockGetHostTimeClock()
        let start = CMClockGetTime(clock) + time(0.12)
        for clip in clips where from < clip.range.duration {
            players[clip.id]?.setRate(speed, time: time(clip.range.start + from), atHostTime: start)
        }
        isPlaying = true
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self else { return }
                let elapsed = max(0, (CMClockGetTime(clock) - start).seconds)
                self.position = min(end, from + elapsed * Double(speed))
                if self.position >= end {
                    self.pause()
                    return
                }
            }
        }
    }

    func pause() {
        timer?.cancel()
        timer = nil
        for player in players.values { player.pause() }
        isPlaying = false
    }

    private func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
}

// One report per analysis job, including its overlapping scans and short rechecks.
// A window wholly inside a damaged GOP may be empty, but a wholly unreadable
// recording must never replace the user's previous analysis with empty results.
final class AnalysisVideoReport: Sendable {
    @TaskLocal static var current: AnalysisVideoReport?
    private struct State {
        var decoded = false
        var gaps: [AnalysisRange] = []
    }
    private let state = Mutex(State())

    static func job(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            await $current.withValue(AnalysisVideoReport(), operation: work)
        }
    }

    fileprivate func receivedVideo() { state.withLock { $0.decoded = true } }
    fileprivate func record(_ gap: AnalysisRange) { state.withLock { $0.gaps.append(gap) } }
    var gaps: [AnalysisRange] { AnalysisRange.merged(state.withLock { $0.gaps }) }

    func checkReadable() throws {
        if state.withLock({ !$0.decoded && !$0.gaps.isEmpty }) {
            throw MediaError.unreadableSelection
        }
    }

    var notice: String {
        let ranges = gaps
        guard !ranges.isEmpty else { return "" }
        func stamp(_ time: Double) -> String {
            let ticks = Int((time * 10).rounded())
            return String(format: "%02d:%02d.%d", ticks / 600, ticks / 10 % 60, ticks % 10)
        }
        let times = ranges.prefix(3).map { stamp($0.start) + "–" + stamp($0.end) }.joined(separator: "、")
        let more = ranges.count > 3 ? " 等共 \(ranges.count) 处" : ""
        return "原片 \(times)\(more) 画面解码不完整，请核对附近回合。"
    }
}

// A live recording may have broken video references across a stream restart.
// Only ask for compressed sync samples after an actual decode failure. Never
// advance the source clock by an assumed frame rate, or retime recovered frames.
final class AnalysisVideoReader {
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let pixelFormat: OSType
    private let end: CMTime
    private var cursor: CMTime
    private var input: (AVAssetReader, AVAssetReaderTrackOutput)?
    private var receivedVideo = false
    private(set) var discontinuity = false
    private var gapStart: CMTime?
    private var retries = 0

    init(_ asset: AVURLAsset, track: AVAssetTrack, start: Double, end: Double,
         pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
        self.asset = asset
        self.track = track
        self.pixelFormat = pixelFormat
        cursor = CMTime(seconds: start, preferredTimescale: 60_000)
        self.end = CMTime(seconds: end, preferredTimescale: 60_000)
    }

    deinit { input?.0.cancelReading() }

    private func open(compressed: Bool) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: cursor, end: end)
        let settings: [String: Any]? = compressed ? nil : [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.cannotTrackVideo }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.cannotTrackVideo }
        return (reader, output)
    }

    private func nextSync() throws -> CMTime? {
        let (reader, output) = try open(compressed: true)
        defer { if reader.status == .reading { reader.cancelReading() } }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let pts = sample.presentationTimeStamp
            guard pts.isNumeric, pts > cursor, pts < end, sample.totalSampleSize > 0 else { continue }
            let flags = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                         as? [[String: Any]])?.first
            guard flags?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true,
                  flags?[kCMSampleAttachmentKey_DoNotDisplay as String] as? Bool != true else { continue }
            // Round up so a conversion to the reader clock cannot seek back into the failed GOP.
            let next = CMTimeConvertScale(pts, timescale: 60_000, method: .roundTowardPositiveInfinity)
            if next > cursor && next < end { return next }
        }
        guard reader.status == .completed else { throw reader.error ?? MediaError.cannotTrackVideo }
        return nil
    }

    private func finishGap(at time: CMTime) {
        if let gapStart, gapStart < time {
            AnalysisVideoReport.current?.record(AnalysisRange(start: gapStart.seconds, end: time.seconds))
        }
        gapStart = nil
    }

    func next() throws -> CMSampleBuffer? {
        discontinuity = false
        while cursor < end {
            try Task.checkCancellation()
            if input == nil { input = try open(compressed: false) }
            guard let (reader, output) = input else { throw MediaError.cannotTrackVideo }
            if let frame = output.copyNextSampleBuffer() {
                let pts = frame.presentationTimeStamp
                guard pts.isNumeric, pts < end, frame.imageBuffer != nil else { continue }
                if !receivedVideo {
                    AnalysisVideoReport.current?.receivedVideo()
                    receivedVideo = true
                }
                discontinuity = gapStart != nil
                finishGap(at: pts)
                retries = 0
                cursor = max(cursor, pts)
                return frame
            }
            try Task.checkCancellation()
            if reader.status == .completed { break }
            let failure = reader.error ?? MediaError.cannotTrackVideo
            guard reader.status == .failed, let failureCode = (failure as? AVError)?.code,
                  failureCode == .decodeFailed, retries < 12 else { throw failure }
            input = nil
            if gapStart == nil { gapStart = cursor }
            guard let sync = try nextSync() else {
                if !receivedVideo && AnalysisVideoReport.current == nil { throw failure }
                break
            }
            retries += 1
            cursor = sync
        }
        finishGap(at: end)
        cursor = end
        return nil
    }
}

enum MediaError: LocalizedError {
    case unreadableSelection
    case noVideo, noAudio, cannotReadAudio, cannotTrackVideo, cannotExport, noSelection, unsupportedServeView, unsupportedHighlightView

    var errorDescription: String? {
        switch self {
        case .noVideo: "没有读到可用的视频轨道。请试试其他 MP4 或 MOV 文件。"
        case .unsupportedServeView: "「画面找发球」需要固定横拍侧视角，并将球台两端的选手都拍进去。请核对球台标记。"
        case .unsupportedHighlightView: "快速找精彩需要拍到球台两端的选手。请核对球台四角和球网方向。"
        case .noAudio: "这段录像没有音轨。仍然可以播放视频并手动添加片段。"
        case .cannotReadAudio: "无法读取录像的音轨。可以尝试其他文件或手动添加片段。"
        case .cannotTrackVideo: "无法读取这段录像的画面用于判分。"
        case .unreadableSelection: "所选时段没有可解码的画面。请调整分析范围，原回合和记分已保留。"
        case .cannotExport: "无法导出这段视频。请检查视频格式和可用磁盘空间。"
        case .noSelection: "请先勾选要导出的片段。"
        }
    }
}

enum CropAspect: String, CaseIterable, Codable, Sendable {
    case original = "原比例"
    case free = "自由"
    case landscape = "16:9"
    case fourThree = "4:3"
    case portrait = "9:16"
    case square = "1:1"

    fileprivate var fixedSize: CGSize? {
        switch self {
        case .original, .free: nil
        case .landscape: CGSize(width: 16, height: 9)
        case .fourThree: CGSize(width: 4, height: 3)
        case .portrait: CGSize(width: 9, height: 16)
        case .square: CGSize(width: 1, height: 1)
        }
    }

    func ratio(in source: CGSize) -> CGFloat? {
        if self == .original { return source.width / source.height }
        return fixedSize.map { $0.width / $0.height }
    }
}

struct FrameCrop: Equatable, Codable, Sendable {
    let rect: CGRect   // Normalized coordinates, measured from the top left of the upright image.
    let aspect: CropAspect

    static let fullRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let full = Self(rect: fullRect, aspect: .original)
    var isFullFrame: Bool { rect == Self.fullRect }

    static func valid(_ rect: CGRect) -> Bool {
        rect.width > 0 && rect.height > 0 && rect.minX >= 0 && rect.minY >= 0 &&
            rect.maxX <= 1.000001 && rect.maxY <= 1.000001
    }

    func preservingScore(_ region: SourceScoreRegion?) -> Self {
        if let region, !rect.contains(region.rect) { return .full }
        return self
    }

    func framed(_ framing: CGRect?, preserving region: SourceScoreRegion?) -> Self {
        let base = preservingScore(region)
        guard let framing, Self.valid(framing) else { return base }
        let ratio = base.rect.width / base.rect.height
        let width = min(framing.width, framing.height * ratio)
        let height = width / ratio
        let box = CGRect(x: min(1 - width, max(0, framing.midX - width / 2)),
                         y: min(1 - height, max(0, framing.midY - height / 2)), width: width, height: height)
        if let region, !box.contains(region.rect) { return base }
        return Self(rect: box, aspect: base.aspect)
    }

    func changingAspect(to aspect: CropAspect, in source: CGSize) -> Self {
        guard let ratio = aspect.ratio(in: source) else { return Self(rect: rect, aspect: .free) }
        let normalizedRatio = ratio * source.height / source.width
        let width = min(1, normalizedRatio)
        let height = min(1, 1 / normalizedRatio)
        let x = min(max(0, rect.midX - width / 2), 1 - width)
        let y = min(max(0, rect.midY - height / 2), 1 - height)
        return Self(rect: CGRect(x: x, y: y, width: width, height: height), aspect: aspect)
    }
}

struct FramingSpan {
    let range: CMTimeRange
    let crop: FrameCrop
}

struct VideoLeveling: Equatable, Sendable {
    static let limit = 15.0
    var degrees = 0.0
    var sourceScore: SourceScoreRegion?

    static func bounded(_ angle: Double) -> Double {
        angle.isFinite ? min(limit, max(-limit, angle)) : 0
    }
}

struct VideoGeometry: Sendable {
    let naturalSize: CGSize
    let orientation: CGAffineTransform
    let frameRate: Float
    var canvasSize: CGSize? = nil

    func rotated(_ turns: Int) -> Self {
        guard turns != 0 else { return self }
        let transforms = [CGAffineTransform.identity, CGAffineTransform(a:0,b:1,c:-1,d:0,tx:0,ty:0),
                          CGAffineTransform(a:-1,b:0,c:0,d:-1,tx:0,ty:0), CGAffineTransform(a:0,b:-1,c:1,d:0,tx:0,ty:0)]
        var t = orientation.concatenating(transforms[turns])
        let bounds = CGRect(origin:.zero,size:naturalSize).applying(t).standardized
        t.tx -= bounds.minX; t.ty -= bounds.minY
        return Self(naturalSize:naturalSize,orientation:t,frameRate:frameRate)
    }

    var uprightBounds: CGRect {
        if let canvasSize { return CGRect(origin: .zero, size: canvasSize) }
        return CGRect(origin: .zero, size: naturalSize).applying(orientation).standardized
    }

    func leveled(_ leveling: VideoLeveling) -> (geometry: Self, sourceScore: SourceScoreRegion?) {
        let degrees = VideoLeveling.bounded(leveling.degrees)
        let bounds = uprightBounds
        guard degrees != 0, bounds.width > 0, bounds.height > 0 else { return (self, leveling.sourceScore) }
        let width = bounds.width, height = bounds.height
        let radians = degrees * .pi / 180
        let rotation = CGAffineTransform(rotationAngle: radians)
        let c = abs(cos(radians)), s = abs(sin(radians))
        // Enlarge around the frame center just enough to cover the corners.
        var scale = max(c + s * height / width, c + s * width / height)
        let centered = CGAffineTransform(translationX: -width / 2, y: -height / 2).concatenating(rotation)
        var region = leveling.sourceScore
        let scoreBounds = region?.rect
            .applying(CGAffineTransform(scaleX: width, y: height))
            .applying(centered)
        if let scoreBounds {
            // A score near an edge takes precedence over filling the corners.
            let x = max(abs(scoreBounds.minX), abs(scoreBounds.maxX))
            let y = max(abs(scoreBounds.minY), abs(scoreBounds.maxY))
            scale = min(scale, width / 2 / x, height / 2 / y)
            let translated = scoreBounds.applying(CGAffineTransform(scaleX: scale, y: scale))
                .offsetBy(dx: width / 2, dy: height / 2)
            region?.rect = translated.applying(CGAffineTransform(scaleX: 1 / width, y: 1 / height))
                .intersection(FrameCrop.fullRect)
        }
        let transform = orientation
            .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .concatenating(centered)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: width / 2, y: height / 2))
        return (Self(naturalSize: naturalSize, orientation: transform, frameRate: frameRate,
                     canvasSize: bounds.size), region)
    }

    func renderSize(for crop: FrameCrop) -> CGSize {
        let size = uprightBounds.size
        let width = size.width * crop.rect.width
        let height = size.height * crop.rect.height
        if let ratio = crop.aspect.fixedSize {
            // Each dimension must be even for the video encoder. Use the same
            // integer multiplier for both so locked proportions stay exact.
            let steps = floor(min(width / ratio.width, height / ratio.height) / 2 + 0.000001)
            if steps >= 1 { return CGSize(width: ratio.width * 2 * steps, height: ratio.height * 2 * steps) }
        }
        if crop.isFullFrame {
            return CGSize(width: ceil(size.width / 2) * 2, height: ceil(size.height / 2) * 2)
        }
        return CGSize(width: max(2, floor(width / 2 + 0.000001) * 2),
                      height: max(2, floor(height / 2 + 0.000001) * 2))
    }

    func composition(trackID: CMPersistentTrackID, crop: FrameCrop, duration: CMTime) -> AVMutableVideoComposition {
        let bounds = uprightBounds
        var transform = orientation
        transform.tx -= bounds.minX + crop.rect.minX * bounds.width
        transform.ty -= bounds.minY + crop.rect.minY * bounds.height

        let layer = AVMutableVideoCompositionLayerInstruction()
        layer.trackID = trackID
        layer.setTransform(transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]

        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize(for: crop)
        let fps = frameRate.isFinite && frameRate > 0 ? min(120, Double(frameRate)) : 30
        composition.frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 60_000)
        composition.instructions = [instruction]
        return composition
    }

    func composition(trackID: CMPersistentTrackID, renderSize: CGSize, spans: [FramingSpan]) -> AVMutableVideoComposition {
        let bounds = uprightBounds
        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize
        let fps = frameRate.isFinite && frameRate > 0 ? min(120, Double(frameRate)) : 30
        composition.frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 60_000)
        composition.instructions = spans.map { span in
            let box = span.crop.rect
            let width = box.width * bounds.width, height = box.height * bounds.height
            let scale = max(renderSize.width / width, renderSize.height / height)
            var transform = orientation
            transform.tx -= bounds.minX + box.minX * bounds.width
            transform.ty -= bounds.minY + box.minY * bounds.height
            transform = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            transform.tx += (renderSize.width - width * scale) / 2
            transform.ty += (renderSize.height - height * scale) / 2

            let layer = AVMutableVideoCompositionLayerInstruction()
            layer.trackID = trackID
            layer.setTransform(transform, at: span.range.start)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = span.range
            instruction.layerInstructions = [layer]
            return instruction
        }
        return composition
    }
}

struct VideoInfo: Sendable {
    let duration: CMTime
    let trackID: CMPersistentTrackID
    let geometry: VideoGeometry

    static func recordingDate(_ url: URL) async -> Date? {
        let asset = AVURLAsset(url: url)
        if let creation = try? await asset.load(.creationDate),
           let date = try? await creation.load(.dateValue) { return date }
        return try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    static func load(_ url: URL) async throws -> Self {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds > 0,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideo
        }
        let (size, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let geometry = VideoGeometry(naturalSize: size, orientation: transform, frameRate: rate)
        let upright = geometry.uprightBounds.size
        guard upright.width.isFinite, upright.height.isFinite,
              upright.width > 0, upright.height > 0 else { throw MediaError.noVideo }
        return Self(duration: duration, trackID: track.trackID, geometry: geometry)
    }
}

func videoDuration(_ url: URL) async throws -> Double {
    try await VideoInfo.load(url).duration.seconds
}

func analysisScopes(duration: Double, ranges: [AnalysisRange], gameStarts: [Double]) -> [AnalysisRange] {
    let ranges = ranges.isEmpty ? [AnalysisRange(start: 0, end: duration)] : AnalysisRange.merged(ranges)
    return ranges.flatMap { range in
        let cuts = [range.start] + gameStarts.filter { range.start < $0 && $0 < range.end } + [range.end]
        return zip(cuts, cuts.dropFirst()).map { AnalysisRange(start: $0, end: $1) }
    }
}

enum RallyDetector {
    static let sampleRate = 16_000.0
    static let windowSamples = 128
    static let windowSeconds = Double(windowSamples) / sampleRate
    static let defaultRallyGap = 1.7
    static let rallyGaps = 1.0...3.0

    struct AudioEvidence: Sendable {
        var rallies: [Rally] = []
        var impacts: [Double] = []
        var softImpacts: [Double] = []
        var levels: [AudioLevel] = []
    }

    struct AudioLevel: Sendable {
        let time: Double
        let decibels: Float
    }

    static func analyze(
        _ url: URL,
        duration: Double,
        sensitivity: Double,
        ranges: [AnalysisRange] = [],
        rallyGap: Double = defaultRallyGap,
        gameStarts: [Double] = [],
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Rally] {
        try await analyzeEvidence(url, duration: duration, sensitivity: sensitivity, ranges: ranges,
                                  rallyGap: rallyGap, gameStarts: gameStarts, progress: progress).rallies
    }

    static func analyzeEvidence(
        _ url: URL,
        duration: Double,
        sensitivity: Double,
        ranges: [AnalysisRange] = [],
        rallyGap: Double = defaultRallyGap,
        gameStarts: [Double] = [],
        capturesReactions: Bool = false,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> AudioEvidence {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw MediaError.noAudio
        }
        let scopes = analysisScopes(duration: duration, ranges: ranges, gameStarts: gameStarts)
        let total = scopes.reduce(0) { $0 + $1.duration }
        var elapsed = 0.0
        var result = AudioEvidence()
        for scope in scopes {
            try Task.checkCancellation()
            let before = elapsed
            let local = try await scan(asset, track: track, scope: scope,
                                       sensitivity: sensitivity, rallyGap: rallyGap, capturesReactions: capturesReactions) { fraction in
                await progress((before + fraction * scope.duration) / total)
            }
            result.rallies += local.rallies
            result.impacts += local.impacts
            result.softImpacts += local.softImpacts
            result.levels += local.levels
            elapsed += scope.duration
            await progress(min(1, elapsed / total))
        }
        return result
    }

    // Use the source sample clock. Converting per AVAssetReader packet changes
    // rounding with packet size, which can shift an impact to another 8 ms bin.
    struct AnalysisPCM {
        let rate: Double
        private let step: Double
        private let radius: Int
        private let kernel: [[Float]]
        private var samples: [Int16] = []
        private var base = 0
        private var emitted = 0

        init(rate: Double) {
            self.rate = rate
            step = rate / RallyDetector.sampleRate
            let half = rate == RallyDetector.sampleRate ? 0 : Int(ceil(8 * max(1, step)))
            radius = half
            let cutoff = 0.94 / max(1, step)
            // A windowed sinc removes frequencies above the analysis bandwidth.
            // The phase depends on the absolute output index, never packet size.
            kernel = half == 0 ? [] : (0...160).map { phase in
                let fraction = Double(phase) / 160
                let taps = (-half...half).map { i -> Float in
                    let x = Double(i) - fraction
                    guard abs(x) < Double(half) else { return 0 }
                    let a = Double.pi * x
                    let sinc = a == 0 ? cutoff : sin(cutoff * a) / a
                    return Float(sinc * (0.5 + 0.5 * cos(a / Double(half))))
                }
                let sum = taps.reduce(0, +)
                return taps.map { $0 / sum }
            }
        }

        mutating func read(_ packet: ArraySlice<Int16>, at offset: Int, through limit: Int,
                           final: Bool = false, output: (Float) -> Void) {
            // Do not allocate the entire silence of a long recording gap.
            let until = min(offset, limit)
            while until - (base + samples.count) > 8192 {
                let at = base + samples.count
                read(ArraySlice(repeating: 0, count: 8192), at: at, through: limit, output: output)
            }
            let cursor = base + samples.count
            if until > cursor {
                samples.append(contentsOf: repeatElement(0, count: until - cursor))
            }
            let skip = min(packet.count, max(0, cursor - offset))
            samples.append(contentsOf: packet.dropFirst(skip).prefix(max(0, limit - offset - skip)))
            let end = base + samples.count
            // End padding supplies filter taps only, never extends the selection.
            if final { samples.append(contentsOf: repeatElement(0, count: radius)) }
            while true {
                let position = Double(emitted) * step
                let center = Int(position)
                guard center < end, center + radius < base + samples.count else { break }
                if radius == 0 {
                    output(Float(samples[center - base]) / 32_768)
                } else {
                    let weights = kernel[Int(((position - Double(center)) * 160).rounded())]
                    let first = center - radius - base
                    var value: Float = 0
                    for k in max(0, -first)..<weights.count {
                        value += Float(samples[first + k]) * weights[k]
                    }
                    output(value / 32_768)
                }
                emitted += 1
            }
            let consumed = min(samples.count, max(0, Int(Double(emitted) * step) - radius - base))
            samples.removeFirst(consumed)
            base += consumed
        }
    }

    /// Read only the requested source interval and keep a small energy envelope in memory.
    private static func scan(
        _ asset: AVURLAsset,
        track: AVAssetTrack,
        scope: AnalysisRange,
        sensitivity: Double,
        rallyGap: Double,
        capturesReactions: Bool,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> AudioEvidence {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: scope.start, preferredTimescale: 60_000),
            end: CMTime(seconds: scope.end, preferredTimescale: 60_000)
        )
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { throw MediaError.cannotReadAudio }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.cannotReadAudio }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var envelope: [Float] = []
        var scratch: [Int16] = []
        var sampleIndex = 0
        var sum: Float = 0
        var previous: Float = 0
        var high: Float = 0
        var lastReport = -1.0
        var pcm: AnalysisPCM?
        var sourceIndex = 0
        func measure(_ value: Float) {
            high = 0.70 * (high + value - previous)
            previous = value
            sum += high * high
            sampleIndex += 1
            if sampleIndex.isMultiple(of: windowSamples) {
                envelope.append(10 * log10(max(1e-12, sum / Float(windowSamples))))
                sum = 0
            }
        }

        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = buffer.dataBuffer else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Int16>.size
            guard count > 0 else { continue }
            if scratch.count < count { scratch = Array(repeating: 0, count: count) }
            let status = scratch.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 2,
                                           destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw MediaError.cannotReadAudio }
            guard let rate = buffer.formatDescription?.audioStreamBasicDescription?.mSampleRate,
                  rate.isFinite, (1_000...768_000).contains(rate) else { throw MediaError.cannotReadAudio }
            if pcm == nil { pcm = AnalysisPCM(rate: rate) }
            guard pcm?.rate == rate else { throw MediaError.cannotReadAudio }
            let timestamp = buffer.presentationTimeStamp.seconds - scope.start
            let offset = timestamp.isFinite ? Int((timestamp * rate).rounded()) : sourceIndex
            sourceIndex = offset + count
            pcm?.read(scratch.prefix(count), at: offset, through: Int(ceil(scope.duration * rate)), output: measure)
            let fraction = min(0.96, Double(sampleIndex) / sampleRate / scope.duration * 0.96)
            if fraction - lastReport >= 0.025 {
                await progress(fraction)
                lastReport = fraction
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? MediaError.cannotReadAudio }
        if let rate = pcm?.rate {
            pcm?.read([], at: sourceIndex, through: Int(ceil(scope.duration * rate)), final: true, output: measure)
        }
        let evidence = candidateEvidence(envelope, duration: scope.duration, sensitivity: sensitivity, rallyGap: rallyGap)
        let rallies = evidence.rallies.map { candidate in
            var rally = candidate
            rally.start += scope.start
            rally.end = min(scope.end, rally.end + scope.start)
            rally.lastImpact = rally.lastImpact.map { $0 + scope.start }
            rally.detectedImpacts = rally.detectedImpacts.map { $0 + scope.start }
            return rally
        }
        let bin = 20
        let levels: [AudioLevel] = capturesReactions ? stride(from: 0, to: max(0, envelope.count - bin + 1), by: bin).map { index in
            let mean = envelope[index..<(index + bin)].reduce(0, +) / Float(bin)
            return AudioLevel(time: scope.start + (Double(index) + Double(bin) / 2) * windowSeconds, decibels: mean)
        } : []
        return AudioEvidence(rallies: rallies, impacts: evidence.impacts.map { $0 + scope.start },
                             softImpacts: evidence.softImpacts.map { $0 + scope.start }, levels: levels)
    }

    static func candidates(_ envelope: [Float], duration: Double, sensitivity: Double,
                           rallyGap: Double = defaultRallyGap) -> [Rally] {
        candidateEvidence(envelope, duration: duration, sensitivity: sensitivity, rallyGap: rallyGap).rallies
    }

    private static func candidateEvidence(_ envelope: [Float], duration: Double, sensitivity: Double,
                                          rallyGap: Double) -> AudioEvidence {
        guard envelope.count > 5 else { return AudioEvidence() }
        let sensitivity = min(1, max(0, sensitivity))
        let gap = min(rallyGaps.upperBound, max(rallyGaps.lowerBound, rallyGap))
        let blockSize = 250
        let baseline: [Float] = stride(from: 0, to: envelope.count, by: blockSize).map { start in
            let block = envelope[start..<min(start + blockSize, envelope.count)].sorted()
            return block[block.count / 2]
        }
        typealias Impulse = (time: Double, strength: Float, level: Float)
        var impulses: [Impulse] = []
        var soft: [Impulse] = []
        let requiredRise = Float(13 - sensitivity * 7)
        let minimumLevel = Float(-50 - sensitivity * 13)
        func appendPeak(_ peak: Impulse, to series: inout [Impulse]) {
            if let last = series.last, peak.time - last.time < 0.12 {
                if peak.strength > last.strength { series[series.count - 1] = peak }
            } else {
                series.append(peak)
            }
        }
        for index in 3..<(envelope.count - 2) {
            let level = envelope[index]
            let background = baseline[index / blockSize]
            let recent = min(envelope[index - 2], envelope[index - 3])
            let strength = level - background
            guard level >= minimumLevel - 9.5,
                  strength >= requiredRise - 2.2,
                  level - recent >= requiredRise - 4.2,
                  level >= envelope[index - 1],
                  level > envelope[index + 1],
                  level >= envelope[index + 2] else { continue }
            let time = (Double(index) + 0.5) * windowSeconds
            let peak = (time, strength, level)
            appendPeak(peak, to: &soft)
            if level >= minimumLevel, strength >= requiredRise, level - recent >= requiredRise - 2 {
                appendPeak(peak, to: &impulses)
            }
        }

        var groups: [[Impulse]] = []
        var current: [Impulse] = []
        for impulse in impulses {
            if let last = current.last, impulse.time - last.time > gap {
                groups.append(current)
                current = []
            }
            current.append(impulse)
        }
        if !current.isEmpty { groups.append(current) }
        let minimumImpulses = sensitivity >= 0.72 ? 2 : 3
        let exchanges = groups.compactMap { group -> [Impulse]? in
            guard let first = group.first, first.time < duration else { return nil }
            // Isolated spikes need a higher threshold than an exchange with repeated impacts.
            guard group.count > 1 ||
                (first.strength >= requiredRise + 5 && first.level >= minimumLevel + 6) else { return nil }
            return group
        }
        let rallies = exchanges.indices.map { index in
            let exchange = exchanges[index]
            let first = exchange[0].time
            let last = exchange[exchange.count - 1].time
            let span = last - first
            // Keep lead-in and follow-through, with neighboring clip boundaries in the quiet gap.
            let before = exchanges.prefix(index).last.flatMap(\.last).map { ($0.time + first) / 2 + 0.04 } ?? 0
            let after = exchanges.suffix(from: index + 1).first.flatMap(\.first).map { (last + $0.time) / 2 - 0.04 } ?? duration
            let start = max(before, first - 1.15)
            let end = min(after, last + 1.0)
            let score = min(50, span * 5) + min(40, Double(exchange.count) * 2.6)
                + min(10, Double(exchange.count - 1) / max(0.12, span) * 2)
            return Rally(start: start, end: end, score: score, impulseCount: exchange.count,
                         isHighlightCandidate: exchange.count >= minimumImpulses && span >= 0.35,
                         lastImpact: last, detectedImpacts: exchange.map(\.time))
        }
        return AudioEvidence(rallies: rallies, impacts: impulses.map(\.time), softImpacts: soft.map(\.time))
    }
}

struct ClipCaption: Equatable, Sendable {
    enum Placement: String, CaseIterable, Sendable {
        case top = "上"
        case middle = "中"
        case bottom = "下"
    }

    enum Size: String, CaseIterable, Sendable {
        case small = "小"
        case medium = "中"
        case large = "大"

        var scale: Double {
            switch self {
            case .small: 0.047
            case .medium: 0.067
            case .large: 0.091
            }
        }
    }

    var text = ""
    var placement: Placement = .bottom
    var size: Size = .medium

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func image(at canvas: CGSize) -> CGImage? {
        guard !isEmpty, canvas.width.isFinite, canvas.height.isFinite, min(canvas.width, canvas.height) >= 2 else {
            return nil
        }
        let width = Int(canvas.width.rounded()), height = Int(canvas.height.rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let shortEdge = min(canvas.width, canvas.height)
        let margin = shortEdge * 0.055
        let limits = CGSize(width: canvas.width - 2 * margin, height: canvas.height * 0.40)
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var fontSize = max(1, shortEdge * size.scale)
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafePointer(to: &alignment) { pointer in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: pointer)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let full = CFRange(location: 0, length: 0)
        while true {
            let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
                .init(kCTParagraphStyleAttributeName as String): paragraph,
            ]
            let attributed = NSAttributedString(string: content, attributes: attributes)
            let setter = CTFramesetterCreateWithAttributedString(attributed)
            var fit = CFRange()
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(setter, full, nil, limits, &fit)
            if fit.length < attributed.length && fontSize > 1 {
                fontSize = max(1, fontSize * 0.85)
                continue
            }
            let paddingX = fontSize * 0.34
            let paddingY = fontSize * 0.19
            let textWidth = min(limits.width, ceil(measured.width) + 2)
            let textHeight = ceil(measured.height) + 2
            let centerY: CGFloat
            switch placement {
            case .top: centerY = canvas.height - margin - paddingY - textHeight / 2
            case .middle: centerY = canvas.height / 2
            case .bottom: centerY = margin + paddingY + textHeight / 2
            }
            let rect = CGRect(x: (canvas.width - textWidth) / 2, y: centerY - textHeight / 2,
                              width: textWidth, height: textHeight)
            let backing = rect.insetBy(dx: -paddingX, dy: -paddingY)
            context.setFillColor(CGColor(gray: 0.05, alpha: 0.72))
            context.addPath(CGPath(roundedRect: backing, cornerWidth: paddingY, cornerHeight: paddingY, transform: nil))
            context.fillPath()
            context.textMatrix = .identity
            let path = CGPath(rect: rect, transform: nil)
            CTFrameDraw(CTFramesetterCreateFrame(setter, full, path, nil), context)
            return context.makeImage()
        }
    }
}

enum ShareVideo {
    static let cardSeconds = 8.0
    static let bytesPerSecond = 600_000.0

    static func renderSize(_ source: CGSize, aspect: CropAspect) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let landscape = source.width >= source.height
        let scale = min(1, (landscape ? 1920 : 1080) / source.width, (landscape ? 1080 : 1920) / source.height)
        guard scale < 1 else { return source }
        let width = source.width * scale, height = source.height * scale
        if let ratio = aspect.fixedSize {
            let steps = floor(min(width / ratio.width, height / ratio.height) / 2 + 0.000001)
            if steps >= 1 { return CGSize(width: ratio.width * 2 * steps, height: ratio.height * 2 * steps) }
        }
        return CGSize(width: max(2, floor(width / 2) * 2), height: max(2, floor(height / 2) * 2))
    }
}

enum ClipSpeed: Double, CaseIterable, Codable, Sendable {
    case quarter = 0.25, half = 0.5, normal = 1, quick = 1.25, brisk = 1.5, double = 2

    var label: String { String(format: "%g×", rawValue) }
}

// One source interval played at a constant rate. Use the same mapping for
// track edits, crop instructions, scoreboard changes and duration estimates.
struct ExportSlice {
    let source: CMTimeRange
    var speed: ClipSpeed = .normal

    func scaled(_ delta: CMTime) -> CMTime {
        speed == .normal ? delta : CMTimeMultiplyByFloat64(delta, multiplier: 1 / speed.rawValue)
    }
    var duration: CMTime { scaled(source.duration) }
    func offset(at time: Double) -> Double { (time - source.start.seconds) / speed.rawValue }

    func insert(_ track: AVAssetTrack, into output: AVMutableCompositionTrack, at cursor: CMTime) throws {
        try output.insertTimeRange(source, of: track, at: cursor)
        if speed != .normal {
            output.scaleTimeRange(CMTimeRange(start: cursor, duration: source.duration), toDuration: duration)
        }
    }
}

// AVAssetExportSession can abort a whole match on a single hardware decoder
// failure. Only after that failure, probe the actual cuts and replace just the
// affected video tracks. Audio and overlays always use the source clock.
enum VideoDecodeRecovery {
    static func needsRepair(_ asset: AVURLAsset, video: AVAssetTrack, range: CMTimeRange) throws -> Bool {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.cannotTrackVideo }
        defer { if reader.status == .reading { reader.cancelReading() } }
        while output.copyNextSampleBuffer() != nil { try Task.checkCancellation() }
        if reader.status == .completed { return false }
        if (reader.error as? AVError)?.code == .decodeFailed { return true }
        throw reader.error ?? MediaError.cannotTrackVideo
    }

    struct Failure: LocalizedError {
        let range: CMTimeRange
        let cause: Error
        var errorDescription: String? {
            let stamp = String(format: "%02d:%05.2f", Int(range.start.seconds) / 60,
                               range.start.seconds.truncatingRemainder(dividingBy: 60))
            return "原片 \(stamp) 附近的画面恢复失败，未跳过回合。请核对原片或剪点。\n\(cause.localizedDescription)"
        }
    }

    // Output callbacks run synchronously without asynchronous or temporal
    // processing flags. Keep only a short, presentation-ordered reorder buffer.
    private final class Decoded: @unchecked Sendable {
        var pixel: CVPixelBuffer?
        var status: OSStatus = noErr
    }

    static func transcode(_ asset: AVURLAsset, video: AVAssetTrack, range: CMTimeRange, to url: URL) async throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.cannotTrackVideo }
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard let format = try await video.load(.formatDescriptions).first else { throw MediaError.noVideo }
        var decoder: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
            decoderSpecification: [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary,
            imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &decoder)
        guard status == noErr, let decoder else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        defer { VTDecompressionSessionInvalidate(decoder) }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000, AVVideoAllowFrameReorderingKey: false]
        ])
        input.mediaTimeScale = 60_000
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw MediaError.cannotExport }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaError.cannotExport }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        var frames: [(CMTime, CVPixelBuffer)] = []
        var last: CMTime?
        func flush() async throws {
            let (pts, buffer) = frames.removeFirst()
            if let last, pts <= last { return }
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MediaError.cannotExport }
                try await Task.sleep(for: .milliseconds(3))
            }
            let time = last == nil ? CMTime.zero : pts
            guard pixels.append(buffer, withPresentationTime: time) else { throw writer.error ?? MediaError.cannotExport }
            last = time
        }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let pts = sample.presentationTimeStamp
            guard pts.isNumeric, sample.totalSampleSize > 0 else { continue }
            let result = Decoded()
            let code = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, pixel, _, _ in
                result.status = status
                result.pixel = pixel
            }
            guard code == noErr, result.status == noErr else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(code == noErr ? result.status : code))
            }
            guard pts < range.end, let pixel = result.pixel else { continue }
            if pts < range.start && pts + sample.duration <= range.start { continue }
            let relative = max(CMTime.zero, pts - range.start)
            let index = frames.firstIndex { $0.0 > relative } ?? frames.count
            frames.insert((relative, pixel), at: index)
            if frames.count > 12 { try await flush() }
        }
        guard reader.status == .completed else { throw reader.error ?? MediaError.cannotTrackVideo }
        while !frames.isEmpty { try await flush() }
        guard last != nil else { throw MediaError.unreadableSelection }
        writer.endSession(atSourceTime: range.duration)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MediaError.cannotExport }
    }
}

enum ClipExporter {
    static func exportHighlightLibrary(
        _ clips: [ClipCropDraft], to destination: URL,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        guard !clips.isEmpty else { throw MediaError.noSelection }
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("rally-highlights-\(UUID())", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let composition = AVMutableComposition()
        let output = AVMutableVideoComposition()
        output.renderSize = CGSize(width: 1920, height: 1080)
        var instructions: [AVVideoCompositionInstruction] = []
        var sources: [URL: AVURLAsset] = [:]
        defer { withExtendedLifetime(sources) {} }
        var tracks: [URL: AVMutableCompositionTrack] = [:]
        var audioTrack: AVMutableCompositionTrack?
        var cursor = CMTime.zero
        var frameRate: Double = 30
        let renderProgress = 0.45

        for (index, clip) in clips.enumerated() {
            try Task.checkCancellation()
            var url = clip.source
            var turns = clip.turns
            var range = CMTimeRange(start: CMTime(seconds: clip.range.start, preferredTimescale: 60_000),
                                    end: CMTime(seconds: clip.range.end, preferredTimescale: 60_000))
            // Render only custom framing first so the final aspect fit never exposes cropped pixels.
            if !clip.crop.isFullFrame || clip.leveling.degrees != 0 {
                url = staging.appendingPathComponent("\(index).mp4")
                try await exportCroppedMP4(clip.range, source: clip.source, to: url, crop: clip.crop,
                                           turns: turns, leveling: clip.leveling) { fraction in
                    await progress(renderProgress * (Double(index) + fraction) / Double(clips.count))
                }
                turns = 0
                range = CMTimeRange(start: .zero, duration: try await AVURLAsset(url: url).load(.duration))
            }
            let asset = sources[url] ?? AVURLAsset(url: url)
            sources[url] = asset
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
            let (available, size, orientation, rate) =
                try await video.load(.timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
            range = range.intersection(available)
            guard range.isValid, range.duration > .zero,
                  let track = tracks[url] ?? composition.addMutableTrack(withMediaType: .video,
                                                                        preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MediaError.cannotExport }
            tracks[url] = track
            let slice = ExportSlice(source: range, speed: clip.clipSpeed)
            try slice.insert(video, into: track, at: cursor)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                if audioTrack == nil {
                    audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                guard let audioTrack else { throw MediaError.cannotExport }
                let audioRange = try await audio.load(.timeRange)
                try insertAudio(audio, available: audioRange, into: audioTrack, for: slice, at: cursor)
            }
            let geometry = VideoGeometry(naturalSize: size, orientation: orientation, frameRate: rate).rotated(turns)
            let bounds = geometry.uprightBounds
            guard bounds.width > 0, bounds.height > 0 else { throw MediaError.noVideo }
            let scale = min(output.renderSize.width / bounds.width, output.renderSize.height / bounds.height)
            let transform = geometry.orientation
                .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: (output.renderSize.width - bounds.width * scale) / 2,
                                                 y: (output.renderSize.height - bounds.height * scale) / 2))
            let layer = AVMutableVideoCompositionLayerInstruction()
            layer.trackID = track.trackID
            layer.setTransform(transform, at: cursor)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: cursor, duration: slice.duration)
            instruction.layerInstructions = [layer]
            instructions.append(instruction)
            if rate.isFinite { frameRate = max(frameRate, min(60, Double(rate))) }
            cursor = cursor + slice.duration
            await progress(renderProgress * Double(index + 1) / Double(clips.count))
        }
        output.frameDuration = CMTime(seconds: 1 / frameRate, preferredTimescale: 60_000)
        output.instructions = instructions
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality),
              session.supportedFileTypes.contains(.mp4) else { throw MediaError.cannotExport }
        session.videoComposition = output
        session.shouldOptimizeForNetworkUse = true
        session.fileLengthLimit = max(1_000_000, Int64(cursor.seconds * ShareVideo.bytesPerSecond))
        try await save(session, type: .mp4, to: destination) { fraction in
            await progress(renderProgress + (1 - renderProgress) * fraction)
        }
    }

    static func gifSizeLimit(for aspect: CropAspect) -> CGSize {
        let maximum: CGFloat = 540
        guard let ratio = aspect.fixedSize else { return CGSize(width: maximum, height: maximum) }
        let multiplier = floor(maximum / max(ratio.width, ratio.height))
        return CGSize(width: ratio.width * multiplier, height: ratio.height * multiplier)
    }

    static func exportCroppedMP4(
        _ clip: AnalysisRange, source: URL, to destination: URL, crop: FrameCrop, turns: Int,
        leveling: VideoLeveling = VideoLeveling(),
        caption: ClipCaption? = nil,
        speed: ClipSpeed = .normal,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        var board = Scoreboard()
        board.sourceRegion = leveling.sourceScore
        board.rotationQuarterTurns = turns
        board.levelingDegrees = leveling.degrees
        let rally = Rally(start: clip.start, end: clip.end, score: 0, impulseCount: 0, clipSpeed: speed)
        try await export([rally], source: source, to: destination, scoreboard: board, crop: crop,
                         preserveSourceScore: false, caption: caption, progress: progress)
    }

    static func exportGIF(
        _ clip: AnalysisRange, source: URL, to destination: URL, crop: FrameCrop, turns: Int,
        leveling: VideoLeveling = VideoLeveling(),
        caption: ClipCaption? = nil,
        speed: ClipSpeed = .normal,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        let info = try await VideoInfo.load(source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let available = try await track.load(.timeRange)
        let requested = CMTimeRange(start: CMTime(seconds: clip.start, preferredTimescale: 60_000),
                                    end: CMTime(seconds: clip.end, preferredTimescale: 60_000))
        let range = requested.intersection(available)
        let seconds = range.duration.seconds
        guard range.isValid, seconds.isFinite, seconds > 0 else { throw MediaError.noSelection }
        let generator = AVAssetImageGenerator(asset: asset)
        if crop.isFullFrame && turns == 0 && leveling.degrees == 0 {
            generator.appliesPreferredTrackTransform = true
        } else {
            generator.videoComposition = info.geometry.rotated(turns).leveled(leveling).geometry
                .composition(trackID: info.trackID, crop: crop, duration: info.duration)
        }
        generator.maximumSize = gifSizeLimit(for: crop.aspect)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        // Sample the entire source interval even when the output clock changes.
        let playbackSeconds = seconds / speed.rawValue
        let frames = max(2, Int(min(240, (playbackSeconds * 12).rounded())))
        let sourceStep = seconds / Double(frames)
        // GIF stores centiseconds. Round cumulative boundaries to avoid drift across the loop.
        let ticks = max(frames * 2, Int((playbackSeconds * 100).rounded()))
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".rally-gif-\(UUID().uuidString).gif")
        let files = FileManager.default
        defer { try? files.removeItem(at: staging) }
        guard let output = CGImageDestinationCreateWithURL(staging as CFURL, UTType.gif.identifier as CFString, frames, nil)
        else { throw MediaError.cannotExport }
        let settings = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: 0]] as CFDictionary
        CGImageDestinationSetProperties(output, settings)
        var overlay: CGImage?
        for index in 0..<frames {
            try Task.checkCancellation()
            let offset = (Double(index) + 0.5) * sourceStep
            let time = range.start + CMTime(seconds: offset, preferredTimescale: 60_000)
            let image = try await generator.image(at: time).image
            var annotated = image
            if let caption, !caption.isEmpty {
                let size = CGSize(width: image.width, height: image.height)
                if overlay?.width != image.width || overlay?.height != image.height { overlay = caption.image(at: size) }
                guard let overlay, let context = CGContext(data: nil, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw MediaError.cannotExport }
                let rect = CGRect(origin: .zero, size: size)
                context.draw(image, in: rect)
                context.draw(overlay, in: rect)
                guard let combined = context.makeImage() else { throw MediaError.cannotExport }
                annotated = combined
            }
            let delay = Double((index + 1) * ticks / frames - index * ticks / frames) / 100
            let timing = [kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFUnclampedDelayTime as String: delay, kCGImagePropertyGIFDelayTime as String: delay,
            ]] as CFDictionary
            CGImageDestinationAddImage(output, annotated, timing)
            if index.isMultiple(of: 4) { await progress(Double(index + 1) / Double(frames)) }
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(output) else { throw MediaError.cannotExport }
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
        await progress(1)
    }

    static func framingSpans(_ rallies: [Rally], within available: CMTimeRange, crop: FrameCrop,
                             sourceScore: SourceScoreRegion?, games: [GameMark] = []) -> [FramingSpan] {
        let base = crop.preservingScore(sourceScore)
        // Resolve in source time before concatenating cuts. An unframed game ends the previous crop.
        let gameSpans: [FramingSpan] = games.indices.compactMap { index in
            guard let framing = games[index].framing else { return nil }
            let start = CMTime(seconds: games[index].start, preferredTimescale: 60_000)
            let end = index + 1 < games.count
                ? CMTime(seconds: games[index + 1].start, preferredTimescale: 60_000) : available.end
            guard start < available.end, end > available.start else { return nil }
            let range = CMTimeRange(start: start, end: end).intersection(available)
            guard range.isValid, range.duration > .zero else { return nil }
            return FramingSpan(range: range, crop: crop.framed(framing, preserving: sourceScore))
        }
        let overrides: [FramingSpan] = gameSpans + rallies.sorted { $0.start < $1.start }.compactMap { rally in
            guard let framing = rally.framing else { return nil }
            let effective = crop.framed(framing, preserving: sourceScore)
            guard effective != base || !gameSpans.isEmpty else { return nil }
            let start = CMTime(seconds: rally.start, preferredTimescale: 60_000)
            let end = CMTime(seconds: rally.end, preferredTimescale: 60_000)
            let range = CMTimeRange(start: start, end: end).intersection(available)
            guard range.isValid, range.duration > .zero else { return nil }
            return FramingSpan(range: range, crop: effective)
        }
        var boundaries = [available.start, available.end]
        for span in overrides { boundaries.append(contentsOf: [span.range.start, span.range.end]) }
        boundaries.sort()
        var result: [FramingSpan] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) where end > start {
            // A later custom cut takes precedence in the overlap. An inherited crop leaves it in place.
            let frame = overrides.last { $0.range.start <= start && start < $0.range.end }?.crop ?? base
            if let last = result.last, last.crop == frame {
                result[result.count - 1] = FramingSpan(range: CMTimeRange(start: last.range.start, end: end), crop: frame)
            } else {
                result.append(FramingSpan(range: CMTimeRange(start: start, end: end), crop: frame))
            }
        }
        return result
    }

    static func exportSeparate(
        _ rallies: [Rally],
        source: URL,
        to parent: URL,
        scoreboard: Scoreboard,
        crop: FrameCrop = .full,
        service: [Scoreboard.ServiceSpan]? = nil,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        let selected = rallies.filter(\.included).sorted {
            $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start
        }
        guard !selected.isEmpty else { throw MediaError.noSelection }
        let fileManager = FileManager.default
        let stage = parent.appendingPathComponent(".rally-parts-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer {
            if fileManager.fileExists(atPath: stage.path) { try? fileManager.removeItem(at: stage) }
        }
        let turns = service ?? scoreboard.serviceSpans(for: rallies)
        let digits = max(3, String(selected.count).count)
        for (index, rally) in selected.enumerated() {
            try Task.checkCancellation()
            let number = String(format: "%0*d", digits, index + 1)
            let part = stage.appendingPathComponent("回合-\(number).mp4")
            try await export([rally], source: source, to: part, scoreboard: scoreboard, crop: crop, service: turns) { fraction in
                await progress((Double(index) + fraction) / Double(selected.count))
            }
        }

        try Task.checkCancellation()
        let name = source.deletingPathExtension().lastPathComponent + "-逐回合"
        for index in 1...9999 {
            let folder = parent.appendingPathComponent(index == 1 ? name : "\(name)-\(index)", isDirectory: true)
            do {
                try fileManager.moveItem(at: stage, to: folder)
                return folder
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw MediaError.cannotExport
    }

    static func slices(_ rallies: [Rally], within available: CMTimeRange, preserveOrder: Bool = false) -> [ExportSlice] {
        let selected = rallies.filter(\.included)
        let ordered = preserveOrder ? selected : selected.sorted { $0.start < $1.start }
        var result: [ExportSlice] = []
        for rally in ordered {
            guard var range = videoRange(for: rally, within: available) else { continue }
            // Like folded preview, play overlapping footage only once. A
            // ranked montage intentionally plays the full clips in caller order.
            if !preserveOrder, let last = result.last, range.start <= last.source.end {
                guard range.end > last.source.end else { continue }
                if last.speed == rally.speed {
                    result[result.count - 1] = ExportSlice(source: last.source.union(range), speed: last.speed)
                    continue
                }
                range = CMTimeRange(start: last.source.end, end: range.end)
            }
            result.append(ExportSlice(source: range, speed: rally.speed))
        }
        return result
    }

    static func merged(_ rallies: [Rally], within available: CMTimeRange) -> [CMTimeRange] {
        slices(rallies, within: available).map(\.source)
    }

    private static func videoRange(for rally: Rally, within available: CMTimeRange) -> CMTimeRange? {
        let range = CMTimeRange(start: CMTime(seconds: rally.start, preferredTimescale: 60_000),
                                end: CMTime(seconds: rally.end, preferredTimescale: 60_000)).intersection(available)
        return range.isValid && range.duration > .zero ? range : nil
    }

    static func export(
        _ rallies: [Rally],
        source: URL,
        to destination: URL,
        scoreboard: Scoreboard = Scoreboard(),
        crop: FrameCrop = .full,
        service: [Scoreboard.ServiceSpan]? = nil,
        original: Bool = false,
        highQualityBoard: Bool = false,
        analysisCards: [CGImage] = [],
        preserveOrder: Bool = false,
        preserveSourceScore: Bool = true,
        caption: ClipCaption? = nil,
        shareScoreboard: Bool? = nil,
        studioLogo: Bool = false,
        retryingDecode: Bool = false,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        defer { withExtendedLifetime(asset) {} }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideo
        }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let videoRange = try await video.load(.timeRange)
        let slices = slices(rallies, within: videoRange, preserveOrder: preserveOrder)
        guard !slices.isEmpty else { throw MediaError.noSelection }
        let orderedCuts = preserveOrder ? rallies.filter { $0.included && self.videoRange(for: $0, within: videoRange) != nil } : []
        let framedRallies = original ? [] : rallies.filter { $0.included && $0.framing != nil }
        let gameFrames = !original && scoreboard.hasGameFraming ? scoreboard.games : []
        var exportFraming: [FramingSpan] = []

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw MediaError.cannotExport }
        let orientation = try await video.load(.preferredTransform)
        let naturalSize = try await video.load(.naturalSize)
        let rate = try await video.load(.nominalFrameRate)
        let upright = VideoGeometry(naturalSize: naturalSize, orientation: orientation, frameRate: rate).rotated(scoreboard.turns)
        let presentation = upright.leveled(scoreboard.leveling)
        videoTrack.preferredTransform = upright.orientation
        let audioTrack = audio.flatMap { _ in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        let audioRange = try await audio?.load(.timeRange)
        let repairFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var replacements: [Int: AVAssetTrack] = [:]
        var assets: [AVURLAsset] = []
        defer {
            withExtendedLifetime(assets) {}
            if retryingDecode { try? FileManager.default.removeItem(at: repairFolder) }
        }
        if retryingDecode {
            try FileManager.default.createDirectory(at: repairFolder, withIntermediateDirectories: false)
            for (index, slice) in slices.enumerated() {
                try Task.checkCancellation()
                await progress(0.3 * Double(index) / Double(slices.count))
                guard try VideoDecodeRecovery.needsRepair(asset, video: video, range: slice.source) else { continue }
                let proxy = repairFolder.appendingPathComponent("\(index).mov")
                do {
                    try await VideoDecodeRecovery.transcode(asset, video: video, range: slice.source, to: proxy)
                    let replacement = AVURLAsset(url: proxy)
                    guard let track = try await replacement.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
                    assets.append(replacement)
                    replacements[index] = track
                } catch is CancellationError { throw CancellationError() }
                catch { throw VideoDecodeRecovery.Failure(range: slice.source, cause: error) }
            }
        }
        var cursor = CMTime.zero
        for (index, slice) in slices.enumerated() {
            try Task.checkCancellation()
            let range = slice.source
            if let track = replacements[index] {
                let local = CMTimeRange(start: .zero, duration: range.duration)
                try ExportSlice(source: local, speed: slice.speed).insert(track, into: videoTrack, at: cursor)
            } else {
                try slice.insert(video, into: videoTrack, at: cursor)
            }
            if let audio, let audioTrack, let audioRange {
                try insertAudio(audio, available: audioRange, into: audioTrack, for: slice, at: cursor)
            }
            if !framedRallies.isEmpty || !gameFrames.isEmpty {
                let framing = preserveOrder ? [orderedCuts[index]] : framedRallies
                let sourceScore = preserveSourceScore ? presentation.sourceScore : nil
                let spans = framingSpans(framing, within: range, crop: crop, sourceScore: sourceScore, games: gameFrames)
                exportFraming.append(contentsOf: spans.map { span in
                    let target = CMTimeRange(start: cursor + slice.scaled(span.range.start - range.start),
                                             end: cursor + slice.scaled(span.range.end - range.start))
                    return FramingSpan(range: target, crop: span.crop)
                })
            }
            cursor = cursor + slice.duration
        }
        let gameplayEnd = cursor
        if !analysisCards.isEmpty, let last = slices.last?.source {
            let tail = CMTimeMinimum(last.duration, CMTime(seconds: 1, preferredTimescale: 600))
            let repaired = replacements[slices.count - 1]
            let end = repaired == nil ? last.end : last.duration
            let range = CMTimeRange(start: end - tail, duration: tail)
            try videoTrack.insertTimeRange(range, of: repaired ?? video, at: cursor)
            let readingTime = CMTime(seconds: Double(analysisCards.count) * ShareVideo.cardSeconds, preferredTimescale: 600)
            videoTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: tail), toDuration: readingTime)
            if let last = exportFraming.last {
                exportFraming.append(FramingSpan(range: CMTimeRange(start: cursor, duration: readingTime), crop: last.crop))
            }
            cursor = cursor + readingTime
        }
        if !gameFrames.isEmpty, framedRallies.isEmpty {
            let base = crop.preservingScore(preserveSourceScore ? presentation.sourceScore : nil)
            if exportFraming.allSatisfy({ $0.crop == base }) { exportFraming.removeAll() }
        }
        let fileType: AVFileType = original ? .mov : .mp4
        let sharing = shareScoreboard != nil
        let preset = (highQualityBoard || sharing) ? AVAssetExportPresetHEVCHighestQuality :
            (original && slices.allSatisfy { $0.speed == .normal } ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality)
        guard let session = AVAssetExportSession(asset: composition, presetName: preset),
              session.supportedFileTypes.contains(fileType) else { throw MediaError.cannotExport }
        if sharing || !analysisCards.isEmpty {
            session.fileLengthLimit = max(1_000_000, Int64(cursor.seconds * ShareVideo.bytesPerSecond))
        }
        session.shouldOptimizeForNetworkUse = true
        let hasCaption = caption?.isEmpty == false
        if sharing || highQualityBoard || (!original && (hasCaption || scoreboard.enabled || !crop.isFullFrame || scoreboard.turns != 0 ||
                                               scoreboard.leveling.degrees != 0 || !exportFraming.isEmpty)) {
            guard naturalSize.width > 0, naturalSize.height > 0 else { throw MediaError.cannotExport }
            let geometry = presentation.geometry
            let projectCrop = crop.preservingScore(preserveSourceScore ? presentation.sourceScore : nil)
            let nativeSize = geometry.renderSize(for: projectCrop)
            let output = sharing ? ShareVideo.renderSize(nativeSize, aspect: projectCrop.aspect) : nativeSize
            let rendered: AVMutableVideoComposition
            if exportFraming.isEmpty && output == nativeSize {
                rendered = geometry.composition(trackID: videoTrack.trackID, crop: projectCrop, duration: cursor)
            } else {
                let spans = exportFraming.isEmpty ? [FramingSpan(range: CMTimeRange(start: .zero, duration: cursor), crop: projectCrop)] : exportFraming
                rendered = geometry.composition(trackID: videoTrack.trackID, renderSize: output, spans: spans)
            }
            let drawScoreboard = shareScoreboard.map { $0 && (scoreboard.enabled || scoreboard.sourceRegion == nil) }
            if (drawScoreboard ?? (scoreboard.enabled || highQualityBoard)) || !analysisCards.isEmpty || studioLogo {
                ScoreboardRendering.addOverlay(scoreboard, slices: slices, service: service ?? scoreboard.serviceSpans(for: rallies),
                                               duration: gameplayEnd, analysisCards: analysisCards, showScoreboard: drawScoreboard ?? (scoreboard.enabled || highQualityBoard),
                                               studioLogo: studioLogo, to: rendered)
            } else if let caption, hasCaption {
                guard let image = caption.image(at: rendered.renderSize) else { throw MediaError.cannotExport }
                let parent = CALayer()
                parent.frame = CGRect(origin: .zero, size: rendered.renderSize)
                let picture = CALayer()
                picture.frame = parent.bounds
                parent.addSublayer(picture)
                let text = CALayer()
                text.frame = parent.bounds
                text.contents = image
                parent.addSublayer(text)
                rendered.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: picture, in: parent)
            }
            session.videoComposition = rendered
        }

        do {
            try await save(session, type: fileType, to: destination) { fraction in
                await progress(retryingDecode ? 0.3 + 0.7 * fraction : fraction)
            }
        } catch let failure as AVError where failure.code == .decodeFailed && !retryingDecode && !original {
            try Task.checkCancellation()
            try await export(rallies, source: source, to: destination, scoreboard: scoreboard, crop: crop, service: service,
                             original: original, highQualityBoard: highQualityBoard, analysisCards: analysisCards,
                             preserveOrder: preserveOrder, preserveSourceScore: preserveSourceScore, caption: caption,
                             shareScoreboard: shareScoreboard, studioLogo: studioLogo, retryingDecode: true, progress: progress)
        }
    }

    private static func insertAudio(_ audio: AVAssetTrack, available: CMTimeRange,
                                    into target: AVMutableCompositionTrack, for slice: ExportSlice, at cursor: CMTime) throws {
        let audible = slice.source.intersection(available)
        guard audible.isValid, audible.duration > .zero else { return }
        let offset = cursor + slice.scaled(audible.start - slice.source.start)
        if offset > target.timeRange.end {
            target.insertEmptyTimeRange(CMTimeRange(start: target.timeRange.end, end: offset))
        }
        try ExportSlice(source: audible, speed: slice.speed).insert(audio, into: target, at: offset)
    }

    // Stage alongside the destination so cancellation or a failed export cannot overwrite an existing file.
    private static func save(_ session: AVAssetExportSession, type fileType: AVFileType, to destination: URL,
                             progress: @escaping @Sendable (Double) async -> Void) async throws {
        let fileManager = FileManager.default
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".rally-edit-\(UUID().uuidString).\(fileType == .mov ? "mov" : "mp4")")
        defer {
            if fileManager.fileExists(atPath: temporary.path) { try? fileManager.removeItem(at: temporary) }
        }
        let states = session.states(updateInterval: 0.2)
        let monitor = Task {
            for await state in states {
                guard !Task.isCancelled else { break }
                if case .exporting(let status) = state {
                    await progress(min(0.99, status.fractionCompleted))
                }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: temporary, as: fileType)
        monitor.cancel()
        await monitor.value
        try Task.checkCancellation()
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        await progress(1)
    }
}

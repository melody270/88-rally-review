import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum EditorPane: Hashable {
    case scope, rallies, scoreboard
}

enum ClipMode: String, Hashable {
    case highlights = "精彩球"
    case allRallies = "每个回合"
}

enum ExportMode {
    case combined, separate
}

enum CalibrationAction {
    case cutRallies, scorePoints
}

enum StudioPage: Int, CaseIterable {
    case importVideo = 1
    case selectRanges, cropFrame, editor
}

@MainActor
final class StudioModel: ObservableObject {
    @Published private(set) var source: URL?
    @Published private(set) var page: StudioPage = .importVideo
    private(set) var resumePage: StudioPage = .selectRanges
    @Published private(set) var pendingReplacement: URL?
    @Published private(set) var duration = 0.0
    @Published private(set) var crop = FrameCrop.full
    @Published private(set) var position = 0.0
    @Published private(set) var rallies: [Rally] = []
    @Published private(set) var clipMode: ClipMode = .highlights
    @Published var editorPane: EditorPane = .scope
    @Published private(set) var analysisRanges: [AnalysisRange] = []
    @Published private(set) var rangeStart: Double?
    @Published private(set) var focusedRangeStart: Double?
    @Published private(set) var scoreboard = Scoreboard()
    @Published private(set) var supplementsScore = false
    @Published private(set) var calibrationRequest: UUID?
    private(set) var calibrationAction: CalibrationAction = .scorePoints
    @Published private(set) var pendingScoreExport: ExportMode?
    @Published private(set) var scoringTable: TableCorners?
    @Published var selectedID: UUID?
    @Published var sensitivity = 0.50
    @Published var rallyGap = RallyDetector.defaultRallyGap
    @Published var useVideoForRallies = false
    @Published private(set) var operation: String?
    @Published private(set) var progress = 0.0
    @Published private(set) var status = ""
    @Published private(set) var exportedFile: URL?
    @Published private(set) var playbackReady = false
    @Published private(set) var playbackFailure: String?
    @Published private(set) var isPlaying = false
    @Published var errorMessage: String?
    @Published private var undoStack: [EditSnapshot] = []
    @Published private var redoStack: [EditSnapshot] = []

    let player = AVPlayer()
    private var observer: PlayerTimeObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var transportObservation: NSKeyValueObservation?
    private var playbackID = UUID()
    private var previewEnd: Double?
    private var previewRequest: UUID?
    private var job: Task<Void, Never>?
    private var videoInfo: VideoInfo?

    var selection: Rally? { rallies.first { $0.id == selectedID } }
    var canSplitSelection: Bool {
        guard let selection, operation == nil else { return false }
        return position - selection.start >= Rally.minimumLength && selection.end - position >= Rally.minimumLength
    }
    var frameStep: Double {
        let rate = Double(videoInfo?.geometry.frameRate ?? 30)
        return rate.isFinite && rate > 0 ? 1 / rate : 1 / 30
    }
    var includedCount: Int { rallies.filter(\.included).count }
    var showingEditor: Bool { page == .editor }
    var canContinueToCrop: Bool {
        page == .selectRanges && source != nil && operation == nil && rangeStart == nil
    }
    var canEnterEditor: Bool { page == .cropFrame && videoInfo != nil && operation == nil && rangeStart == nil }
    var sourceSize: CGSize { videoInfo?.geometry.uprightBounds.size ?? .zero }
    var cropSize: CGSize { videoInfo?.geometry.renderSize(for: crop) ?? .zero }
    var canUndo: Bool { page != .importVideo && operation == nil && !undoStack.isEmpty }
    var canRedo: Bool { page != .importVideo && operation == nil && !redoStack.isEmpty }
    var liveScore: MatchScore { scoreboard.score(at: position) }
    var unconfirmedScores: Int {
        guard supplementsScore, scoreboard.enabled,
              let end = rallies.filter(\.included).map(\.end).max() else { return 0 }
        return rallies.count { $0.start < end && !scoreboard.isReviewed($0) }
    }
    var canFinishRange: Bool {
        guard let start = rangeStart else { return false }
        return position - start >= AnalysisRange.minimumLength
    }
    var focusedAnalysisRange: AnalysisRange? {
        analysisRanges.first { $0.id == focusedRangeStart } ?? analysisRanges.first
    }
    var canDragRange: Bool { operation == nil && rangeStart == nil && duration > AnalysisRange.minimumLength }
    var analysisDuration: Double {
        analysisRanges.isEmpty ? duration : analysisRanges.reduce(0) { $0 + $1.duration }
    }
    var includedDuration: Double {
        let timeline = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 60_000))
        return ClipExporter.merged(rallies, within: timeline).reduce(0) { $0 + $1.duration.seconds }
    }

    init() {
        let token = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.updatePlayhead(time.seconds) }
        }
        observer = PlayerTimeObservation(player: player, token: token)
        transportObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) {
            [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in self?.isPlaying = playing }
        }
    }

    deinit {
        job?.cancel()
    }

    func goBack() {
        guard operation == nil else { return }
        pausePlayback()
        switch page {
        case .importVideo:
            break
        case .selectRanges:
            returnToImport()
        case .cropFrame:
            page = .selectRanges
            status = "拖动时间轴两端的把手来选段。"
        case .editor:
            page = .cropFrame
            updatePlaybackCrop()
            status = ""
        }
    }

    func returnToImport() {
        guard page != .importVideo, operation == nil else { return }
        pausePlayback()
        resumePage = page
        page = .importVideo
    }

    func continueEditing() {
        if source != nil && page == .importVideo { page = resumePage }
    }

    func openCrop() {
        guard canContinueToCrop else { return }
        pausePlayback()
        if let start = focusedAnalysisRange?.start,
           !analysisRanges.contains(where: { $0.start <= position && position < $0.end }) {
            seek(to: start)
        }
        page = .cropFrame
        status = ""
    }

    func setCrop(_ next: FrameCrop) {
        guard page == .cropFrame, operation == nil else { return }
        recordEdit { crop = next }
    }

    func enterEditor() {
        guard canEnterEditor else { return }
        pausePlayback()
        resumePage = .editor
        page = .editor
        updatePlaybackCrop()
        if rallies.isEmpty {
            status = analysisRanges.isEmpty
                ? "使用全片。选好剪辑模式后，点「开始自动剪辑」。"
                : "已确认 \(analysisRanges.count) 段。自动剪辑会分析这些片段。"
        } else {
            status = "已应用画面设置。"
        }
    }

    func requestImport(_ url: URL) {
        guard operation == nil, url.isFileURL else { return }
        if source?.standardizedFileURL == url.standardizedFileURL {
            continueEditing()
        } else if !rallies.isEmpty || !analysisRanges.isEmpty || rangeStart != nil ||
                    crop != .full || scoreboard != Scoreboard() {
            pendingReplacement = url
        } else {
            importVideo(url)
        }
    }

    func dismissReplacement() { pendingReplacement = nil }

    func replaceVideo(with url: URL) {
        dismissReplacement()
        importVideo(url)
    }

    private func importVideo(_ url: URL) {
        guard operation == nil else { return }
        pausePlayback()
        operation = "读取录像"
        progress = 0
        status = ""
        job = Task {
            do {
                let info = try await VideoInfo.load(url)
                try Task.checkCancellation()
                source = url
                videoInfo = info
                duration = info.duration.seconds
                crop = .full
                rallies = []
                analysisRanges = []
                rangeStart = nil
                focusedRangeStart = nil
                scoreboard = Scoreboard()
                supplementsScore = false
                calibrationRequest = nil
                pendingScoreExport = nil
                scoringTable = nil
                undoStack.removeAll()
                redoStack.removeAll()
                editorPane = .rallies
                selectedID = nil
                exportedFile = nil
                position = 0
                preparePlayback(url)
                resumePage = .selectRanges
                page = .selectRanges
                status = "拖动时间轴两端的把手来选段。"
            } catch {
                finish(error)
            }
            operation = nil
            job = nil
        }
    }

    private func preparePlayback(_ url: URL) {
        let item = AVPlayerItem(url: url)
        let id = UUID()
        playbackID = id
        playbackReady = false
        playbackFailure = nil
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) {
            [weak self] item, _ in
            let ready = item.status == .readyToPlay
            let failure = item.status == .failed
                ? (item.error?.localizedDescription ?? "请检查录像是否能在其他播放器中打开。")
                : nil
            Task { @MainActor in
                guard let self, self.playbackID == id else { return }
                self.playbackReady = ready
                self.playbackFailure = failure
            }
        }
        player.replaceCurrentItem(with: item)
    }

    private func updatePlaybackCrop() {
        guard let item = player.currentItem, let videoInfo else { return }
        if showingEditor && !crop.isFullFrame {
            item.videoComposition = videoInfo.geometry.composition(
                trackID: videoInfo.trackID, crop: crop, duration: videoInfo.duration
            )
        } else {
            guard item.videoComposition != nil else { return }
            item.videoComposition = nil
        }
        // Refresh the frame even when the player is paused.
        player.seek(to: time(min(position, max(0, duration - 0.001))), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlayback() {
        guard playbackReady else { return }
        if isPlaying || previewRequest != nil {
            pausePlayback()
        } else {
            previewEnd = nil
            if position >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        }
    }

    func markRangeStart() {
        guard operation == nil, position <= duration - AnalysisRange.minimumLength else { return }
        pausePlayback()
        recordEdit { rangeStart = position }
    }

    func finishRange() {
        guard operation == nil, let start = rangeStart, canFinishRange else { return }
        pausePlayback()
        saveRange(AnalysisRange(start: start, end: position), replacing: nil)
    }

    func cancelRange() { recordEdit { rangeStart = nil } }

    func focusRange(_ range: AnalysisRange) {
        focusedRangeStart = range.id
        seek(to: range.start)
    }

    func trimRange(_ range: AnalysisRange, replacing previous: AnalysisRange?) {
        guard canDragRange, range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration,
              range.duration >= AnalysisRange.minimumLength - 0.000_001,
              range != previous,
              previous != nil || range.start > 0 || range.end < duration else { return }
        saveRange(range, replacing: previous)
    }

    func addRangeNearPlayhead() {
        guard canDragRange, !analysisRanges.isEmpty else { return }
        let gapPadding = 0.05
        var gaps: [AnalysisRange] = []
        var start = 0.0
        for range in analysisRanges {
            gaps.append(AnalysisRange(start: start, end: range.start - gapPadding))
            start = range.end + gapPadding
        }
        gaps.append(AnalysisRange(start: start, end: duration))
        func distance(to gap: AnalysisRange) -> Double {
            max(0, gap.start - position, position - gap.end)
        }
        guard let gap = gaps.filter({ $0.duration >= AnalysisRange.minimumLength })
            .min(by: { distance(to: $0) < distance(to: $1) }) else {
            status = "当前没有可新增选段的空白。可以先缩短已选片段。"
            return
        }
        let length = min(gap.duration, max(1, min(12, duration * 0.06)))
        let near = min(gap.end - length, max(gap.start, position))
        saveRange(AnalysisRange(start: near, end: near + length), replacing: nil)
        seek(to: near)
    }

    private func saveRange(_ range: AnalysisRange, replacing previous: AnalysisRange?) {
        recordEdit {
            analysisRanges = AnalysisRange.merged(
                analysisRanges.filter { $0.id != previous?.id } + [range]
            )
            focusedRangeStart = analysisRanges.first { $0.start <= range.start && $0.end >= range.end }?.id
            rangeStart = nil
        }
        status = "已更新选段。拖动把手可继续调整。"
    }

    func removeRange(_ range: AnalysisRange) {
        recordEdit {
            analysisRanges.removeAll { $0.id == range.id }
            if focusedRangeStart == range.id { focusedRangeStart = analysisRanges.first?.id }
        }
    }

    func useFullVideo() {
        recordEdit {
            analysisRanges = []
            rangeStart = nil
            focusedRangeStart = nil
        }
    }

    func analyze() {
        guard showingEditor, let source, operation == nil, rangeStart == nil else { return }
        if useVideoForRallies && scoringTable == nil {
            requestCutCalibration()
            return
        }
        pausePlayback()
        let length = duration
        let setting = sensitivity
        let gap = rallyGap
        let ranges = analysisRanges
        let table = useVideoForRallies ? scoringTable : nil
        operation = table == nil ? "分析击球声" : "分析画面与声音"
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let audio: [Rally]
                do {
                    audio = try await RallyDetector.analyze(
                        source, duration: length, sensitivity: setting, ranges: ranges, rallyGap: gap
                    ) { [weak self] fraction in await self?.setProgress(fraction * (table == nil ? 1 : 0.25)) }
                } catch MediaError.noAudio where table != nil {
                    audio = []
                }
                let candidates: [Rally]
                if let table {
                    candidates = try await PointDetector.findRallies(
                        source, duration: length, ranges: ranges, audio: audio, table: table
                    ) { [weak self] fraction in await self?.setProgress(0.25 + fraction * 0.75) }
                } else {
                    candidates = audio
                }
                try Task.checkCancellation()
                await self?.applyAnalysis(candidates, checkedVideo: table != nil)
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    private func applyAnalysis(_ candidates: [Rally], checkedVideo: Bool) {
        let kept = rallies.filter(\.keepsTimingOnAnalysis)
        let fresh = candidates.filter { candidate in
            !kept.contains { $0.start <= candidate.pointTime && candidate.pointTime <= $0.end }
        }
        recordEdit {
            rallies = (kept + fresh).sorted { $0.start < $1.start }
            if selection == nil { selectedID = rallies.first?.id }
            applyModeSelection()
            editorPane = supplementsScore && !rallies.isEmpty ? .scoreboard : .rallies
        }
        if checkedVideo {
            if candidates.isEmpty {
                status = "未检出完整轨迹或清晰击球声。可查看球台标记，或手动添加片段。"
            } else {
                let verified = fresh.count(where: \.visualVerified)
                status = "画面确认 \(verified) 段，另有 \(fresh.count - verified) 段声音候选待核对。"
            }
        } else if candidates.isEmpty {
            status = "没有找到清晰的击球声。可以提高灵敏度，或手动添加片段。"
        } else if clipMode == .highlights && !rallies.contains(where: { $0.isAutomatic && $0.included }) {
            status = "只找到短回合。可切换到「每个回合」，或手动勾选。"
        } else {
            status = "找到 \(fresh.count) 段候选。可逐段预览，再拖动剪点、拆分或合并。"
        }
        endOperation()
        if supplementsScore && showingEditor && !rallies.isEmpty {
            startSupplementScoring()
        }
    }

    func setClipMode(_ mode: ClipMode) {
        guard operation == nil, mode != clipMode else { return }
        recordEdit {
            clipMode = mode
            applyModeSelection()
        }
        if !rallies.isEmpty { status = "「\(mode.rawValue)」已勾选 \(includedCount) 段。" }
    }

    func resetModeSelection() {
        recordEdit { applyModeSelection() }
    }

    private func applyModeSelection() {
        if clipMode == .allRallies {
            for index in rallies.indices where rallies[index].isAutomatic {
                rallies[index].included = true
            }
            return
        }
        let top = Set(rallies.filter { $0.isAutomatic && $0.isHighlightCandidate }.sorted {
            $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score
        }.prefix(10).map(\.id))
        for index in rallies.indices where rallies[index].isAutomatic {
            rallies[index].included = top.contains(rallies[index].id)
        }
    }

    func selectAll() {
        let include = includedCount != rallies.count
        recordEdit {
            for index in rallies.indices { rallies[index].included = include }
        }
    }

    func toggle(_ id: UUID) {
        guard let index = rallies.firstIndex(where: { $0.id == id }) else { return }
        recordEdit { rallies[index].included.toggle() }
    }

    func select(_ rally: Rally) {
        selectedID = rally.id
        seek(to: rally.start)
    }

    func adjacentRally(offset: Int) -> Rally? {
        guard let index = rallies.firstIndex(where: { $0.id == selectedID }),
              rallies.indices.contains(index + offset) else { return nil }
        return rallies[index + offset]
    }

    func seek(to seconds: Double) {
        pausePlayback()
        position = min(duration, max(0, seconds))
        player.seek(to: time(position), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func preview(_ rally: Rally) {
        selectedID = rally.id
        playPreview(from: rally.start, to: rally.end)
    }

    func previewRange(_ range: AnalysisRange) {
        focusedRangeStart = range.id
        playPreview(from: range.start, to: range.end)
    }

    private func playPreview(from start: Double, to end: Double) {
        guard playbackReady else { return }
        pausePlayback()
        let request = UUID()
        previewRequest = request
        player.seek(to: time(start), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] success in
            Task { @MainActor in
                guard let self, self.previewRequest == request else { return }
                self.previewRequest = nil
                guard success else { return }
                self.previewEnd = end
                self.player.play()
            }
        }
    }

    func addManual() {
        guard showingEditor, source != nil else { return }
        let start = min(position, max(0, duration - min(1, duration)))
        let rally = Rally(start: start, end: min(duration, start + 6), score: 0, impulseCount: 0)
        recordEdit {
            rallies.append(rally)
            rallies.sort { $0.start < $1.start }
            selectedID = rally.id
            editorPane = .rallies
        }
        status = "已添加手动片段。拖动两个把手调整入点和出点。"
    }

    func setBoundary(start: Bool, to seconds: Double) {
        guard let rally = selection, seconds.isFinite else { return }
        let minimum = min(Rally.minimumLength, duration)
        let from = start ? max(0, min(seconds, rally.end - minimum)) : rally.start
        let to = start ? rally.end : min(duration, max(seconds, rally.start + minimum))
        trimRally(rally.id, to: AnalysisRange(start: from, end: to))
    }

    func trimRally(_ id: UUID, to bounds: AnalysisRange) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }),
              bounds.start >= 0, bounds.end <= duration,
              bounds.duration >= min(Rally.minimumLength, duration) - 0.000001,
              bounds.start != rallies[index].start || bounds.end != rallies[index].end else { return }
        recordEdit {
            rallies[index].start = bounds.start
            rallies[index].end = bounds.end
            rallies[index].timingEdited = true
            rallies.sort { $0.start < $1.start }
        }
    }

    func splitSelection() {
        guard let rally = selection, canSplitSelection else { return }
        let cut = position
        let pointIsInFirst = rally.pointTime <= cut
        var original = rally
        original.timingEdited = true
        if pointIsInFirst { original.end = cut } else { original.start = cut }
        let added = Rally(start: pointIsInFirst ? cut : rally.start,
                          end: pointIsInFirst ? rally.end : cut,
                          score: 0, impulseCount: 0, included: rally.included, timingEdited: true)
        recordEdit {
            rallies.removeAll { $0.id == rally.id }
            rallies.append(contentsOf: [original, added])
            rallies.sort { $0.start < $1.start }
            selectedID = pointIsInFirst ? added.id : original.id
        }
        status = "已在播放位置拆成两段。"
    }

    func mergeSelectionWithNext() {
        guard operation == nil, let current = selection, var next = adjacentRally(offset: 1) else { return }
        let nextID = next.id
        next.start = current.start
        next.end = max(current.end, next.end)
        next.included = current.included || next.included
        next.timingEdited = true
        recordEdit {
            scoreboard.removeReview(for: current)
            rallies.removeAll { $0.id == current.id || $0.id == nextID }
            rallies.append(next)
            rallies.sort { $0.start < $1.start }
            selectedID = nextID
        }
        status = "已和下一段合成一个回合。"
    }

    func deleteSelection() {
        guard let selectedID else { return }
        recordEdit {
            rallies.removeAll { $0.id == selectedID }
            self.selectedID = rallies.first?.id
        }
    }

    func showScoreboard(_ enabled: Bool) {
        recordEdit {
            scoreboard.enabled = enabled
            if !enabled { supplementsScore = false }
        }
    }

    func setSupplementScoring(_ enabled: Bool) {
        guard operation == nil, supplementsScore != enabled else { return }
        recordEdit {
            supplementsScore = enabled
            scoreboard.enabled = enabled
            if enabled && !rallies.isEmpty { editorPane = .scoreboard }
        }
        if enabled && !rallies.isEmpty { startSupplementScoring() }
    }

    private func startSupplementScoring() {
        if let scoringTable {
            detectWinners(table: scoringTable)
        } else {
            requestTableCalibration()
        }
    }

    func requestTableCalibration() {
        guard showingEditor, source != nil, operation == nil, !rallies.isEmpty,
              rallies.contains(where: {
                  !scoreboard.isNonPoint($0) && scoreboard.award(for: $0)?.automatic != false
              }) else { return }
        calibrationAction = .scorePoints
        calibrationRequest = UUID()
    }

    func requestCutCalibration() {
        guard showingEditor, source != nil, operation == nil, rangeStart == nil else { return }
        pausePlayback()
        calibrationAction = .cutRallies
        calibrationRequest = UUID()
    }

    func completeCalibration(_ table: TableCorners) {
        guard table.layout != nil else { return }
        switch calibrationAction {
        case .cutRallies:
            scoringTable = table
            analyze()
        case .scorePoints:
            detectWinners(table: table)
        }
    }

    func setOpeningScore(left: Int, right: Int, leftGames: Int = 0, rightGames: Int = 0) {
        recordEdit {
            scoreboard.openingScore = MatchScore(left: min(999, max(0, left)), right: min(999, max(0, right)),
                                                 leftGames: min(1, max(0, leftGames)),
                                                 rightGames: min(1, max(0, rightGames)))
        }
    }

    func setNonPoint(_ rally: Rally, ignored: Bool) {
        recordEdit { scoreboard.setNonPoint(rally, ignored: ignored) }
    }

    func setScoreboardNames(left: String, right: String) {
        let first = String(left.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        let second = String(right.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        recordEdit {
            scoreboard.leftName = first.isEmpty ? "选手 A" : first
            scoreboard.rightName = second.isEmpty ? "选手 B" : second
        }
    }

    func setScoreboardPosition(_ placement: ScoreboardPosition) {
        recordEdit { scoreboard.position = placement }
    }

    func setMatchFormat(_ format: MatchFormat) {
        recordEdit { scoreboard.format = format }
    }

    func adjustScore(left: Bool, by delta: Int) {
        player.pause()
        recordEdit { scoreboard.adjustPoint(for: left ? .left : .right, by: delta, at: position) }
    }

    func resetScore() {
        player.pause()
        recordEdit { scoreboard.resetPoints(at: position) }
    }

    func removeScore(_ cue: ScoreCue) {
        recordEdit { scoreboard.remove(cue) }
    }

    func markWinner(_ winner: MatchSide, for rally: Rally) {
        guard operation == nil else { return }
        recordEdit {
            scoreboard.enabled = true
            scoreboard.setWinner(winner, for: rally, automatic: false)
        }
    }

    func removeAward(_ award: PointAward) {
        recordEdit { scoreboard.removeAward(award.id) }
    }

    func detectWinners(table: TableCorners) {
        guard let source, operation == nil else { return }
        guard table.layout != nil else {
            status = "请沿球台边缘依次标记四个角。"
            return
        }
        let candidates = rallies.filter { !scoreboard.isNonPoint($0) && scoreboard.award(for: $0)?.automatic != false }
        guard !candidates.isEmpty else {
            status = rallies.isEmpty ? "先剪出回合，再开始自动判分。" : "当前回合已经全部确认。"
            return
        }
        player.pause()
        let length = duration
        scoringTable = table
        operation = "追踪回合末尾的球"
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let points = try await PointDetector.scan(source, duration: length, rallies: candidates, table: table) {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                try Task.checkCancellation()
                await self?.applyDetectedWinners(points)
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    private func applyDetectedWinners(_ points: [UUID: MatchSide]) {
        if points.isEmpty {
            status = "这些回合没看清球的落台和出界。可在「记分牌」里标记得分方。"
        } else {
            recordEdit {
                scoreboard.enabled = true
                scoreboard.applyInferred(points, to: rallies)
                editorPane = .scoreboard
            }
            let unresolved = rallies.count { !scoreboard.isReviewed($0) }
            status = "自动判分 \(points.count) 个回合，\(unresolved) 个待确认。"
        }
        endOperation()
    }

    func undoEdit() {
        guard canUndo, let previous = undoStack.popLast() else { return }
        redoStack.append(editSnapshot)
        restore(previous)
        status = "已撤销上一步。"
    }

    func redoEdit() {
        guard canRedo, let next = redoStack.popLast() else { return }
        undoStack.append(editSnapshot)
        restore(next)
        status = "已重做上一步。"
    }

    private struct EditSnapshot: Equatable {
        let rallies: [Rally]
        let selectedID: UUID?
        let ranges: [AnalysisRange]
        let rangeStart: Double?
        let focusedRangeStart: Double?
        let crop: FrameCrop
        let scoreboard: Scoreboard
        let pane: EditorPane
        let mode: ClipMode
        let supplementsScore: Bool
    }

    private var editSnapshot: EditSnapshot {
        EditSnapshot(rallies: rallies, selectedID: selectedID, ranges: analysisRanges,
                     rangeStart: rangeStart, focusedRangeStart: focusedRangeStart, crop: crop,
                     scoreboard: scoreboard, pane: editorPane, mode: clipMode,
                     supplementsScore: supplementsScore)
    }

    private func recordEdit(_ edit: () -> Void) {
        let before = editSnapshot
        edit()
        let after = editSnapshot
        guard before.rallies != after.rallies || before.ranges != after.ranges ||
                before.rangeStart != after.rangeStart || before.crop != after.crop ||
                before.scoreboard != after.scoreboard ||
                before.mode != after.mode || before.supplementsScore != after.supplementsScore else { return }
        undoStack.append(before)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ edit: EditSnapshot) {
        pausePlayback()
        rallies = edit.rallies
        selectedID = edit.selectedID
        analysisRanges = edit.ranges
        rangeStart = edit.rangeStart
        focusedRangeStart = edit.focusedRangeStart
        if crop != edit.crop {
            crop = edit.crop
            if showingEditor { updatePlaybackCrop() }
        }
        scoreboard = edit.scoreboard
        editorPane = edit.pane
        clipMode = edit.mode
        supplementsScore = edit.supplementsScore
    }

    func requestExport(_ mode: ExportMode) {
        guard showingEditor, operation == nil, includedCount > 0 else { return }
        if unconfirmedScores > 0 {
            pendingScoreExport = mode
        } else {
            chooseExportDestination(mode)
        }
    }

    func dismissScoreExport() { pendingScoreExport = nil }

    func reviewScoresBeforeExport() {
        dismissScoreExport()
        editorPane = .scoreboard
    }

    func chooseExportDestination(_ exportMode: ExportMode) {
        dismissScoreExport()
        if exportMode == .separate {
            chooseSeparateExportFolder()
            return
        }
        guard let source, operation == nil, includedCount > 0 else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let suffix = clipMode == .highlights ? "精彩球" : "全部回合"
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-\(suffix).mp4"
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in self?.export(to: destination, separate: false) }
        }
    }

    private func chooseSeparateExportFolder() {
        guard source != nil, operation == nil, includedCount > 0 else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        panel.message = "应用会在所选位置新建文件夹，把勾选的回合按录像顺序分别保存。"
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in self?.export(to: destination, separate: true) }
        }
    }

    private func export(to destination: URL, separate: Bool) {
        guard let source, operation == nil else { return }
        guard destination.standardizedFileURL.resolvingSymlinksInPath() !=
                source.standardizedFileURL.resolvingSymlinksInPath() else {
            errorMessage = "请选择其他文件名，避免覆盖原录像。"
            return
        }
        let selection = rallies
        let board = scoreboard
        let crop = crop
        player.pause()
        operation = separate ? "逐回合导出" : "导出 MP4"
        progress = 0
        status = ""
        exportedFile = nil
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let progress: @Sendable (Double) async -> Void = {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                let result: URL
                if separate {
                    result = try await ClipExporter.exportSeparate(
                        selection, source: source, to: destination, scoreboard: board, crop: crop, progress: progress
                    )
                } else {
                    try await ClipExporter.export(
                        selection, source: source, to: destination, scoreboard: board, crop: crop, progress: progress
                    )
                    result = destination
                }
                await self?.finishExport(result)
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    func cancel() { job?.cancel() }

    private func pausePlayback() {
        player.pause()
        previewEnd = nil
        previewRequest = nil
    }

    private func updatePlayhead(_ seconds: Double) {
        guard source != nil, seconds.isFinite else { return }
        position = min(duration, max(0, seconds))
        if let end = previewEnd, seconds >= end - 0.015 {
            seek(to: end)
        }
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60_000)
    }

    private func setProgress(_ fraction: Double) { progress = fraction }

    private func finishExport(_ destination: URL) {
        exportedFile = destination
        status = "已导出 \(destination.lastPathComponent)"
        endOperation()
    }

    private func finish(_ error: Error) {
        if error is CancellationError || Task.isCancelled {
            status = "操作已取消。"
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private func endOperation(_ error: Error? = nil) {
        if let error { finish(error) }
        operation = nil
        job = nil
    }
}

private final class PlayerTimeObservation {
    let player: AVPlayer
    let token: Any

    init(player: AVPlayer, token: Any) {
        self.player = player
        self.token = token
    }

    deinit { player.removeTimeObserver(token) }
}

import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

private let accent = Color(red: 0.082, green: 0.176, blue: 0.282)
private let studioBlue = Color(red: 0.12, green: 0.36, blue: 0.69)
private let gold = Color(red: 1, green: 0.827, blue: 0.471)
private let pointRed = Color(red: 0.74, green: 0.16, blue: 0.23)
private let stepFill = Color(red: 1, green: 0.68, blue: 0.61)
private let stepInk = Color(red: 0.40, green: 0.15, blue: 0.12)
private let stepOutline = Color(red: 0.73, green: 0.33, blue: 0.27)
private let steel = Color(red: 0.32, green: 0.42, blue: 0.53)
private let amberInk = Color(red: 0.49, green: 0.32, blue: 0.09)
private let canvas = Color(red: 0.949, green: 0.957, blue: 0.965)
private let panel = Color.white
private let line = Color(red: 0.85, green: 0.88, blue: 0.90)

private extension RallyLabelColor {
    var swatch: Color {
        switch self {
        case .yellow: gold
        case .blue: Color(red: 0.25, green: 0.58, blue: 0.89)
        case .green: Color(red: 0.25, green: 0.65, blue: 0.46)
        case .purple: Color(red: 0.64, green: 0.44, blue: 0.86)
        }
    }
}

private extension Rally {
    var markDescription: String {
        [starRating.map { "\($0) 星" }, labelColor.map { $0.rawValue + "标注" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private extension RallyReviewStep {
    var symbol: String {
        switch self {
        case .boundaries: "circle.dashed"
        case .winner, .lossStage: "circle.lefthalf.filled"
        case .complete: "checkmark.circle.fill"
        case .nonPoint: "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .boundaries: steel
        case .winner, .lossStage: amberInk
        case .complete: accent
        case .nonPoint: .secondary
        }
    }

    func title(for rally: Rally, noServe: Bool = false) -> String {
        if rally.excludedAsDuplicate { return "已排除重复" }
        if self == .boundaries { return rally.isAutomatic ? "自动候选 · 未核对" : "手动片段 · 未核对" }
        if self == .nonPoint { return noServe ? "无发球 · 不计分" : "已核对 · 不计分" }
        if self == .complete { return "人工已核对" }
        return rawValue
    }
}

private extension ReviewStroke {
    var pickerTitle: String {
        switch self {
        case .serve: "发球"
        case .receive: "接发球"
        case .third: "第三板"
        case .fourth: "第四板"
        case .later: "五板及以后"
        case .opponentServe, .opponentError, .unclear: rawValue
        }
    }
}

@main
struct RallyStudioApp: App {
    var body: some Scene {
        WindowGroup("88复盘台", id: "studio", for: URL.self) { $file in
            StudioWindow(file: $file)
        }
        .defaultSize(width: 1120, height: 720)
        .commands { StudioCommands() }
    }
}

// A window owns the entire editing session, including its player and analysis job.
private struct StudioWindow: View {
    @StateObject private var model = StudioModel()
    @Binding var file: URL?
    @Environment(\.openWindow) private var openWindow

    private var title: String {
        let name = model.projectTitle ?? "88复盘台"
        guard let operation = model.operation else {
            guard let source = model.source else { return name }
            let filename = source.lastPathComponent
            return name == source.deletingPathExtension().lastPathComponent || name == filename
                ? filename : "\(name) — \(filename)"
        }
        return "\(name) · \(operation) \(Int(model.progress * 100))%"
    }

    private func open(_ url: URL) {
        if model.operation != nil {
            openWindow(id: "studio", value: url)
        } else if url.pathExtension.lowercased() == "rallyproject" {
            model.openProject(url)
        } else {
            model.requestImport(url)
        }
    }

    var body: some View {
        StudioView(model: model, importer: $model.presentingImporter)
            .frame(minWidth: 900, minHeight: 600)
            .preferredColorScheme(.light)
            .navigationTitle(title)
            .background(StudioWindowReader(model: model))
            .focusedSceneObject(model)
            .onOpenURL(perform: open)
            .onChange(of: file, initial: true) {
                guard let url = file else { return }
                file = nil
                open(url)
            }
            .onReceive(model.objectWillChange) { _ in model.scheduleRecovery() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { note in
                guard let window = note.object as? NSWindow, window === model.projectWindow else { return }
                model.loadProjectHistory()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                model.saveRecovery()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let window = note.object as? NSWindow, window === model.projectWindow else { return }
                model.closeProjectWindow()
            }
    }
}

private struct StudioWindowReader: NSViewRepresentable {
    let model: StudioModel

    final class Reader: NSView {
        weak var model: StudioModel?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { model?.attachProjectWindow(window) }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.model = model
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}
}

private struct StudioCommands: Commands {
    @FocusedObject private var model: StudioModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建项目窗口") { openWindow(id: "studio") }
                .keyboardShortcut("n")
            Button("导入录像…") { model?.presentingImporter = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(model == nil || model?.operation != nil)
            Button("打开项目…") { model?.chooseProjectToOpen() }
                .keyboardShortcut("o")
                .disabled(model == nil || model?.operation != nil)
            Button("保存项目…") { model?.chooseProjectDestination() }
                .keyboardShortcut("s")
                .disabled(model?.source == nil || model?.operation != nil)
            Button("项目另存为…") { model?.chooseProjectDestination(saveAs: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model?.source == nil || model?.operation != nil)
            Button("裁剪并导出所选片段…") { model?.cropSelectedClip() }
                .keyboardShortcut("g", modifiers: [.option, .command])
                .disabled(model?.canCropSelectedClip != true)
            Button("返回导入页") { model?.returnToImport() }
                .disabled(model == nil || model?.page == .importVideo || model?.operation != nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销") { model?.undoEdit() }
                .keyboardShortcut("z")
                .disabled(model?.canUndo != true)
            Button("重做") { model?.redoEdit() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(model?.canRedo != true)
        }
    }
}

private struct StudioView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: StudioModel
    @Binding var importer: Bool
    @State private var confirmReanalysis = false
    @State private var confirmFullHighlightIndex = false
    @State private var quickOnReanalysis = true
    @State private var dropTargeted = false
    @State private var showingCalibration = false
    @State private var showingGameAudit = false
    @State private var showingSequence = false
    @State private var showingPointReasons = false
    @State private var showingMatchReview = false
    @State private var guided: GuidedReview?
    @State private var videoPad: Rally?
    @State private var pictureDraft: PicturePointDraft?
    @State private var hoverPoint: PicturePointDraft?
    @State private var hoveredWinner: MatchSide?
    @State private var reasonRailID: UUID?
    @State private var reasonTriggerID: UUID?
    @State private var reasonPinned = false
    @State private var pictureTrimID: UUID?
    @State private var keepPadOpen = false
    @AppStorage("review.compactPad") private var compactPad = true
    @State private var padAnchor = UnitPoint.center
    @State private var padPosition: ReviewStroke.CourtPosition?
    @State private var detailID: UUID?
    @State private var expandedTimeline = true
    @State private var rallyListCollapsed = false
    @State private var wideTimeline = false
    @State private var editingPins = false
    @State private var focusReview = false
    @State private var quickQueue: [UUID] = []
    @State private var checkingCuts: Double?
    @State private var doubtfulCutsOnly = false
    @State private var skippedCuts: Set<UUID> = []
    @State private var coverageReview: CoverageReviewSession?
    @State private var showMatchReviewAfterCoverage = false
    @State private var choosingSourceScore = false
    @State private var choosingAdditionalRange = false
    @State private var levelingDraft: Double?
    @State private var showingSteps = false
    @State private var showingBoardSettings = false
    @State private var previousTool: EditorPane = .rallies
    @State private var timelineSelection: AnalysisRange?
    @State private var knife: RallyKnife?
    private struct BetweenDraft {
        let gap: AnalysisRange
        let merge: StudioModel.MergePreview?
        let after: Int
        let previousID: UUID?
        let previousTime: Double
        let cutReview: Double?
        var bounds: AnalysisRange
        var fromPausedGap = false
        var review: StudioModel.JunctionReview?
        var returnReview: StudioModel.JunctionReview?
        var junction: StudioModel.TwoRallyPreview? { review?.draft }
        var scoring = StudioModel.MergeScoring()
        var insertion = StudioModel.InsertionDraft()
        var scoreTrack: StudioModel.JunctionReview.ScoreTrack? { merge?.scoreTrack(scoring, in: bounds) }
        var keepingFirst: Bool { scoring.keptID == merge?.first.id }
    }
    @State private var betweenDraft: BetweenDraft?
    @State private var splitDraft: StudioModel.TwoRallyPreview?
    private var activePair: StudioModel.TwoRallyPreview? { splitDraft ?? betweenDraft?.junction }
    @State private var splitFirst = true
    @State private var splitPlayback: StudioModel.TwoRallyPreview.Playback = .first
    @State private var mergeConfirmation: BetweenDraft?
    @State private var deletion: RallyDeletion?

    private struct RallyDeletion {
        let ids: Set<UUID>
        let confirmed: Set<UUID>
        let junction: StudioModel.TwoRallyPreview?
        let number: Int?

        var title: String {
            if let number { return "删除第 \(number) 球？" }
            return "删除选中的 \(ids.count) 个回合？"
        }
    }

    private func requestDeletion(_ ids: Set<UUID>, junction: StudioModel.JunctionReview? = nil) {
        guard !ids.isEmpty, model.operation == nil else { return }
        model.pausePlayback()
        let confirmed = Set(model.scoreboard.awards.lazy.filter { !$0.automatic && ids.contains($0.id) }.map(\.id))
        let number = junction.map { $0.groups[$0.index].number + (ids.contains($0.draft.clip.id) ? 0 : 1) }
        let batch = RallyDeletion(ids: ids, confirmed: confirmed, junction: junction?.draft, number: number)
        if ids.count == 1, let clip = model.rallies.first(where: { ids.contains($0.id) }),
           model.canDeleteImmediately(clip) {
            deleteRallies(batch, confirmed: false)
        } else {
            deletion = batch
        }
    }

    private func deleteRallies(_ batch: RallyDeletion, confirmed: Bool) {
        if let pair = batch.junction {
            guard splitDraft == nil, let review = betweenDraft?.review, review.draft == pair,
                  let id = batch.ids.first, let result = review.deleting(id, in: model, confirmed: confirmed) else { return }
            revealNewRally()
            if let resumed = result.review {
                showJunction(resumed)
            } else {
                betweenDraft = nil
                model.select(result.survivor)
            }
        } else {
            model.deleteRallies(batch.ids)
        }
        timelineSelection = nil
        selectedRallyIDs = []
        rallySelectionAnchor = nil
        deletion = nil
    }

    @State private var trimViewport = TrimViewport()
    @State private var showingClipSettings = false
    @AppStorage("review.showStrokeInList") private var showStrokeInList = true
    private var narrowRallyList: Bool { ledgerWidth < 325 }
    @State private var ledgerWidth: CGFloat = 380
    @State private var hoveredLedgerRow: RallyListRow.ID?
    @State private var compactReviewTools = false
    @State private var hoveredBoundary: RallyListRow.ID?
    @State private var reasonShortcuts: RallyListRow.ID?
    @AppStorage("workspaceSidebarWidth") private var sidebarWidth = 0.0
    @AppStorage("workspaceEditTrackHeight") private var editTrackHeight = 84.0
    @AppStorage("workspaceTrimTrackHeight") private var trimTrackHeight = 33.0
    @AppStorage("workspaceGameTrackHeight") private var gameTrackHeight = 32.0
    @AppStorage("workspaceRallyListHeight") private var rallyListHeight = 0.0
    @State private var showingDetectionSettings = false
    @State private var highlightPicks = HighlightPicks()
    @State private var showingExportPicker = false
    @State private var showingShareExport = false
    @State private var projectSearch = ""
    @AppStorage("pinnedRallyProjects") private var pinnedRallyProjects = ""
    @State private var showsSourceClock = false
    @State private var queuedClipExport: CroppedClipExportRequest?
    @State private var techniquePicker: TechniquePicker?
    @State private var editingRallyScore: UUID?
    @State private var showingProfiles = false
    @State private var showingServeLibrary = false
    @State private var showingHighlightLibrary = false
    @State private var queuedHighlightExport: [HighlightLibraryClip] = []
    @State private var serveStudyRequest: ServeStudyRequest?
    @State private var montageRequest: MontageRequest?
    @State private var queuedMontage: (id: URL, items: [TechniqueMontageItem])?
    @State private var serveReviewRequest: ServeReviewRequest?
    @State private var framingRequest: FramingRequest?
    @State private var queuedExport: (ExportMode, Set<UUID>?)?
    @State private var projectRename: ProjectRenameRequest?

    private struct ProjectRenameRequest: Identifiable {
        let id: URL
        let title: String
        let filename: String
    }

    private func renameCurrentProject() {
        guard model.operation == nil, let id = model.currentProjectHistoryID,
              let title = model.projectTitle, let source = model.source else { return }
        model.pausePlayback()
        projectRename = ProjectRenameRequest(id: id, title: title, filename: source.lastPathComponent)
    }

    private struct ServeStudyRequest: Identifiable {
        let id: URL
        let clips: [ServeStudyClip]
        let settings: ServeStudySettings
    }

    private struct MontageRequest: Identifiable {
        let id: URL
        let candidates: [TechniqueMontageCandidate]
        let items: [TechniqueMontageItem]
    }

    private enum TechniquePicker: Equatable {
        case stroke(UUID), reason(UUID)
    }

    private struct ServeReviewRequest: Identifiable {
        let id: UUID
    }

    private struct CroppedClipExportRequest {
        let clip: ClipCropDraft
        let format: CroppedClipFormat
    }

    private var workspaceContent: some View {
        VStack(spacing: 0) {
            if !inFocus {
                toolbar
                Divider().overlay(line)
            }
            if !inFocus && model.offersOpeningCheck {
                HStack(spacing: 8) {
                    Label("旧版声音识别结果", systemImage: "waveform")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Button("补查开局") {
                        selectedRallyFilter = .highlight(.all)
                        model.checkOpenings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.operation != nil || model.rangeStart != nil)
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(gold.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 16).padding(.top, 10)
            }
            Group {
                if model.page == .importVideo {
                    importPane
                } else {
                    workspace
                }
            }
            .padding(inFocus ? 8 : 16)
            if !inFocus {
                Divider().overlay(line)
                footer
            }
        }
        .onChange(of: model.analysisRanges) {
            highlightPicks = HighlightPicks()
            listGameIDs = nil
            betweenDraft = nil
            splitDraft = nil
            guided = nil
            exportPicks = nil
            timelineSelection = nil
            selectedRallyIDs = []
            rallySelectionAnchor = nil
            resetCoverageReview()
        }
        .onChange(of: timelineSelection != nil) {
            if timelineSelection != nil {
                exportPicks = nil
                selectedRallyIDs = []
                rallySelectionAnchor = nil
            }
        }
        .onChange(of: model.editorPane) {
            betweenDraft = nil
            splitDraft = nil
            if model.editorPane != .rallies { guided = nil; videoPad = nil; editingPins = false }
            exportPicks = nil
            if model.editorPane == .scope { timelineSelection = nil }
        }
        .onChange(of: model.operation) { if model.operation != nil { guided = nil; betweenDraft = nil; splitDraft = nil } }
        .onChange(of: model.clipMode) { guided = nil; betweenDraft = nil; splitDraft = nil }
        .onChange(of: exportPicks != nil) { if exportPicks != nil { betweenDraft = nil; splitDraft = nil } }
    }

    private var exportPresentations: some View {
        workspaceContent
        .sheet(isPresented: $showingExportPicker, onDismiss: {
            if let (mode, ids) = queuedExport {
                queuedExport = nil
                model.requestExport(mode, ids: ids)
            }
        }) {
            ExportClipsPicker(model: model, initialFilter: selectedRallyFilter ?? .highlight(.all)) { mode, ids in
                queuedExport = (mode, ids)
                showingExportPicker = false
            }
        }
        .sheet(isPresented: $showingShareExport, onDismiss: {
            if let (mode, ids) = queuedExport {
                queuedExport = nil
                model.requestExport(mode, ids: ids)
            }
        }) {
            ShareExportPane(model: model) { mode, ids in
                queuedExport = (mode, ids)
                showingShareExport = false
            }
        }
    }

    private var playbackWorkspace: some View {
        exportPresentations
        .background(canvas)
        .background(StudioKeyboard(handle: handleWorkspaceKey))
        .contentShape(Rectangle())
        .tint(accent)
        .onChange(of: model.playbackID) {
            expandedTimeline = true
            rallyListCollapsed = false
            wideTimeline = false
        }
        .onChange(of: model.source) { _, _ in
            showingSequence = false
            showsSourceClock = false
            trimViewport = TrimViewport()
        }
        .onChange(of: usesTrimTimeline) { _, visible in
            if !visible { trimViewport = TrimViewport() }
        }
        .onChange(of: model.page) { _, _ in showsSourceClock = false }
        .onChange(of: guided != nil) { if guided == nil { focusReview = false } }
        .onChange(of: videoPad) { if videoPad == nil { editingPins = false; keepPadOpen = false } }
        .onChange(of: canUsePointPad) {
            if !canUsePointPad { videoPad = nil; editingPins = false }
        }
        .onChange(of: activePair.map { model.isCurrentPair($0) }) { _, valid in
            if valid == false {
                splitDraft = nil
                if betweenDraft?.junction != nil { betweenDraft = nil }
            }
        }
        .onChange(of: model.selectedID) { _, id in
            if id != nil { betweenDraft = nil }
            if videoPad?.id != id { videoPad = nil }
            if hoverPoint?.clipID != id { hoverPoint = nil; hoveredWinner = nil }
            if pictureDraft?.clipID != id { pictureDraft = nil }
            if reasonRailID != id { reasonRailID = nil; reasonPinned = false }
            if reasonTriggerID != id { reasonTriggerID = nil }
            padPosition = nil
            editingPins = false
            if detailID != id { detailID = nil }
            if id == nil { showingSequence = false }
            if quickQueue.first != id { quickQueue = [] }
            if let step = guided?.current, step.rallyID != id { guided = nil }
        }
    }

    private var reviewWorkspace: some View {
        playbackWorkspace
        .onChange(of: model.reviewGame.id) { _, id in
            betweenDraft = nil
            splitDraft = nil
            if checkingCuts != id { checkingCuts = nil }
            if listGameIDs == nil { exportPicks = nil }
            if guided?.game != id { guided = nil }
        }
        .onChange(of: model.coverageReviewReady) { _, value in
            guard value != nil else { return }
            // Keep the timeline and list visible. Gap repair remains available
            // from the audit list without making it a mandatory first step.
            quickQueue = []
            resetCoverageReview()
            let game = model.reviewGame
            if model.operation == nil, !model.pendingCuts(in: game).isEmpty {
                startCutReview(game)
            }
        }
        .onChange(of: model.matchReviewFinished) { _, value in
            checkingCuts = nil
            guard value != nil else { return }
            quickQueue = []
            resetCoverageReview()
            showingMatchReview = true
        }
        .sheet(isPresented: $showingMatchReview) {
            MatchReviewPanel(model: model, reviewCuts: { report in
                showingMatchReview = false
                selectedRallyFilter = .highlight(.all)
                model.editorPane = .rallies
                model.showReviewGame(report.game.id)
                if !report.findings.isEmpty {
                    showMatchReviewAfterCoverage = true
                    coverageReview = CoverageReviewSession([(report.game, report.findings)])
                } else if !report.pendingCuts.isEmpty {
                    startCutReview(report.game)
                }
            }, reviewPoints: { report in
                showingMatchReview = false
                startGuided(report.game)
            }, close: { showingMatchReview = false })
        }
        .onChange(of: model.currentProjectHistoryID) {
            highlightPicks = HighlightPicks()
            listGameIDs = nil
            betweenDraft = nil
            splitDraft = nil
            guided = nil
            exportPicks = nil
            checkingCuts = nil
            quickQueue = []
            trimViewport = TrimViewport()
            selectedRallyIDs = []
            rallySelectionAnchor = nil
            deletion = nil
            timelineSelection = nil
            resetCoverageReview()
        }
        .onChange(of: model.page) {
            if !model.showingEditor {
                betweenDraft = nil
                splitDraft = nil
                exportPicks = nil
                checkingCuts = nil
                guided = nil
                quickQueue = []
                timelineSelection = nil
                resetCoverageReview()
            }
        }
    }

    private var importWorkspace: some View {
        reviewWorkspace
        .fileImporter(isPresented: $importer, allowedContentTypes: [.movie]) { result in
            switch result {
            case .success(let url): model.requestImport(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog("这段录像用于什么？", isPresented: Binding(
            get: { model.videoAwaitingMode != nil },
            set: { if !$0 { model.videoAwaitingMode = nil } }
        ), titleVisibility: .visible, presenting: model.videoAwaitingMode) { url in
            Button("剪精彩视频") { model.importMode = .highlights; model.requestImport(url) }
            Button("分析比赛") { model.importMode = .allRallies; model.requestImport(url) }
        }
        .onDrop(of: [FileDrop.type], isTargeted: $dropTargeted, perform: importDrop)
        .sheet(isPresented: $choosingSourceScore) { SourceScorePicker(model:model) }
        .sheet(item: $model.clipExportDraft, onDismiss: {
            guard let request = queuedClipExport else { return }
            queuedClipExport = nil
            model.saveCroppedClip(request.clip, as: request.format, reopenOnCancel: true)
        }) { clip in
            ClipRangeCropSheet(clip: clip, exportMP4: { queuedClipExport = CroppedClipExportRequest(clip: $0, format: .mp4) }) {
                queuedClipExport = CroppedClipExportRequest(clip: $0, format: .gif)
            }
        }
        .sheet(isPresented: $showingProfiles) { PlayerProfilesPanel(model: model) }
        .sheet(item: $projectRename) { request in
            ProjectRenameSheet(title: request.title, filename: request.filename) { name in
                try model.renameProject(name, historyID: request.id)
            }
        }
        .sheet(item: $framingRequest) { request in
            if let source = model.source { FramingSheet(model: model, request: request, source: source) }
        }
    }

    private var studyWorkspace: some View {
        importWorkspace
        .sheet(isPresented: $showingHighlightLibrary, onDismiss: {
            let selected = queuedHighlightExport
            queuedHighlightExport = []
            if !selected.isEmpty { model.requestHighlightLibraryExport(selected) }
        }) {
            HighlightLibraryPane(model: model) { selected in
                queuedHighlightExport = selected
                showingHighlightLibrary = false
            }
        }
        .sheet(isPresented: $showingServeLibrary) {
            ServeLibraryPane(samples: model.serveLibrarySamples(), groups: model.libraryReviewGroups())
        }
        .sheet(item: $serveStudyRequest) { request in
            ServeStudyPane(title: model.projectTitle ?? "比赛项目", board: model.scoreboard,
                           clips: request.clips, settings: request.settings) {
                model.setServeStudy($0, projectID: request.id)
            }
        }
        .sheet(item: $montageRequest, onDismiss: {
            guard let queued = queuedMontage else { return }
            queuedMontage = nil
            model.requestMontageExport(queued.items, projectID: queued.id)
        }) { request in
            TechniqueMontagePane(candidates: request.candidates, items: request.items, board: model.scoreboard, rallies: model.rallies, save: {
                model.setTechniqueMontage($0, projectID: request.id)
            }, export: { items in
                queuedMontage = (request.id, items)
                montageRequest = nil
            })
        }
        .sheet(item: $serveReviewRequest) { request in
            if let rally = model.rallies.first(where: { $0.id == request.id }),
               let sample = model.servePlaybackSample(for: rally) {
                ServeReceiveForm(sample: sample, left: model.scoreboard.leftName, right: model.scoreboard.rightName) { note in
                    model.setServeReceiveNote(note, for: rally)
                }
            }
        }
    }

    var body: some View {
        calibratedWorkspace
            .confirmationDialog(deletion?.title ?? "删除回合？", isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), titleVisibility: .visible, presenting: deletion) { batch in
                let unscored = batch.ids.subtracting(batch.confirmed)
                if !batch.confirmed.isEmpty && !unscored.isEmpty {
                    Button("只删除未确认比分的 \(unscored.count) 球") {
                        deleteRallies(RallyDeletion(ids: unscored, confirmed: [], junction: nil, number: nil), confirmed: true)
                    }
                }
                Button(batch.confirmed.isEmpty ? "删除 \(batch.ids.count) 个回合" : "连同 \(batch.confirmed.count) 条已确认比分一起删除",
                       role: .destructive) { deleteRallies(batch, confirmed: true) }
                Button("取消", role: .cancel) { deletion = nil }
            } message: { batch in
                if let pair = batch.junction {
                    let award = batch.ids.contains(pair.clip.id) ? pair.award : pair.followingAward
                    if award != nil {
                        Text("这球的得分、记分时间和原因会一起删除。其他回合不变，可撤销。")
                    } else {
                        Text("将移除这球和它的剪辑标记，原录像和其他回合不变。可撤销。")
                    }
                } else {
                    Text("涉及 \(batch.confirmed.count) 条已确认比分。原录像不变，可按 ⌘Z 一次撤销。")
                }
            }
    }

    private var workflowDialogs: some View {
        studyWorkspace
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(accent, lineWidth: 2)
                    .allowsHitTesting(false).padding(5)
            }
        }
        .alert("无法完成操作", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog("合并这两个已计分回合？", isPresented: Binding(
            get: { mergeConfirmation != nil },
            set: { if !$0 { mergeConfirmation = nil } }
        ), titleVisibility: .visible, presenting: mergeConfirmation) { draft in
            Button(draft.keepingFirst ? "合并并保留前一分" : "合并并保留后一分", role: .destructive) {
                finishRallyMerge(draft)
                mergeConfirmation = nil
            }
            Button("取消", role: .cancel) { mergeConfirmation = nil }
        } message: { draft in
            Text(draft.keepingFirst ? "将删除后一球的得分和原因，保留前一分及预览中的记分时间。" :
                                      "将删除前一球的得分和原因，保留后一分及预览中的记分时间。")
        }
        .confirmationDialog("重新分析会替换自动检测的候选回合", isPresented: $confirmReanalysis) {
            Button("重新分析") { model.analyze(quickHighlights: quickOnReanalysis) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会保留手动调整的片段，也会跳过你已经删掉的误识别片段。")
        }
        .confirmationDialog(model.analysisRanges.isEmpty ? "预扫原片全长？" : "预扫已选片段？",
                            isPresented: $confirmFullHighlightIndex, titleVisibility: .visible) {
            Button("开始预扫") { model.prepareHighlightIndex() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.analysisRanges.isEmpty
                 ? "预扫整段录像，画面扫描可重复使用。"
                 : "将预扫已选的 \(model.analysisRanges.count) 段，画面扫描可重复使用。")
        }
    }

    private var calibratedWorkspace: some View {
        workflowDialogs
        .onChange(of: model.calibrationRequest) { _, request in
            if request != nil { showingCalibration = true }
        }
        .sheet(isPresented: $showingCalibration) {
            if let source = model.source, let clock = VideoRangeClock(model.calibrationFrameRanges) {
                TableCalibrationSheet(source: source, clock: clock, position: model.position,
                                      previous: model.scoringTable, turns: model.scoreboard.turns,
                                      action: model.calibrationAction, scopeLabel: model.frameSelectionLabel,
                                      start: model.completeCalibration)
            }
        }
    }

    private func revealNewRally() {
        timelineSelection = nil
        selectedRallyIDs.removeAll()
        rallySelectionAnchor = nil
        selectedRallyFilter = .highlight(.all)
    }

    private func closeKnife() {
        model.pausePlayback()
        knife = nil
    }

    private func commitKnife() {
        guard let range = knife?.range, knife?.problem(model) == nil else { return }
        model.pausePlayback()
        if model.addManual(in: range) {
            knife = nil
            revealNewRally()
        }
    }

    private func previewKnife() {
        if model.isPlaying { model.pausePlayback() }
        else if let range = knife?.range, model.canInsertRally(in: range) {
            model.previewTimelineRange(range)
        } else if let start = knife?.start, model.position >= start {
            model.playPreview(from: model.position, to: model.gameRange(model.reviewGame).end)
        } else { model.togglePlayback() }
    }

    private func quickAddRally() {
        if let draft = betweenDraft {
            guard draft.merge == nil, draft.junction == nil else { return }
            guard model.confirmInsertion(in: draft.bounds, draft: draft.insertion, from: draft.returnReview,
                                         continuingGap: draft.fromPausedGap ? draft.gap : nil) else { return }
            finishBetweenEdit(draft.returnReview, result: model.selection)
            return
        }
        if let gap = model.currentGap {
            beginGapInsertion(gap)
            return
        }
        let added = timelineSelection.map { model.addManual(in: $0) } ?? model.addManual()
        if added { revealNewRally() }
    }

    // Gap previews and selected ranges already have their own insertion actions.
    private var needsQuickAdd: Bool {
        splitDraft == nil && betweenDraft == nil && model.currentGap == nil && timelineSelection == nil &&
        (!showsEditingTimeline || model.foldedRallyClock != nil)
    }

    private var addRallyButton: some View {
        QuickAddRallyButton(model: model, action: quickAddRally)
    }

    private func handleWorkspaceKey(_ key: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !choosingSourceScore, !showingBoardSettings, !showingSteps, !showingCalibration, !showingExportPicker, !showingShareExport, !showingProfiles, !showingGameAudit, !showingMatchReview, !showingClipSettings, !showingDetectionSettings, !importer,
              framingRequest == nil, model.clipExportDraft == nil, !showingServeLibrary, serveReviewRequest == nil, serveStudyRequest == nil,
              projectRename == nil, montageRequest == nil, mergeConfirmation == nil, deletion == nil, !confirmReanalysis, !confirmFullHighlightIndex, model.errorMessage == nil,
              model.pendingScoreExport == nil, model.operation == nil else { return false }
        let rallyTools = model.showingEditor && model.editorPane == .rallies && coverageReview == nil && !showingSequence
        if let draft = activePair {
            switch key {
            case 53: cancelSplit()
            case 49: playSplit(draft, part: splitPlayback)
            case 123, 124:
                let edge = splitFirst ? draft.firstEnd : draft.secondStart
                let updated = draft.moving(first: splitFirst, to: edge + (key == 123 ? -model.frameStep : model.frameStep))
                adjustSplit(updated, first: splitFirst, preview: false)
            default: return false
            }
            return true
        }
        if let draft = betweenDraft, rallyTools {
            switch key {
            case 53: cancelBetweenPreview()
            case 49: toggleBetweenPreview(draft.bounds)
            case 0, 36, 76:
                // A merge requires an explicit click, never an add-rally shortcut.
                if draft.merge == nil && draft.insertion.score == nil && draft.insertion.server == nil && draft.returnReview?.draft.hasChanges != true { quickAddRally() }
            case 123, 124:
                let delta = modifiers.contains(.shift) ? 1 : model.frameStep
                model.seek(to: min(draft.gap.end, max(draft.gap.start, model.position + (key == 123 ? -delta : delta))))
            default: return false
            }
            return true
        }
        if rallyTools, let gap = model.currentGap {
            switch key {
            case 53: model.pausePlayback()
            case 49: model.toggleGapPreview(gap)
            case 0: beginGapInsertion(gap)
            case 123, 124:
                let delta = modifiers.contains(.shift) ? 1 : model.frameStep
                model.movePlayhead(by: key == 123 ? -delta : delta)
            default: return false
            }
            return true
        }
        if knife != nil {
            switch key {
            case 53: closeKnife()
            case 34, 31:
                model.pausePlayback()
                knife?.mark(model.position, start: key == 34)
            case 49: previewKnife()
            case 36, 76: commitKnife()
            case 123, 124:
                let step = modifiers.contains(.shift) ? 1 : model.frameStep
                model.movePlayhead(by: key == 123 ? -step : step)
            default: return false
            }
            return true
        }
        if exportPicks != nil {
            if key == 53 { exportPicks = nil; return true }
            guard [49, 123, 124].contains(key) else { return false }
        }
        if rallyTools, key == 53, hoverPoint != nil || pictureDraft != nil || reasonRailID != nil, videoPad == nil {
            closeReasonRail()
            return true
        }
        if rallyTools, key == 53, inFocus { focusReview = false; return true }
        if editingPins { return false }
        if rallyTools, [5, 15, 16, 17, 36, 38, 40, 76].contains(key), pointPadKey(key) { return true }
        if let session = guided, rallyTools {
            if key == 18 || key == 19 {
                guard case .score = session.current, let clip = model.selection else { return false }
                guidedPoint(clip, winner: key == 18 ? .left : .right, reason: nil)
                return true
            }
            if key == 53 { leaveGuide(); return true }
            if session.reasonsOnly || session.current?.rallyID == nil {
                guard [123, 124, 49].contains(key) else { return false }
            }
        }
        if let command = TrimShortcut(key, modifiers: modifiers) {
            guard model.playbackReady else { return false }
            if usesTrimTimeline { applyTrimShortcut(command) }
            else if rallyTools, case let .locate(start) = command { model.locateRallyEdge(start: start) }
            else { return false }
            return true
        }
        if rallyTools, checkingCuts == model.reviewGame.id, model.clipMode == .allRallies,
           timelineSelection == nil, selectedRallyIDs.count <= 1, let clip = model.selection,
           model.pendingCuts(in: model.reviewGame).contains(clip) {
            if key == 8 { decideCut(.keep, clip); return true }
            if key == 7 { decideCut(.discard, clip); return true }
        }
        switch key {
        case 125, 126:
            guard rallyTools, modifiers.isEmpty, model.playbackReady, guided == nil,
                  checkingCuts == nil, pictureDraft == nil, pictureTrimID == nil, videoPad == nil,
                  editingRallyScore == nil, timelineSelection == nil, selectedRallyIDs.count <= 1 else { return false }
            navigateRallies(previous: key == 126)
        case 18, 19:
            guard rallyTools, let clip = model.selection, quickQueue.first == clip.id,
                  model.clipMode == .allRallies, selectedRallyIDs.count <= 1 else { return false }
            submitQuick(clip, winner: key == 18 ? .left : .right, reason: nil)
        case 0, 8:
            guard rallyTools, selectedRallyIDs.count <= 1 else { return false }
            if key == 0 { quickAddRally() }
            else if timelineSelection == nil, let clip = model.selection, !clip.excludedAsDuplicate,
                    model.reviewStep(for: clip) == .boundaries { model.confirmBoundaries(for: clip) }
            else { return false }
        case 123, 124:
            guard model.playbackReady, model.page != .importVideo else { return false }
            let interval = modifiers.contains(.shift) ? 1 : model.frameStep
            if usesTrimTimeline { trimViewport.followsPlayhead = true }
            model.movePlayhead(by: key == 123 ? -interval : interval)
        case 49:
            guard model.playbackReady, model.page != .importVideo else { return false }
            if model.currentGap == nil, hasPictureTransport, let clip = model.selection,
               model.pictureRally?.id == clip.id {
                model.toggleRallyPlayback(clip)
            } else {
                model.togglePlayback()
            }
        case 34, 31:
            guard model.playbackReady else { return false }
            let start = key == 34
            if usesTrimTimeline { setSelectionBoundary(start: start) }
            else if rallyTools { model.setRallyEdgeAtPlayhead(start: start) }
            else { return false }
        case 1:
            guard rallyTools, model.canSplitSelection else { return false }
            beginSplit()
        case 51, 117:
            if let range = timelineSelection {
                let ids = model.rallyIDs(inside: range)
                if ids.isEmpty { timelineSelection = nil }
                else { requestDeletion(ids) }
            } else if rallyTools, selectedRallyIDs.count > 1 {
                requestDeletion(selectedRallyIDs)
            } else {
                guard !showingSequence, coverageReview == nil, model.showingEditor, model.editorPane != .scope,
                      let clip = model.selection else { return false }
                requestDeletion([clip.id])
            }
        default: return false
        }
        return true
    }

    private func applyTrimShortcut(_ shortcut: TrimShortcut) {
        guard model.playbackReady, model.operation == nil else { return }
        let visible = trimViewport.visible(duration: model.duration)
        switch shortcut {
        case .pan(let direction):
            if trimViewport.pan(by: direction * visible.duration / 2, duration: model.duration), model.isPlaying {
                model.pausePlayback()
            }
        case .zoom(let factor):
            let anchor = trimViewport.anchor(at: model.position, duration: model.duration)
            trimViewport.show(span: visible.duration * factor, anchor: anchor, duration: model.duration)
        case .locate(let start):
            guard !choosingAdditionalRange, start || model.rangeStart == nil else { return }
            let focused = model.focusedAnalysisRange
            let time = start ? (model.rangeStart ?? focused?.start ?? 0) : (focused?.end ?? model.duration)
            trimViewport.followsPlayhead = true
            model.seek(to: time)
            trimViewport.show(span: min(visible.duration, 12), anchor: time, duration: model.duration)
        case .whole:
            trimViewport = TrimViewport()
        }
    }

    private func requestRallyMerge(_ selected: Set<UUID>? = nil) {
        guard let preview = model.mergePreview(selected ?? model.mergeSelectionIDs),
              let index = model.visibleRallies.firstIndex(where: { $0.id == preview.first.id }) else { return }
        beginBetweenPreview(preview.span, after: index + 1, merge: preview)
    }

    private func currentMerge(_ draft: BetweenDraft) -> Bool {
        guard let preview = draft.merge, let active = betweenDraft else { return false }
        return active.merge == preview && active.bounds == draft.bounds && active.scoring == draft.scoring &&
            model.mergePreview(preview.ids) == preview
    }

    private func confirmRallyMerge(_ draft: BetweenDraft) {
        guard currentMerge(draft), let preview = draft.merge else { return }
        if preview.requiresChoice {
            guard draft.scoreTrack != nil else { return }
            model.pausePlayback()
            mergeConfirmation = draft
        } else { finishRallyMerge(draft) }
    }

    private func finishRallyMerge(_ draft: BetweenDraft) {
        guard currentMerge(draft), let preview = draft.merge else { return }
        let review = draft.returnReview
        if let review, !model.isCurrentPair(review.draft) { return }
        guard let joined = model.confirmMerge(preview, bounds: draft.bounds, score: draft.scoring) else { return }
        exportPicks = nil
        pictureDraft = nil
        videoPad = nil
        if draft.cutReview == model.reviewGame.id {
            betweenDraft = nil
            revealNewRally()
            checkingCuts = draft.cutReview
            continueCutReview(model.reviewGame, after: joined.start)
        } else {
            finishBetweenEdit(review, result: joined, merged: true)
        }
    }

    private func finishBetweenEdit(_ review: StudioModel.JunctionReview?, result: Rally?, merged: Bool = false) {
        betweenDraft = nil
        revealNewRally()
        guard let result else { return }
        if let resumed = review?.resuming(after: result, in: model) {
            showJunction(resumed)
        } else if merged {
            model.preview(result)
        }
    }

    @ViewBuilder private func mergePickedButton(_ ids: Set<UUID>) -> some View {
        if ids.count == 2 && model.mergePair(ids) != nil {
            Button("合并为一球") { requestRallyMerge(ids) }
                .fixedSize().help("在画面下方调整合并范围，预览后确认")
        }
    }

    private func importDrop(_ providers: [NSItemProvider]) -> Bool {
        guard model.operation == nil,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(FileDrop.type) })
        else { return false }

        Task {
            do {
                let file = try await FileDrop.resolve(provider)
                if file.pathExtension.lowercased() == "rallyproject" { model.openProject(file) }
                else { model.requestImport(file) }
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
        return true
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if model.page != .importVideo {
                Button { model.goBack() } label: {
                    Label(backTitle, systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.operation != nil)
            }
            StudioStepIndicator(current: model.page, expanded: $showingSteps)
            if model.page != .importVideo {
                HStack(spacing: 4) {
                    Button { model.undoEdit() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }
                        .disabled(!model.canUndo)
                        .help("撤销上一步（⌘Z）")
                    Button { model.redoEdit() } label: { Label("重做", systemImage: "arrow.uturn.forward") }
                        .disabled(!model.canRedo)
                        .help("重做（⇧⌘Z）")
                }
                .labelStyle(.iconOnly)
            }
            Spacer()
            Menu {
                Button("新建项目窗口") { openWindow(id: "studio") }
                if model.page != .importVideo {
                    Button("返回项目首页") { model.returnToImport() }
                        .keyboardShortcut("h", modifiers: [.command, .shift])
                }
                Menu("最近项目") {
                    ForEach(orderedProjects.prefix(12)) { item in
                        let suffix = item.ranges.first.map { " · " + formatTime($0.start) } ?? ""
                        Button(item.title + suffix) { model.openProject(item.id, recovering: true) }
                    }
                    if model.recentProjects.count > 12, model.page != .importVideo {
                        Divider()
                        Button("查看全部项目") { model.returnToImport() }
                    }
                }
                .disabled(model.recentProjects.isEmpty)
                Button("打开项目…") { model.chooseProjectToOpen() }
                Button("保存项目…") { model.chooseProjectDestination() }
                    .disabled(model.source == nil)
                if model.showingEditor {
                    Button("从副本补入本局发球和得分…") { model.chooseReviewedCopy() }
                        .disabled(model.operation != nil)
                }
                Button("重命名项目…", action: renameCurrentProject)
                    .disabled(model.currentProjectHistoryID == nil || model.operation != nil)
                Button("另存为…") { model.chooseProjectDestination(saveAs: true) }
                    .disabled(model.source == nil)
                Divider()
                if model.page != .importVideo {
                    Button("从录像新建项目…") { importer = true }
                }
                Button("比赛与选手资料…") { showingProfiles = true }
                    .disabled(model.source == nil)
                Button("精彩球库…") { openHighlightLibrary() }
                Button("发球库…") {
                    model.pausePlayback()
                    showingServeLibrary = true
                }
                Button("发接发对比…") { openServeStudy() }
                    .disabled(model.rallies.isEmpty)
                if model.showingEditor && model.clipMode == .highlights {
                    Button(model.analysisRanges.isEmpty ? "预扫原片全长…" : "预扫已选片段…") { confirmFullHighlightIndex = true }
                        .disabled(model.rangeStart != nil)
                }
                if model.page != .importVideo {
                    Button("恢复默认布局") { resetWorkspaceLayout() }
                }
            } label: { Label("项目", systemImage: "doc") }
            .onAppear { model.loadProjectHistory() }
            .onChange(of: model.source) { model.loadProjectHistory() }
            .onChange(of: model.projectURL) { model.loadProjectHistory() }
            .fixedSize()
            .disabled(model.operation != nil)
            if model.showingEditor {
                if model.clipMode == .highlights {
                    Menu {
                        ForEach(HighlightFocus.allCases) { focus in
                            Button(focus.rawValue) {
                                model.highlightFocus = focus
                                model.scheduleRecovery()
                                startClipping()
                            }
                        }
                        Divider()
                        Button("沿用同录像的球台") { model.reuseHighlightCalibration() }
                    } label: {
                        Label(model.analysisRanges.isEmpty ? "快速找精彩" : "选段找精彩", systemImage: "star")
                    }
                    .fixedSize()
                    .disabled(model.operation != nil || model.rangeStart != nil)
                } else {
                    HStack(spacing: 6) {
                        let canClip = model.operation == nil && model.rangeStart == nil
                        Button { startClipping() } label: {
                            analysisToolbarLabel("自动剪辑", detail: "按回合切分录像", symbol: "waveform", prominent: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canClip)
                        .opacity(canClip ? 1 : 0.5)
                        .help("按已选片段找出候选回合，生成可调整的剪点")
                        Button { model.requestMatchReview() } label: {
                            analysisToolbarLabel(MatchVideoReview.title, detail: "查漏球、自动判分", symbol: "viewfinder")
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.canRunMatchReview)
                        .opacity(model.canRunMatchReview ? 1 : 0.5)
                        .help("核对发球和得分，证据充分时自动记分。已有记分和时间保持不变。")
                        if model.matchReview != nil {
                            Button { showingMatchReview = true } label: {
                                Label("查看复盘结果", systemImage: "list.bullet.rectangle")
                            }
                            .labelStyle(.iconOnly)
                            .help("查看复盘结果")
                            .disabled(model.operation != nil)
                        }
                    }
                }
                HStack(spacing: 5) {
                    let batch = model.editorPane == .gameHighlights
                    let exportRanges = !batch && model.includedCount == 0 && model.canExportSourceRanges && !model.hasPlayableHighlights
                    Button {
                        if batch { exportSelectedHighlights() }
                        else if exportRanges { model.requestExport(.sourceRanges) }
                        else { showingShareExport = true }
                    } label: {
                        Label(batch ? "导出所选" : exportRanges ? "导出原片选段" : "导出视频", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(batch && highlightPicks.ids.isEmpty)
                    .help(batch ? "仅导出多局精彩中勾选的回合" : exportRanges ? "把前面裁好的原片选段导出为 MP4" : "打开视频导出设置")
                    Button {
                        model.requestExport(.checkedShare)
                    } label: {
                        Label("已勾选＋分析片尾", systemImage: "film.stack")
                            .font(.callout.weight(.semibold)).padding(.horizontal, 8)
                            .frame(minHeight: 26)
                            .foregroundStyle(model.includedCount > 0 ? accent : steel)
                            .background(model.includedCount > 0 ? gold : canvas, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                        .disabled(model.includedCount == 0 || model.operation != nil)
                        .help("一键导出已勾选片段，附记分牌和整场分析片尾")
                    Menu {
                        Button("多局精彩 · 挑选导出…") {
                            showingSequence = false
                            model.pausePlayback()
                            model.editorPane = .gameHighlights
                        }
                        Divider()
                        ForEach(HighlightScope.allCases, id: \.self) { scope in
                            let count = model.highlightExport(scope).clips.count
                            Button("\(scope.label) · \(count) 球…") {
                                let board = UserDefaults.standard.object(forKey: "shareVideoScoreboard") as? Bool ?? true
                                model.requestExport(.highlights(scope, scoreboard: board && model.scoreboard.sourceRegion == nil,
                                                                analysis: false))
                            }
                            .disabled(count == 0)
                        }
                        Divider()
                        let current = model.reviewGame.id
                        let title = "第\(model.selectedGameNumber(at: current))\(model.scoreboard.unit)"
                        Button(title + "回合视频…") { model.requestGameExport(current, analysis: false) }
                        Button(title + "视频＋本" + model.scoreboard.unit + "分析片尾…") {
                            model.requestGameExport(current, analysis: true)
                        }
                        Divider()
                        if !exportRanges {
                            Button("导出原片选段…") { model.requestExport(.sourceRanges) }
                                .disabled(!model.canExportSourceRanges)
                        }
                        Button("裁剪当前片段…") { model.cropSelectedClip() }
                            .disabled(!model.canCropSelectedClip)
                        Button("挑选要导出的片段…") { showingExportPicker = true }
                            .disabled(model.rallies.isEmpty)
                        Button("剪辑池…") { openMontage() }.disabled(model.rallies.isEmpty)
                        Divider()
                        Button("已勾选片段合成 MP4（兼容优先）…") { model.requestExport(.combined) }
                            .disabled(model.includedCount == 0)
                        Button("原画剪辑 MOV…") { model.requestExport(.original) }
                            .disabled(model.includedCount == 0)
                        Button("已勾选片段分别导出…") { model.requestExport(.separate) }
                            .disabled(model.includedCount == 0)
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("更多导出方式") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                }.fixedSize()
                .disabled(model.operation != nil || (model.rallies.isEmpty && !model.canExportSourceRanges))
                .alert("还有回合需要核对", isPresented: Binding(
                    get: { model.pendingScoreExport != nil },
                    set: { if !$0 { model.dismissScoreExport() } }
                ), presenting: model.pendingExportReview) { review in
                    Button("继续核对", role: .cancel) { exportPicks = nil; model.reviewScoresBeforeExport(review) }
                    Button("仍要导出") { model.confirmScoreExport(review) }
                } message: { review in
                    Text(review.notice)
                }
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private func analysisToolbarLabel(_ title: String, detail: String, symbol: String, prominent: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.callout).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption2).foregroundStyle(prominent ? Color.white.opacity(0.85) : steel)
            }
        }
        .fixedSize()
        .foregroundStyle(prominent ? Color.white : accent)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(prominent ? accent : canvas, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var backTitle: String {
        switch model.page {
        case .importVideo, .selectRanges: "返回导入"
        case .cropFrame: "返回选段"
        case .markGames: "返回裁剪"
        case .editor: model.clipMode == .highlights ? "返回裁剪" : "返回分局"
        }
    }

    private var resumeTitle: String {
        switch model.resumePage {
        case .importVideo, .selectRanges: "继续选段"
        case .cropFrame: "继续裁剪"
        case .markGames: "继续分局"
        case .editor: "继续剪辑"
        }
    }

    private func taskCard(_ mode: ClipMode, _ title: String, _ detail: String, _ icon: String) -> some View {
        Button { model.importMode = mode } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).foregroundStyle(gold).font(.title2)
                Text(title).font(.title2.bold())
                Text(detail).font(.callout)
            }
            .padding(20).frame(width: 240, alignment: .leading)
            .foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private var importPane: some View {
        VStack(spacing: 18) {
            if let mode = model.importMode {
                Text(mode == .highlights ? "剪精彩视频" : "分析比赛").font(.title.bold())
                Text(dropTargeted ? "松开即可导入" : "拖入比赛录像，再选择要处理的片段")
                    .foregroundStyle(.secondary)
                Button("选择录像…") { importer = true }.buttonStyle(.borderedProminent)
                Button("重新选择用途") { model.importMode = nil }.buttonStyle(.link)
            } else {
                if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                   let icon = NSImage(contentsOf: iconURL) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 88, height: 88)
                        .accessibilityHidden(true)
                }
                Text("这次想做什么？").font(.title.bold())
                HStack(spacing: 16) {
                    taskCard(.highlights, "剪精彩视频", "挑出精彩回合，导出集锦", "scissors")
                    taskCard(.allRallies, "分析比赛", "逐球核对比分，生成复盘报告", "chart.bar")
                }
                HStack(spacing: 14) {
                    Button("打开已有项目…") { model.chooseProjectToOpen() }.buttonStyle(.link)
                    Button { openHighlightLibrary() } label: {
                        Label("精彩球库", systemImage: "star.rectangle")
                    }.buttonStyle(.bordered)
                }.disabled(model.operation != nil)
            }
            if !model.recentProjects.isEmpty { recentProjectList }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.saveRecovery(); model.loadProjectHistory() }
        .padding(20)
        .background(canvas, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(line).allowsHitTesting(false) }
    }

    private var pinnedProjects: Set<String> {
        Set(pinnedRallyProjects.split(separator: ",").map(String.init))
    }

    private var orderedProjects: [StudioModel.RecentProject] {
        let pins = pinnedProjects
        let (pinned, recent) = model.recentProjects.reduce(into: ([StudioModel.RecentProject](), [StudioModel.RecentProject]())) {
            if pins.contains($1.pinID) { $0.0.append($1) } else { $0.1.append($1) }
        }
        return pinned + recent
    }

    private var recentProjectList: some View {
        let query = projectSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = orderedProjects.filter { item in
            query.isEmpty || [item.title, item.players ?? "", item.filename].contains {
                $0.localizedStandardContains(query)
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近项目").font(.headline)
                Spacer()
                Image(systemName: "magnifyingglass").foregroundStyle(steel)
                TextField("搜索项目、选手或录像", text: $projectSearch)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 225)
                    .accessibilityLabel("搜索项目、选手或录像")
                if !projectSearch.isEmpty {
                    Button { projectSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }
            if items.isEmpty {
                Label("没有匹配的项目", systemImage: "magnifyingglass")
                    .font(.callout).foregroundStyle(steel).padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in recentProjectRow(item) }
                    }
                }.frame(maxHeight: 270)
            }
        }
        .frame(maxWidth: 700)
        .padding(.horizontal, 14)
        .foregroundStyle(accent)
    }

    private func recentProjectRow(_ item: StudioModel.RecentProject) -> some View {
        let pinned = pinnedProjects.contains(item.pinID)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.callout.bold())
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let players = item.players {
                    Text(players).font(.caption).foregroundStyle(steel).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let range = item.ranges.first {
                        Text("原片 " + formatTime(range.start) + "–" + formatTime(range.end))
                            .monospacedDigit()
                        if item.ranges.count > 1 { Text("＋\(item.ranges.count - 1) 段") }
                    } else { Text("原片全长") }
                    Text(item.date, style: .date)
                }.font(.caption).foregroundStyle(steel).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                var pins = pinnedProjects
                if pinned { pins.remove(item.pinID) } else { pins.insert(item.pinID) }
                pinnedRallyProjects = pins.sorted().joined(separator: ",")
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .frame(width: 28, height: 30)
                    .background(pinned ? gold : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain)
                .help(pinned ? "取消置顶" : "置顶项目")
                .accessibilityLabel(pinned ? "取消置顶 \(item.title)" : "置顶 \(item.title)")
            Button { projectRename = ProjectRenameRequest(id: item.id, title: item.title, filename: item.filename) } label: {
                Image(systemName: "pencil").frame(width: 24, height: 30)
            }.buttonStyle(.plain).accessibilityLabel("重命名 \(item.title)")
            Button(item.continuation) { model.openProject(item.id, recovering: true) }
                .buttonStyle(.borderedProminent).fixedSize()
                .accessibilityLabel(item.continuation + "，" + item.title)
        }
        .padding(9).background(panel, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(line) }
        .help(item.filename)
        .disabled(model.operation != nil)
    }

    private var canCollapseRallyList: Bool {
        model.showingEditor && model.editorPane == .rallies && !showingSequence &&
            guided == nil && coverageReview == nil && checkingCuts == nil && exportPicks == nil
    }

    private var listHidden: Bool { rallyListCollapsed && canCollapseRallyList }

    private var rallyListToggle: some View {
        let title = listHidden ? "展开列表" : "收起列表"
        return Button {
            // Never remove a live selection or knife by switching layouts.
            if knife != nil || timelineSelection != nil {
                if listHidden { expandedTimeline = true } else { wideTimeline = true }
            }
            rallyListCollapsed.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sidebar.right")
                if !compactReviewTools { Text(title) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(listHidden ? Color.white : accent)
            .padding(.horizontal, 7).frame(height: 22)
            .background(listHidden ? accent : canvas, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel(listHidden ? "展开回合列表" : "收起回合列表")
        .help(listHidden ? "展开右侧回合列表" : "收起右侧回合列表，放大画面")
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let available = geometry.size
            if model.page == .cropFrame {
                previewPane(availableHeight: available.height)
            } else {
                let limits = WorkspaceSizing.sidebarLimits(for: available.width)
                let listWidth = min(395.0, max(345.0, available.width - 910.0))
                let defaultWidth = model.showingEditor && model.editorPane == .rallies ? listWidth : 330.0
                let preferredWidth = sidebarWidth > 0 ? sidebarWidth : defaultWidth
                let width = WorkspaceSizing.clamp(showingSequence ? max(preferredWidth, 400) : preferredWidth, to: limits)
                HStack(spacing: 0) {
                    previewPane(availableHeight: available.height)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .onGeometryChange(for: Bool.self) { $0.size.width < 710 } action: { compactReviewTools = $0 }
                    if !listHidden {
                        WorkspaceDivider(axis: .horizontal, label: "右侧面板宽度", size: width,
                                         limits: limits, reversed: true,
                                         change: { sidebarWidth = $0 }, reset: { sidebarWidth = 0 })
                        Group {
                            switch model.page {
                            case .selectRanges: selectionSidebar
                            case .markGames: gameMarkerSidebar
                            case .editor, .importVideo:
                                if showingSequence, let rally = model.selection {
                                    RallySequenceView(model: model, rally: rally) { showingSequence = false }
                                        .id(rally.id)
                                } else {
                                    editorSidebar
                                }
                            case .cropFrame: EmptyView()
                            }
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
        }
    }

    private func resetWorkspaceLayout() {
        rallyListCollapsed = false
        wideTimeline = false
        expandedTimeline = true
        sidebarWidth = 0
        editTrackHeight = 84
        trimTrackHeight = 33
        gameTrackHeight = 32
        rallyListHeight = 0
    }

    private var framingTools: some View {
        let game = model.clipMode == .allRallies ? model.reviewGame :
            model.selectedGames.last(where: { $0.start <= model.position }) ?? model.reviewGame
        let label = "第\(model.selectedGameNumber(at: game.start))\(model.scoreboard.unit)"
        return HStack(spacing: 0) {
            Button {
                guard let clock = VideoRangeClock(model.selectedSpans(for: game)) else { return }
                model.pausePlayback()
                framingRequest = FramingRequest(target: .game(game), clock: clock, label: label)
            } label: {
                Label(label + "视野", systemImage: game.framing == nil ? "crop" : "checkmark.circle.fill")
                    .padding(.horizontal, 6).frame(height: 22).contentShape(Rectangle())
            }
            .help("调整\(label)的裁剪视野，保留单独设置过的回合")
            if let rally = model.selection, !rally.excludedAsDuplicate {
                Divider().frame(height: 13)
                Button {
                    guard let clock = VideoRangeClock([AnalysisRange(start: rally.start, end: rally.end)]) else { return }
                    model.pausePlayback()
                    framingRequest = FramingRequest(target: .rally(rally), clock: clock, label: "本球")
                } label: {
                    HStack(spacing: 3) {
                        if rally.framing != nil { Image(systemName: "checkmark.circle.fill") }
                        Text("本球")
                    }
                    .padding(.horizontal, 6).frame(height: 22).contentShape(Rectangle())
                }
                .accessibilityLabel("本球视野").help("只调整当前回合的视野")
            }
        }
        .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(accent)
        .background(canvas, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(line).allowsHitTesting(false))
        .controlSize(.small)
        .fixedSize()
        .disabled(!model.playbackReady || model.operation != nil)
    }

    @ViewBuilder private func pictureHighlight(showsControls: Bool) -> some View {
        if model.showingEditor, model.playbackReady, model.playbackFailure == nil,
           model.operation == nil, splitDraft == nil, betweenDraft == nil, knife == nil,
           pictureTrimID == nil, model.currentGap == nil, coverageReview == nil,
           let clip = model.pictureRally,
           !(simpleReview && canUsePointPad && model.selectedID == clip.id && usesTeamControls(clip)) {
            let marked = clip.highlightReview == true
            let atTop = model.scoreboard.enabled && model.scoreboard.position == .bottomRight
            Button {
                // Playback can cross a cut while the mouse is down.
                guard let current = model.pictureRally, current.id == clip.id else { return }
                model.reviewHighlight(current.id, as: current.highlightReview == true ? nil : true)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: marked ? "star.fill" : "star")
                    Text(marked ? "已标精彩" : "精彩")
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(marked ? accent : Color.white)
                .frame(width: 88, height: 32)
                .background(marked ? gold : accent.opacity(0.84), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(marked ? "取消本球精彩标记" : "标记本球为精彩球")
            .accessibilityAddTraits(marked ? .isSelected : [])
            .help(marked ? "取消本球精彩标记，保留成片勾选" : "确认画面中的精彩球，保留成片勾选")
            .id(clip.id)
            .padding(.trailing, 12)
            .padding(.top, atTop ? 12 : 0)
            .padding(.bottom, atTop ? 0 : (showsControls ? 48 : 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: atTop ? .topTrailing : .bottomTrailing)
        }
    }

    private func previewPane(availableHeight: CGFloat) -> some View {
        let foldedClock = model.foldedRallyClock
        let playbackDuration = foldedClock?.duration ?? model.navigationDuration
        let playbackOffset = foldedClock?.offset(at: model.position) ?? model.navigationOffset(at: model.position)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let source = model.source, let title = model.projectTitle {
                    ProjectNameButton(title: title, filename: source.lastPathComponent, rename: renameCurrentProject)
                        .disabled(model.operation != nil)
                } else {
                    Text("比赛录像").font(.headline)
                }
                Spacer()
                if model.page == .selectRanges { selectionVideoTools }
                if model.showingEditor {
                    if canUsePointPad {
                        Button(action: toggleFocus) {
                            Label(inFocus ? "退出专注" : "专注", systemImage: inFocus ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                        }.controlSize(.small).fixedSize().help("专注本局连续复盘，Esc 退出专注")
                    }
                    if !inFocus {
                        framingTools
                        Button { showingBoardSettings.toggle() } label: { Label("记分牌", systemImage: "rectangle.inset.filled") }
                            .controlSize(.small)
                            .popover(isPresented: $showingBoardSettings) {
                                ScoreboardPane(model: model).frame(width: 330, height: 470)
                            }
                    }
                }
                if model.source != nil, model.page != .cropFrame,
                   !model.showingEditor || splitDraft != nil || betweenDraft != nil ||
                   (showsSourceClock && (foldedClock != nil || model.usesSelectionClock)) {
                    Text((foldedClock != nil ? "回合 " : model.usesSelectionClock ? "选段 " : "") + formatTime(playbackDuration)).monospacedDigit().foregroundStyle(.secondary)
                }
                if canCollapseRallyList { rallyListToggle }
            }
            ZStack(alignment: .topLeading) {
                canvas
                if model.page == .cropFrame {
                    ZStack {
                        PlayerSurface(player: model.player, scoreboard: nil, score: model.liveScore, showControls: false)
                        if model.playbackReady {
                            CropGuide(source: model.sourceSize, crop: model.crop, showsLevelGuide: true, commit: model.setCrop)
                        }
                    }
                    .padding(16)
                } else {
                    let merged = mergePlayback
                    let split = splitDraft.flatMap { model.splitPlayback($0) }
                    let insertion = insertionPlayback
                    let board = split?.board ?? merged?.board ?? insertion?.board ?? model.scoreboard
                    let showsControls = splitDraft == nil && betweenDraft == nil && foldedClock == nil && !model.usesSelectionClock && !model.isPreviewingRallies
                    PlayerSurface(player: model.player,
                                  scoreboard: model.showingEditor && board.enabled ? board : nil,
                                  score: board.displayScore(at: model.position), sourceTime: model.position,
                                  rallies: split?.rallies ?? merged?.rallies ?? insertion?.rallies ?? model.rallies,
                                  showControls: showsControls)
                        // Replacing AVKit controls on an attached view can re-enter
                        // SwiftUI focus traversal while its graph is being updated.
                        .id(showsControls)
                        .overlay { pictureHighlight(showsControls: showsControls) }
                }
                if let reason = model.playbackFailure {
                    ContentUnavailableView(
                        "无法播放这段录像",
                        systemImage: "exclamationmark.triangle",
                        description: Text(reason)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(panel)
                } else if !model.playbackReady {
                    ProgressView("正在加载画面…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(panel)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if let operation = model.operation, showsLoadingCard(operation) {
                    RallyLoadingView(title: operation, subtitle: highlightScanScope(for: operation), progress: model.progress)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(line).allowsHitTesting(false) }
            .frame(minHeight: 100, maxHeight: .infinity)
            .background {
                if knife == nil && canUsePointPad { VideoPointMenu(show: videoAction) }
            }
            .popover(isPresented: Binding(get: { videoPad != nil }, set: { if !$0 { videoPad = nil } }),
                     attachmentAnchor: .point(padAnchor)) {
                if let clip = videoPad { videoPanel(clip) }
            }
            if let draft = splitDraft {
                pairControls(draft)
            } else if let review = betweenDraft?.review {
                junctionControls(review)
            } else if let draft = betweenDraft {
                if let preview = draft.merge {
                    mergeControls(preview, draft: draft)
                } else {
                    gapControls(draft)
                }
            } else if model.source != nil {
                if knife != nil {
                    RallyKnifeControls(model: model, draft: $knife, preview: previewKnife,
                                       commit: commitKnife, cancel: closeKnife)
                } else if let gap = model.currentGap {
                    gapPreviewControls(gap)
                } else if simpleReview, canUsePointPad {
                    if let clip = model.selection { pictureControls(clip) }
                    else { pictureGapControls }
                } else if let clip = reviewTransportClip {
                    HStack(spacing: 6) {
                        rallyTransport(clip)
                        if !showsEditingTimeline { rallyProgress(clip) }
                    }
                }
                if showsEditingTimeline {
                    workspaceTimeline(availableHeight: availableHeight, foldedClock: foldedClock)
                }
                let unified = simpleReview && showsEditingTimeline
                if !unified || (knife == nil && model.currentGap == nil && !hasPictureTransport) {
                    HStack {
                        if !unified && model.showingEditor && model.editorPane != .scope {
                            ReviewGameStepper(games: model.selectedGames, currentID: model.reviewGame.id,
                                              unit: model.scoreboard.unit, compact: compactReviewTools) { id in
                                timelineSelection = nil
                                model.showReviewGame(id)
                            }
                            .disabled(!model.playbackReady || model.operation != nil || knife != nil ||
                                      pictureTrimID != nil || pictureDraft != nil || exportPicks != nil)
                            if offersGameStart { gameStartButton }
                        }
                        if knife == nil && model.currentGap == nil && !hasPictureTransport {
                            Button { model.togglePlayback() } label: {
                                let title = model.isPreviewingRallies ? (model.isRallyPreviewPaused ? "继续" : "暂停") :
                                    (model.isPlaying ? "暂停" : (foldedClock == nil || model.autoplay != nil ? "播放" : "播到球尾"))
                                Label(title,
                                      systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.playbackReady)
                            .help("空格播放或暂停，暂停保留连播设置")
                            if model.showingEditor && model.editorPane == .rallies {
                                pictureAutoplay()
                            }
                        }
                        if !unified {
                            if model.showingEditor {
                                Button(model.editorPane == .scope ? "完成选段" : "分析范围") {
                                    if model.editorPane == .scope { model.editorPane = previousTool; model.seek(to:model.position) }
                                    else { model.pausePlayback(); previousTool = model.editorPane; model.editorPane = .scope }
                                }
                                .controlSize(.small)
                            }
                            Picker("播放速度", selection: Binding(get: { model.playbackRate }, set: { model.setPlaybackRate($0) })) {
                                ForEach(StudioModel.playbackRates, id: \.self) { rate in
                                    Text(String(format: "%g×", rate)).tag(rate)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .controlSize(.small)
                            .disabled(!model.playbackReady || model.operation != nil)
                            if foldedClock != nil || model.usesSelectionClock {
                                Button { showsSourceClock.toggle() } label: {
                                    HStack(spacing: 4) {
                                        Text(showsSourceClock ? "原片" : (foldedClock == nil ? "选段" : "回合")).foregroundStyle(steel)
                                        Text(formatTime(showsSourceClock ? model.position : playbackOffset))
                                    }.font(.caption.monospacedDigit())
                                }
                                .help("切换当前时间和原片时间")
                                .accessibilityHint("切换时间读数")
                            } else {
                                Text(formatTime(model.position)).monospacedDigit()
                                    .frame(minWidth: 72, alignment: .leading)
                            }
                            if model.page == .markGames {
                                Text("/").foregroundStyle(.secondary)
                            } else {
                                Slider(value: Binding(get: { playbackOffset }, set: { offset in
                                    let seconds = foldedClock?.sourceTime(at: offset) ?? model.sourceTime(atOffset: offset)
                                    if model.showingEditor && model.editorPane != .scope { model.scrubTimeline(to: seconds) }
                                    else {
                                        if usesTrimTimeline { trimViewport.followsPlayhead = true }
                                        model.seek(to: seconds)
                                    }
                                }),
                                       in: 0...max(0.001, playbackDuration))
                                    .accessibilityLabel("播放位置")
                                    .overlay(alignment: .top) {
                                        if simpleReview, let clip = model.selection {
                                            let start = foldedClock?.offset(at: clip.start) ?? model.navigationOffset(at: clip.start)
                                            let end = foldedClock?.offset(at: clip.end) ?? model.navigationOffset(at: clip.end)
                                            GeometryReader { proxy in
                                                let width = proxy.size.width
                                                let scale = width / max(0.001, playbackDuration)
                                                let span = min(width, max(6, (end - start) * scale))
                                                if end > start {
                                                    Capsule().fill(gold).overlay(Capsule().strokeBorder(amberInk, lineWidth: 0.6))
                                                        .frame(width: span, height: 5)
                                                        .offset(x: min(width - span, max(0, (start + end) * scale / 2 - span / 2)))
                                                }
                                            }
                                            .padding(.horizontal, 9).offset(y: -4).allowsHitTesting(false)
                                        }
                                    }
                            }
                            Text(formatTime((foldedClock != nil || model.usesSelectionClock) && showsSourceClock ? model.duration : playbackDuration))
                                .monospacedDigit().foregroundStyle(.secondary)
                            if simpleReview {
                                Button(showsEditingTimeline ? "收起时间轴" : "时间轴") {
                                    if showsEditingTimeline { timelineSelection = nil }
                                    if listHidden { wideTimeline.toggle() } else { expandedTimeline.toggle() }
                                }
                                .fixedSize().controlSize(.small)
                                .help("展开或收起剪辑时间轴，保留剪点")
                            }
                            if foldedClock == nil && model.showingEditor && model.editorPane == .analysis && timelineSelection == nil && model.currentGap == nil {
                                addRallyButton
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(accent)
                    .controlSize(.small)
                }
            }
            if model.page == .cropFrame { cropControls }
        }
        .padding(14)
        .modifier(PanelStyle())
    }

    private var fixedTimelineActions: FixedTimelineActions? {
        guard simpleReview && showsEditingTimeline else { return nil }
        return FixedTimelineActions(
            canSwitch: model.playbackReady && knife == nil && pictureTrimID == nil &&
                pictureDraft == nil && exportPicks == nil,
            canAdjustStart: canAdjustGameStart,
            adjustStart: {
                let game = model.reviewGame
                proposeGameStart(at: boundaryStart(game), game: game)
            },
            showScope: {
                model.pausePlayback()
                previousTool = model.editorPane
                model.editorPane = .scope
            },
            collapse: {
                timelineSelection = nil
                knife = nil
                if listHidden { wideTimeline = false } else { expandedTimeline = false }
            })
    }

    private var usesTrimTimeline: Bool {
        model.page == .selectRanges || (model.showingEditor && model.editorPane == .scope)
    }

    @ViewBuilder private func workspaceTimeline(availableHeight: CGFloat, foldedClock: VideoRangeClock?) -> some View {
        if usesTrimTimeline {
            resizableTrack($trimTrackHeight, initial: 33, minimum: 24, availableHeight: availableHeight) { height in
                RangeTrimTimeline(model: model, trackHeight: height, viewport: $trimViewport,
                                  choosingNewRange: choosingAdditionalRange,
                                  canSetStart: canSetSelectionBoundary(start: true),
                                  canSetEnd: canSetSelectionBoundary(start: false),
                                  setBoundary: { setSelectionBoundary(start: $0) },
                                  perform: { applyTrimShortcut($0) })
            }
        } else if model.showingEditor {
            resizableTrack($editTrackHeight, initial: 84, minimum: 66, availableHeight: availableHeight) { height in
                RallyEditTimeline(compactReviewTools: compactReviewTools, model: model, trackHeight: height, selectedRange: $timelineSelection,
                                  knife: $knife, knifeAvailable: activePair == nil && betweenDraft == nil && exportPicks == nil && coverageReview == nil,
                                  foldedClock: foldedClock, reviewing: guided != nil,
                                  fixed: fixedTimelineActions, showsSourceClock: $showsSourceClock,
                                  hasGameTabs: model.editorPane == .rallies && model.clipMode == .allRallies &&
                                      guided == nil && coverageReview == nil && !listHidden,
                                  quickAdd: quickAddRally,
                                  requestDeletion: { requestDeletion($0) }, requestMerge: { requestRallyMerge($0) }, requestSplit: beginSplit) {
                    revealNewRally()
                }.id(model.playbackID)
                .popover(isPresented: Binding(get: { simpleReview && gameStartTarget != nil },
                                               set: { if !$0 { closeGameStart(restore: true) } }),
                         attachmentAnchor: .point(.topLeading)) {
                    if let start = gameStartTarget { gameStartPanel(at: start) }
                }
            }
        } else if model.page == .markGames {
            resizableTrack($gameTrackHeight, initial: 32, minimum: 24, availableHeight: availableHeight) { height in
                timeline(trackHeight: height)
            }
        }
    }

    private func resizableTrack<Content: View>(
        _ preference: Binding<Double>, initial: CGFloat, minimum: CGFloat, availableHeight: CGFloat,
        @ViewBuilder content: (CGFloat) -> Content
    ) -> some View {
        let limits = WorkspaceSizing.timelineLimits(for: availableHeight, minimum: minimum)
        let height = WorkspaceSizing.clamp(preference.wrappedValue, to: limits)
        return VStack(spacing: 4) {
            WorkspaceDivider(axis: .vertical, label: "时间轴高度", size: height,
                             limits: limits, reversed: true, change: { preference.wrappedValue = $0 },
                             reset: { preference.wrappedValue = initial })
            content(height)
        }
    }

    private func timeline(trackHeight: CGFloat) -> some View {
        let next = model.selectedGameNumber(at:model.position) + 1
        let unit = model.scoreboard.unit
        let singleGame = !model.scoreboard.canMarkMultiple
        let marked = model.scoreboard.games.first { game in
            guard let start = model.selectedSpans(for:game).first?.start else { return false }
            return abs(start - model.position) < 0.5
        }
        let markedNumber = marked.map { model.selectedGameNumber(at: $0.start) }
        return VStack(alignment:.leading,spacing:6) {
            GameMarkerRail(model: model, trackHeight: trackHeight) { model.seek(to: $0) }
                .id(model.playbackID)
            HStack(spacing: 10) {
                if singleGame {
                    Label("单局直接在右侧选择谁先发", systemImage: "person.fill")
                } else if !model.canMarkGame, model.rallies.contains(where: { $0.start < model.position && model.position < $0.end }) {
                    Label("当前在回合内，请移到这球起点或两球之间。", systemImage: "info.circle")
                        .foregroundStyle(steel)
                } else if let markedNumber, markedNumber > 1, !model.canMarkGame {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("第 \(markedNumber) \(unit)起点已标记", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold).foregroundStyle(accent)
                        Text("在右侧选谁先发，或拖黄线继续标下一\(unit)。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label {
                        Text("拖黄线到第 \(next) \(unit)第一球抛球前")
                            .fontWeight(.semibold)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "arrow.left.and.right")
                            .font(.caption.bold())
                            .foregroundStyle(stepInk)
                            .frame(width: 22, height: 20)
                            .background(stepFill, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                if !singleGame {
                    Spacer(minLength: 2)
                    Button { model.addGameMark() } label: {
                        Label("从这里开始第 \(next) \(unit)", systemImage: "flag.fill")
                            .font(.callout.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(model.canMarkGame ? .white : .secondary)
                            .background(model.canMarkGame ? accent : canvas, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain).fixedSize().disabled(!model.canMarkGame)
                    .accessibilityHint("以黄线所在位置作为这一\(unit)的起点")
                }
            }.font(.caption)
        }
    }

    private var selectionSidebar: some View {
        let selecting = choosingAdditionalRange || model.rangeStart != nil
        let canContinue = model.canContinueToCrop && !selecting
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("选择比赛片段").font(.headline)
                    Spacer(minLength: 4)
                    Label(formatTime(model.position), systemImage: "clock")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(steel)
                        .accessibilityLabel("播放位置 " + formatTime(model.position))
                }
                selectionBoundaryActions
                if !model.analysisRanges.isEmpty {
                    Divider().overlay(line)
                    HStack(spacing: 6) {
                        Text("已选 \(model.analysisRanges.count) 段").font(.callout.weight(.semibold))
                        Spacer(minLength: 4)
                        Button("改用全片") { model.useFullVideo() }
                        Button {
                            model.pausePlayback()
                            choosingAdditionalRange = true
                        } label: {
                            Label("新增片段", systemImage: "plus")
                        }
                    }
                    .controlSize(.small)
                    .disabled(selecting || !model.playbackReady || model.operation != nil)
                    Group {
                        if model.analysisRanges.count > 4 {
                            ScrollView { selectedRangeRows }.frame(height: 146)
                        } else {
                            selectedRangeRows
                        }
                    }
                    .disabled(selecting || model.operation != nil)
                }
                if model.focusedAnalysisRange != nil {
                    Button { model.exportFocusedRange() } label: {
                        Label("导出当前选段…", systemImage: "square.and.arrow.up")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .foregroundStyle(canContinue && model.playbackReady ? accent : steel)
                            .background(canContinue && model.playbackReady ? gold : canvas, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canContinue || !model.playbackReady)
                    .help("把选中的时间段直接保存为 MP4")
                }
                Button { model.openCrop() } label: {
                    HStack {
                        Text(model.analysisRanges.isEmpty ? "使用全片，去裁剪视野" : "确认片段，去裁剪视野")
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    .font(.callout.bold())
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(canContinue ? .white : steel)
                    .background(canContinue ? accent : canvas, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled(!canContinue)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(PanelStyle())
        }
        .onDisappear { choosingAdditionalRange = false }
        .onChange(of: model.source) { choosingAdditionalRange = false }
    }

    private func canSetSelectionBoundary(start: Bool) -> Bool {
        guard model.playbackReady, model.operation == nil else { return false }
        if model.rangeStart != nil { return start ? model.canMarkRangeStart : model.canFinishRange }
        if !choosingAdditionalRange, !start || model.focusedAnalysisRange != nil {
            return model.rangeAdjustedToPlayhead(start: start) != nil
        }
        return start && model.canMarkRangeStart
    }

    private func setSelectionBoundary(start: Bool) {
        guard canSetSelectionBoundary(start: start) else { return }
        if model.rangeStart != nil {
            if start { model.markRangeStart() } else { model.finishRange() }
        } else if !choosingAdditionalRange, !start || model.focusedAnalysisRange != nil {
            model.setAnalysisRangeBoundaryAtPlayhead(start: start)
        } else {
            model.markRangeStart()
            choosingAdditionalRange = false
        }
    }

    private var selectionBoundaryActions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let start = model.rangeStart {
                HStack {
                    Label("起点 " + formatTime(start), systemImage: "checkmark.circle.fill")
                        .font(.callout.monospacedDigit()).foregroundStyle(accent)
                    Spacer(minLength: 4)
                    Button("取消选段") { model.cancelRange() }.controlSize(.small)
                }
                selectionButtons
            } else {
                let range = choosingAdditionalRange ? nil : model.focusedAnalysisRange
                selectionButtons
                RangeTimeFields(model: model, range: range) {
                    choosingAdditionalRange = false
                }.id(range.map { "\($0.start)-\($0.end)" })
                if let range {
                    HStack {
                        Button { model.previewRange(range) } label: {
                            Label("预览选段", systemImage: "play.fill").font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Text(formatTime(range.duration)).font(.caption.monospacedDigit()).foregroundStyle(steel)
                    }
                    DisclosureGroup("微调起止") {
                        rangeNudgeRow("起点", time: range.start, start: true)
                        rangeNudgeRow("终点", time: range.end, start: false)
                    }.font(.caption)
                } else if choosingAdditionalRange {
                    Button("取消新增") { choosingAdditionalRange = false }.controlSize(.small)
                }
            }
        }
        .disabled(!model.playbackReady || model.operation != nil)
    }

    private var selectionButtons: some View {
        TrimBoundaryButtons(pending: model.rangeStart != nil,
                            fromBeginning: model.analysisRanges.isEmpty && !choosingAdditionalRange,
                            canSetStart: canSetSelectionBoundary(start: true),
                            canSetEnd: canSetSelectionBoundary(start: false),
                            expanded: true, setBoundary: { setSelectionBoundary(start: $0) })
    }

    private var selectionVideoTools: some View {
        HStack(spacing: 6) {
            Button { model.rotateVideo(-1) } label: { Image(systemName: "rotate.left") }
                .accessibilityLabel("画面左转").help("画面左转")
            Button { model.rotateVideo(1) } label: { Image(systemName: "rotate.right") }
                .accessibilityLabel("画面右转").help("画面右转")
            Menu {
                Button(model.scoreboard.sourceRegion == nil ? "框选原片比分…" : "重新框选原片比分…",
                       action: openSourceScorePicker)
                if model.scoreboard.sourceRegion != nil {
                    Button("关闭原片比分") { model.configureSourceScore(nil) }
                }
            } label: {
                Label(model.scoreboard.sourceRegion == nil ? "原片比分" : "原片比分已框选",
                      systemImage: "rectangle.inset.filled")
            }
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(!model.playbackReady || model.operation != nil)
    }

    private var cropControls: some View {
        let excludesScore = model.leveledSourceScore.map { !model.crop.rect.contains($0.rect) } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(line)
            HStack(alignment: .top, spacing: 18) {
                levelingControls.frame(maxWidth: 460)
                Divider().overlay(line)
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label("裁剪比例", systemImage: "crop").font(.callout.bold())
                        Spacer()
                        Button("恢复全幅") { model.setCrop(.full) }.disabled(model.crop == .full)
                    }
                    Picker("裁剪比例", selection: Binding(
                        get: { model.crop.aspect },
                        set: { model.setCrop(model.crop.changingAspect(to: $0, in: model.sourceSize)) }
                    )) {
                        ForEach(CropAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                .frame(maxWidth: 460)
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(!model.playbackReady || model.operation != nil)
            Divider().overlay(line)
            HStack(spacing: 10) {
                Text("成片 \(Int(model.cropSize.width)) × \(Int(model.cropSize.height))")
                    .font(.callout.weight(.semibold).monospacedDigit())
                Text(excludesScore ? "原片比分在框外，成片将保留全幅" : "拖框移动，拖四角缩放")
                    .font(.caption).foregroundStyle(excludesScore ? amberInk : steel)
                Spacer()
                Button {
                    if model.clipMode == .highlights { model.enterEditor() } else { model.openGameSetup() }
                } label: {
                    Label(model.clipMode == .highlights ? "确认画面，去剪精彩球" : "确认画面，去标记分局",
                          systemImage: "arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!model.canOpenGames)
            }
        }
        .foregroundStyle(accent)
        .onDisappear { levelingDraft = nil }
    }

    private var levelingControls: some View {
        let angle = levelingDraft ?? model.scoreboard.leveling.degrees
        let limit = VideoLeveling.limit
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label("调平画面", systemImage: "level").font(.callout.bold())
                Text("沿网格对齐桌沿").font(.caption).foregroundStyle(steel)
                Spacer()
                Button { model.rotateVideo(-1) } label: { Label("左转 90°", systemImage: "rotate.left") }
                Button { model.rotateVideo(1) } label: { Label("右转 90°", systemImage: "rotate.right") }
            }
            HStack(spacing: 6) {
                Button("−0.5°") { model.setVideoLeveling(((angle - 0.5) * 10).rounded() / 10) }
                    .accessibilityLabel("逆时针微调 0.5 度")
                    .disabled(angle <= -limit)
                Slider(value: Binding(get: { angle }, set: { next in
                    let value = (next * 10).rounded() / 10
                    if levelingDraft != nil {
                        levelingDraft = value
                        model.previewVideoLeveling(value)
                    } else { model.setVideoLeveling(value) }
                }), in: -limit...limit) {
                    Text("调平角度")
                } onEditingChanged: { editing in
                    if editing {
                        model.pausePlayback()
                        levelingDraft = model.scoreboard.leveling.degrees
                    } else if let value = levelingDraft {
                        levelingDraft = nil
                        model.setVideoLeveling(value)
                    }
                }
                .labelsHidden()
                .accessibilityValue(String(format: "%.1f 度", angle))
                Button("+0.5°") { model.setVideoLeveling(((angle + 0.5) * 10).rounded() / 10) }
                    .accessibilityLabel("顺时针微调 0.5 度")
                    .disabled(angle >= limit)
                Text(String(format: "%+.1f°", angle)).font(.callout.monospacedDigit())
                    .frame(width: 45, alignment: .trailing)
                    .accessibilityLabel(String(format: "当前角度 %.1f 度", angle))
                Button("归零") { model.setVideoLeveling(0) }.disabled(angle == 0)
            }
        }
    }

    private func gameStep(_ number: Int, _ title: String) -> some View {
        HStack(spacing:8) {
            Text("\(number)").font(.caption.bold()).foregroundStyle(stepInk)
                .frame(width:20,height:20).background(stepFill,in:Circle())
            Text(title).font(.callout.bold())
        }
    }

    private var gameMarkerSidebar: some View {
        let board = model.scoreboard
        let games = Array(model.selectedGames.enumerated())
        return VStack(alignment: .leading, spacing: 10) {
            Text(board.unit == "段" ? "标记比赛分段" : "标记分局").font(.title3.weight(.semibold))
            gameStep(1, "赛制和选手")
            MatchSetupControls(model: model)
                .disabled(model.operation != nil)
            Divider()
            HStack {
                gameStep(2, board.canMarkMultiple ? "标起点，选首发" : "选首发")
                Spacer(minLength: 4)
                if board.canMarkMultiple {
                    Label("拖左侧黄线", systemImage: "arrow.left.and.right")
                        .font(.caption).foregroundStyle(stepInk)
                }
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(games, id: \.element.id) { index, game in
                        openingGameCard(game, number: index + 1)
                    }
                }
            }
            Button { model.enterEditor() } label: {
                Label("确认 \(games.count) \(board.unit)，进入剪辑", systemImage: "arrow.right")
                    .font(.callout.bold()).padding(8).frame(maxWidth: .infinity)
                    .foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(!model.canEnterEditor)
        }
        .padding(14)
        .modifier(PanelStyle())
    }

    private func openingGameCard(_ game: GameMark, number: Int) -> some View {
        let board = model.scoreboard
        let unit = board.unit
        let spans = model.selectedSpans(for: game)
        let active = spans.contains { $0.start <= model.position && model.position < $0.end }
        let rangeLabel = spans.map { span in
            formatTime(model.navigationOffset(at: span.start)) + " – " + formatTime(model.navigationOffset(at: span.end))
        }.joined(separator: "、")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Button {
                    let firstBall = game.openingServeTime.flatMap { time in
                        spans.contains { $0.start <= time && time < $0.end } ? time : nil
                    }
                    model.seek(to: firstBall ?? spans.first?.start ?? game.start)
                } label: {
                    Text("第 \(number) \(unit)").font(.callout.weight(.semibold))
                }
                .buttonStyle(.plain)
                .help("定位第 \(number) \(unit)开头")
                openingServerMenu(game)
                Spacer(minLength: 2)
                if active || game.openingServeTime != nil {
                    Menu {
                        Button("把播放点标为第一球") { model.setOpeningServeTime(model.position, for: game) }
                            .disabled(!active)
                        if let time = game.openingServeTime {
                            Button("定位第一球") { model.seek(to: time) }
                            Button("清除第一球标记") { model.setOpeningServeTime(nil, for: game) }
                        }
                    } label: {
                        Text(game.openingServeTime.map { "第一球 " + formatTime(model.navigationOffset(at: $0)) } ?? "标第一球")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("拖黄线到第一球抛球前，再标记第一球")
                }
                if game.start > 0 {
                    Button { model.removeGameMark(game) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("移除第 \(number) \(unit)起点")
                }
            }
            HStack(spacing: 6) {
                Text(rangeLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).help(rangeLabel)
                Spacer(minLength: 0)
                if board.kind == .team || board.format.pointTarget != nil {
                    GameSetupExtras(model: model, game: game)
                }
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(active ? gold.opacity(0.18) : canvas, in: RoundedRectangle(cornerRadius: 7))
        .disabled(model.operation != nil)
    }

    private func openingServerMenu(_ game: GameMark) -> some View {
        let board = model.scoreboard
        let confirmed = board.opener(for: game).map { board.lineupName($0, in: game) }
        let title = confirmed.map { $0 + "先发" } ?? "谁先发"
        return Menu {
            ForEach([MatchSide.left, .right], id: \.self) { side in
                let name = board.lineupName(side, in: game) + "先发"
                Button { model.setOpeningServer(side, for: game) } label: {
                    if board.opener(for: game) == side { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
            if game.openingServer != nil {
                Button("恢复自动首发") { model.setOpeningServer(nil, for: game) }
            }
            Divider()
            Menu(board.serviceRule(for: game).label) {
                ServiceRuleOptions(model: model, game: game)
            }
        } label: {
            HStack(spacing: 3) {
                Text(confirmed.map { String($0.prefix(7)) + ($0.count > 7 ? "…" : "") + "先发" } ?? "谁先发")
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.caption2.weight(confirmed == nil ? .semibold : .medium))
            .foregroundStyle(confirmed == nil ? stepInk : steel)
            .padding(.horizontal, 5)
            .frame(minHeight: 19)
            .background(confirmed == nil ? stepFill : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                if confirmed == nil {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(stepOutline).allowsHitTesting(false)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("第 \(model.selectedGameNumber(at: game.start)) \(board.unit)，\(title)")
        .help(confirmed == nil ? "选一次首发，按本局规则自动换发" : title + " · " + board.serviceRule(for: game).label + "，点此更改")
    }

    private func exportSelectedHighlights() {
        guard let games = highlightPicks.games else {
            exportHighlights(highlightPicks.ids)
            return
        }
        let visible = model.rallies.filter { games.contains(model.scoreboard.gameID(at: $0.pointTime)) }
        exportHighlights(highlightPicks.ids.intersection(visible.map(\.id)))
    }

    private func exportHighlights(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let board = UserDefaults.standard.object(forKey: "shareVideoScoreboard") as? Bool ?? true
        model.requestExport(.highlights(highlightPicks.scope,
                                       scoreboard: board && model.scoreboard.sourceRegion == nil,
                                       analysis: false), ids: ids)
    }

    private var editorSidebar: some View {
        VStack(spacing: 10) {
            if !inFocus {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("剪辑模式").font(.caption.weight(.semibold))
                        Spacer()
                        Button("识别与记分设置") { showingClipSettings.toggle() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .popover(isPresented: $showingClipSettings) { clipSettings }
                    }
                    Picker("剪辑模式", selection: Binding(
                        get: { model.clipMode }, set: { mode in model.setClipMode(mode) }
                    )) {
                        Text(ClipMode.highlights.rawValue).tag(ClipMode.highlights)
                        Text(ClipMode.allRallies.rawValue).tag(ClipMode.allRallies)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(model.operation != nil)

                }
                .padding(10)
                .modifier(PanelStyle())
                Picker("剪辑工具", selection: Binding(get: {
                    model.editorPane == .gameHighlights || model.editorPane == .analysis ? model.editorPane : EditorPane.rallies
                }, set: { pane in
                    if pane == .gameHighlights || model.editorPane == .gameHighlights { model.pausePlayback() }
                    model.editorPane = pane
                })) {
                    Text("回合").tag(EditorPane.rallies)
                    Text("多局精彩").tag(EditorPane.gameHighlights)
                    Text("比赛分析").tag(EditorPane.analysis)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

            }
            switch model.editorPane {
            case .scope:
                rangePane
            case .rallies:
                if let guided {
                    guidedPane(guided)
                } else if let review = coverageReview {
                    CoverageReviewPane(model: model, session: Binding(
                        get: { coverageReview?.id == review.id ? coverageReview ?? review : review },
                        set: { if coverageReview?.id == review.id { coverageReview = $0 } }
                    )) { continueReview in
                        model.pausePlayback()
                        let openReport = showMatchReviewAfterCoverage
                        resetCoverageReview()
                        if openReport {
                            showingMatchReview = true
                        } else if continueReview {
                            if let game = review.startGame { model.showReviewGame(game) }
                            model.startRallyReview()
                        }
                    }
                    .id(review.id)
                } else {
                    sidebar
                }
            case .gameHighlights:
                GameHighlightsPane(model: model, picks: $highlightPicks, export: exportSelectedHighlights)
            case .scoreboard:
                ScoreboardPane(model: model)
            case .analysis:
                MatchAnalysisPane(board: model.scoreboard, rallies: model.rallies, games: model.selectedGames,
                                  canPlay: model.playbackReady && model.operation == nil,
                                  play: { model.previewReportRallies($0) },
                                  compare: { openServeStudy(selected: $0) },
                                  saveGroup: { model.saveServeReviewGroup($0, ids: $1) },
                                  exportGame: { model.requestGameExport($0, analysis: $1) },
                                  setApproval: { ids, confirmed in model.setResultApproval(ids, confirmed: confirmed) },
                                  approvalEnabled: model.operation == nil,
                                  recordLanding: { id, side, landing in
                                      model.recordThirdBall(id, server: side, outcome: landing)
                                  })
            }
        }
    }

    private var sourceScoreControls: some View {
        VStack(alignment:.leading,spacing:5) {
            Button(model.scoreboard.sourceRegion == nil ? "使用原片比分…" : "重新框选原片比分…",
                   action: openSourceScorePicker)
            if model.scoreboard.sourceRegion != nil {
                HStack {
                    if model.showingEditor { Button("读取原片比分") { model.readSourceScore() } }
                    Button("关闭原片比分") { model.configureSourceScore(nil) }
                }.controlSize(.small)
            }
        }.disabled(model.operation != nil)
    }

    private func openSourceScorePicker() {
        showingClipSettings = false
        model.pausePlayback()
        choosingSourceScore = true
    }

    private var clipSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.clipMode == .highlights
                 ? "默认勾选评分最高的最多 10 段。"
                 : "默认勾选全部候选，包括很短的回合。")
                .font(.caption).foregroundStyle(.secondary)
            if model.clipMode == .highlights {
                Button("细查精彩球") {
                    showingClipSettings = false
                    startClipping(quick: false)
                }
                .disabled(model.operation != nil || model.rangeStart != nil)
                .help("逐段检查当前选中的录像，耗时较长")
            }
            HStack {
                Toggle("优先用画面识别回合", isOn: $model.useVideoForRallies)
                    .font(.callout)
                    .help("先标记球台四角。结合球路、选手动作和击球声识别回合。")
                if model.useVideoForRallies && model.scoringTable != nil {
                    Spacer()
                    Button("重标球台") { model.requestCutCalibration() }
                        .controlSize(.small)
                }
            }
            .disabled(model.operation != nil)
            if model.useVideoForRallies {
                Toggle("画面找发球", isOn: $model.useVisualServeDetection)
                    .font(.callout)
                    .disabled(model.operation != nil)
                    .help("适合固定横拍侧视角。用两端选手的动作找发球和停拍，击球声只在回合进行中辅助。")
            }
            sourceScoreControls
            Toggle("给无比分录像补记分", isOn: Binding(
                get: { model.supplementsScore }, set: { enabled in model.setSupplementScoring(enabled) }
            ))
            .font(.callout)
            .disabled(model.operation != nil)
            .disabled(model.scoreboard.sourceRegion != nil)
            .help("剪完回合后进入判分，成片按当前局或段显示比分。")
        }
        .padding(16)
        .frame(width: 300)
    }

    private func startClipping(quick: Bool = true) {
        if model.clipMode == .highlights { selectedRallyFilter = .highlight(.suggested) }
        if model.rallies.contains(where: \.isAutomatic) {
            quickOnReanalysis = quick
            confirmReanalysis = true
        } else {
            model.analyze(quickHighlights: quick)
        }
    }

    private var rangePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("播放位置").foregroundStyle(.secondary)
                    Spacer()
                    Text(formatTime(model.position)).monospacedDigit()
                }
                .font(.caption)
                DisclosureGroup("用播放位置精确选段") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button(model.rangeStart == nil ? "设起点" : "重设起点") { model.markRangeStart() }
                                .disabled(!model.canMarkRangeStart)
                            Button("设终点并加入") { model.finishRange() }
                                .disabled(!model.canFinishRange)
                        }
                        if let start = model.rangeStart {
                            HStack {
                                Text("起点 \(formatTime(start))").monospacedDigit()
                                Spacer()
                                Button("取消选段") { model.cancelRange() }
                            }
                        }
                    }
                    .padding(.top, 5)
                }
                .font(.caption)
            }
            .padding(14)
            Divider().overlay(line)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("待分析范围")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !model.analysisRanges.isEmpty {
                        Button("新增选段") { model.addRangeNearPlayhead() }
                            .controlSize(.small)
                            .disabled(!model.canDragRange)
                        Button("改为全片") { model.useFullVideo() }
                            .controlSize(.small)
                    }
                }
                if model.analysisRanges.isEmpty {
                    Label("拖动左侧蓝色把手选段，或使用全片。",
                          systemImage: "film")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    if model.analysisRanges.count > 4 {
                        ScrollView { selectedRangeRows }.frame(height: 146)
                    } else {
                        selectedRangeRows
                    }
                    Text("共 \(model.analysisRanges.count) 段 · \(formatTime(model.analysisDuration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if let range = model.focusedAnalysisRange, model.rangeStart == nil {
                        Divider().overlay(line)
                        Text("起止微调").font(.subheadline.weight(.semibold))
                        rangeNudgeRow("起点", time: range.start, start: true)
                        rangeNudgeRow("终点", time: range.end, start: false)
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(PanelStyle())
        .disabled(model.operation != nil)
    }

    private var selectedRangeRows: some View {
        VStack(spacing: 6) {
            ForEach(model.analysisRanges) { range in
                HStack(spacing: 8) {
                    Button { model.focusRange(range) } label: {
                        Text("\(formatTime(range.start)) – \(formatTime(range.end))")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(formatTime(range.start)) 至 \(formatTime(range.end))")
                    .accessibilityAddTraits(model.focusedAnalysisRange?.id == range.id ? .isSelected : [])
                    .help("选择要调整的片段")
                    Button { model.previewRange(range) } label: { Image(systemName: "play.circle") }
                        .buttonStyle(.borderless).disabled(!model.playbackReady)
                        .accessibilityLabel("预览此片段")
                    Button { model.removeRange(range) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("移除此分析范围")
                }
                .padding(8)
                .background(model.focusedAnalysisRange?.id == range.id ? accent.opacity(0.13) : canvas,
                            in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func rangeNudgeRow(_ title: String, time: Double, start: Bool, showPlayheadButton: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title).fontWeight(.medium)
            Text(formatTime(time)).monospacedDigit()
            Spacer(minLength: 4)
            Button("−0.1 秒") { model.nudgeAnalysisRange(start: start, by: -0.1) }
                .disabled(model.nudgedRange(start: start, by: -0.1) == nil)
                .accessibilityLabel(title + "提前 0.1 秒")
            Button("+0.1 秒") { model.nudgeAnalysisRange(start: start, by: 0.1) }
                .disabled(model.nudgedRange(start: start, by: 0.1) == nil)
                .accessibilityLabel(title + "延后 0.1 秒")
            if showPlayheadButton {
                Button("设为此处") { model.setAnalysisRangeBoundaryAtPlayhead(start: start) }
                    .disabled(model.rangeAdjustedToPlayhead(start: start) == nil)
                    .accessibilityLabel("将" + title + "设为播放位置")
            }
        }
        .font(.caption).controlSize(.small)
    }

    @State private var gameStartTarget: Double?
    @State private var priorPlayhead: Double?
    @State private var boundaryID: Double?

    private var offersGameStart: Bool {
        model.showingEditor && (model.editorPane == .rallies || model.editorPane == .analysis) &&
            model.clipMode == .allRallies && !model.selectedGames.isEmpty && splitDraft == nil && betweenDraft == nil
    }

    private var canAdjustGameStart: Bool {
        model.playbackReady && model.operation == nil && knife == nil && pictureTrimID == nil &&
            pictureDraft == nil && exportPicks == nil && model.currentGap == nil && coverageReview == nil
    }

    private func boundaryStart(_ game: GameMark) -> Double {
        let start = model.selectedSpans(for: game).first?.start ?? game.start
        return model.selectedGames.first?.id == game.id ? max(start, game.openingServeTime ?? start) : start
    }

    private func proposeGameStart(at time: Double, game: GameMark? = nil) {
        if gameStartTarget == nil { priorPlayhead = model.position }
        boundaryID = game?.id
        model.seek(to: time)
        gameStartTarget = model.position
    }

    private func closeGameStart(restore: Bool) {
        if restore, let priorPlayhead { model.seek(to: priorPlayhead) }
        priorPlayhead = nil
        gameStartTarget = nil
        boundaryID = nil
    }

    private var gameStartButton: some View {
        Button {
            let game = model.reviewGame
            proposeGameStart(at: boundaryStart(game), game: game)
        } label: {
            Label("调" + model.scoreboard.unit + "起点", systemImage: "flag")
        }
        .controlSize(.small).fixedSize()
        .help("定位原起点，拖动或按 0.1 秒微调；确认后才生效")
        .disabled(!canAdjustGameStart)
        .popover(isPresented: Binding(get: { gameStartTarget != nil }, set: { if !$0 { closeGameStart(restore: true) } })) {
            if let start = gameStartTarget { gameStartPanel(at: start) }
        }
    }

    private func gameStartPanel(at start: Double) -> some View {
        let unit = model.scoreboard.unit
        let games = model.selectedGames
        let target = games.first { $0.id == boundaryID }
        let clip = model.rallies.first { $0.start <= start && start < $0.end }
        let snapped = clip?.start ?? start
        let changes = model.gameStartChanges(at: snapped).filter { boundaryID == nil || $0.original.id == boundaryID }
        let clock = { (t: Double) in formatTime(model.navigationOffset(at: t), precise: true) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                        Button("第 \(index + 1) \(unit)起点") { proposeGameStart(at: boundaryStart(game), game: game) }
                    }
                } label: {
                    Text(target.map { "第 \(model.selectedGameNumber(at: $0.start)) \(unit)起点" } ?? "从这球分局")
                        .fontWeight(.semibold)
                }.fixedSize()
                Text(clock(start)).monospacedDigit().foregroundStyle(accent)
                Spacer()
                Button("取消") { closeGameStart(restore: true) }.controlSize(.small)
            }
            GameMarkerRail(model: model, trackHeight: 30, draft: start) { time in
                model.seek(to: time)
                gameStartTarget = model.position
            }
            HStack {
                if let target {
                    Button("原起点 " + clock(boundaryStart(target))) {
                        proposeGameStart(at: boundaryStart(target), game: target)
                    }
                }
                Spacer()
                if let priorPlayhead {
                    Button("用播放点 " + clock(priorPlayhead)) { proposeGameStart(at: priorPlayhead, game: target) }
                }
            }.font(.caption).controlSize(.small)
            if let target, target.id == games.first?.id {
                Text("首\(unit)保留选段开头，只调整第一球标记。").font(.caption).foregroundStyle(steel)
                Button("标记第一球 · " + clock(snapped)) {
                    model.setOpeningServeTime(snapped, for: target)
                    closeGameStart(restore: false)
                }
                .buttonStyle(.borderedProminent).tint(accent)
                .disabled(!model.selectedSpans(for: target).contains { $0.start <= snapped && snapped < $0.end })
            } else if changes.isEmpty {
                Text(target?.start == snapped ? "拖动上方时间轴，或点左右箭头微调。" : "无法移到这里。请避开其他分界、换边和首发标记。")
                    .font(.callout).foregroundStyle(steel)
                    .frame(minHeight: 34)
            }
            ForEach(changes, id: \.number) { change in
                let n = change.number
                let other = snapped < change.original.start ? n : n - 1
                Button {
                    if model.moveGameStart(change) {
                        closeGameStart(restore: false)
                        timelineSelection = nil
                        selectedRallyIDs.removeAll()
                        selectedRallyFilter = nil
                    }
                } label: {
                    HStack {
                        Text("确认第\(n)\(unit)从 " + clock(snapped) + " 开始").fontWeight(.semibold)
                        Spacer()
                        Text(change.moved.isEmpty ? "回合归属不变" : "\(change.moved.count) 球移到第\(other)\(unit)")
                            .font(.caption)
                    }
                    .padding(10).foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("落在回合内时取该球起点。剪点与逐球记分保留，可用 ⌘Z 撤销。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 380).padding(14)
    }

    @State private var listGameIDs: Set<Double>?

    private func setListGames(_ ids: Set<Double>?) {
        if !model.listPreviewIDs.isEmpty { model.pausePlayback() }
        listGameIDs = ids
        exportPicks = nil
        selectedRallyIDs = []
        rallySelectionAnchor = nil
    }

    private func gameButtons(inGrid: Bool = false) -> some View {
        ForEach(model.selectedGames) { game in
            let active = listGameIDs?.contains(game.id) ?? (model.reviewGame.id == game.id)
            Button {
                if var ids = listGameIDs {
                    if active { ids.remove(game.id) } else { ids.insert(game.id) }
                    setListGames(ids)
                } else if !active { model.showReviewGame(game.id) }
            } label: {
                Text("第\(model.selectedGameNumber(at: game.start))\(model.scoreboard.unit)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .frame(minWidth: inGrid ? 0 : 46, maxWidth: inGrid ? .infinity : nil, minHeight: 24)
                    .foregroundStyle(active ? gold : accent)
                    .background(active ? accent : canvas, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
        }
    }

    @State private var columnFilters: [LedgerField: Set<String>] = [:]
    @State private var selectedRallyFilter: RallyFilters?
    private var rallyFilter: RallyFilters {
        selectedRallyFilter ?? .highlight(model.clipMode == .highlights ? .suggested : .all)
    }

    // A temporary export never changes the persistent 成片 checkboxes.
    @State private var exportPicks: Set<UUID>?
    @State private var selectedRallyIDs: Set<UUID> = []
    @State private var rallySelectionAnchor: UUID?

    private func selectRallyRow(_ rally: Rally, in ids: [UUID]) {
        timelineSelection = nil
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift), let anchor = rallySelectionAnchor,
           let first = ids.firstIndex(of: anchor), let last = ids.firstIndex(of: rally.id) {
            selectedRallyIDs.formUnion(ids[min(first, last)...max(first, last)])
        } else if modifiers.contains(.command) {
            if selectedRallyIDs.remove(rally.id) != nil {
                if let remaining = model.rallies.first(where: { selectedRallyIDs.contains($0.id) && ids.contains($0.id) }) {
                    rallySelectionAnchor = remaining.id
                    model.select(remaining)
                } else { rallySelectionAnchor = nil }
                return
            }
            selectedRallyIDs.insert(rally.id)
            rallySelectionAnchor = rally.id
        } else {
            selectedRallyIDs = [rally.id]
            rallySelectionAnchor = rally.id
        }
        model.select(rally)
    }

    private func exportPicked(_ ids: Set<UUID>, mode: ExportMode = .combined) {
        guard !ids.isEmpty, model.operation == nil else { return }
        guard model.exportClips(ids: ids).count == ids.count else {
            model.errorMessage = "所选回合中有无法导出的片段。请先核对剪点，或取消选择这些片段。"
            return
        }
        model.pausePlayback()
        model.requestExport(mode, ids: ids)
    }

    private func poolButton(_ ids: Set<UUID> = []) -> some View {
        let count = model.techniqueMontage.count
        let adding = !ids.isEmpty && !ids.isSubset(of: Set(model.techniqueMontage.map(\.originalID)))
        return Button {
            if adding { model.addToMontage(ids) } else { openMontage() }
        } label: {
            Text(adding ? "加入剪辑池" : count == 0 ? "剪辑池" : "剪辑池 \(count)").monospacedDigit()
        }
        .fixedSize().disabled(model.currentProjectHistoryID == nil || model.operation != nil)
        .help(adding ? "追加所选回合，已在池中的保留原顺序和剪点" : "拖动排序、调整成片剪点、按顺序导出")
    }

    private func pickedExportButton(_ ids: Set<UUID>) -> some View {
        Button { exportPicked(ids) } label: {
            Label(ids.isEmpty ? "导出" : "导出 \(ids.count) 段", systemImage: "square.and.arrow.up")
                .monospacedDigit()
        }
        .buttonStyle(.borderedProminent).tint(accent).fixedSize()
        .disabled(ids.isEmpty || !model.playbackReady || model.operation != nil)
        .help("将 \(ids.count) 段按录像顺序合并为一个 MP4，保留成片勾选")
    }

    private func filteredExportMenu(_ ids: Set<UUID>) -> some View {
        Menu {
            Button("合成一个视频（\(ids.count) 球）…", systemImage: "film") {
                exportPicked(ids, mode: .combined)
            }
            Button("每个回合单独导出（\(ids.count) 个文件）…", systemImage: "folder") {
                exportPicked(ids, mode: .separate)
            }
        } label: {
            Label("导出筛选结果", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderedButton).fixedSize()
        .disabled(ids.isEmpty || !model.playbackReady || model.operation != nil)
        .help("按录像顺序合成一个 MP4 或每球单独保存，保留成片勾选")
    }

    private func exportPickerBar(_ picks: Set<UUID>, available: Set<UUID>) -> some View {
        let canExport = picks.isSubset(of: available)
        let all = !available.isEmpty && picks == available
        return HStack(spacing: 6) {
            Button("退出") { exportPicks = nil }.help("退出多选，清除本次临时选择")
            Button(all ? "清空" : "全选") { exportPicks = all ? [] : available }
                .disabled(available.isEmpty).help("只选择列表中可导出的回合")
            Spacer(minLength: 0)
            if listGameIDs == nil { mergePickedButton(picks) }
            if listGameIDs == nil, let pair = model.mergePair(picks) {
                Button {
                    model.previewTimelineRange(AnalysisRange(start: pair.first.start, end: max(pair.first.end, pair.second.end)))
                } label: { Label("试看", systemImage: "play.fill") }
                .help("连同中间的画面一起预览，不修改剪点")
            }
            poolButton(picks)
            playListButton(picks.intersection(listedPreviewIDs), title: "连播")
            pickedExportButton(picks).disabled(!canExport)
        }
        .controlSize(.small).padding(.horizontal, 9).padding(.vertical, 5)
        .disabled(model.operation != nil)
    }

    private func exportPickerRow(_ clip: Rally, number: Int, enabled: Bool) -> some View {
        let picked = exportPicks?.contains(clip.id) == true
        let board = model.scoreboard
        let award = board.award(for: clip)
        return Button {
            if picked { exportPicks?.remove(clip.id) }
            else { exportPicks?.insert(clip.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked ? accent : steel).font(.body)
                Text("第 \(number) 球").bold().fixedSize()
                if clip.starRating != nil { Image(systemName: "star.fill").foregroundStyle(amberInk) }
                if let award, !award.automatic {
                    Text(board.name(award.winner) + "得分").lineLimit(1)
                }
                Spacer(minLength: 2)
                if enabled {
                    Text(formatTime(model.navigationOffset(at: clip.start))).monospacedDigit()
                    Text(String(format: "%.1f 秒", clip.duration)).foregroundStyle(steel).fixedSize()
                } else { Text(clip.excludedAsDuplicate ? "已排除" : "导出前需核对").fixedSize() }
            }
            .font(.callout).padding(.horizontal, 7).frame(maxWidth: .infinity, minHeight: 30)
            .background(picked ? gold.opacity(0.33) : canvas, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(clip.excludedAsDuplicate || !model.includesRally(clip))
        .accessibilityValue(picked ? "已选" : "未选")
    }

    @State private var listedPreviewIDs: Set<UUID> = []
    private var filteringRallies: Bool { listGameIDs != nil || !columnFilters.isEmpty || rallyFilter != .highlight(.all) }

    private func playListButton(_ ids: Set<UUID>, title: String) -> some View {
        let active = !ids.isEmpty && model.listPreviewIDs == ids
        let paused = active && model.isRallyPreviewPaused
        let label = active ? (paused ? "继续" : "暂停") : title
        return Button { model.toggleListPreview(ids) } label: {
            Label(label, systemImage: active && !paused ? "pause.fill" : "play.fill")
        }
        .fixedSize().disabled(ids.isEmpty || !model.playbackReady || model.operation != nil)
        .help("只按原片顺序播放这 \(ids.count) 个回合")
    }

    private func filteredPoolButton(_ available: Set<UUID>, count: Int) -> some View {
        let additions = available.subtracting(model.techniqueMontage.map(\.originalID))
        let skipped = count - available.count
        let compact = ledgerWidth < 345
        let title = additions.isEmpty
            ? (skipped > 0 ? "\(skipped) 球待核对" : "已全部入池")
            : (compact ? "入池 \(additions.count)" : "加入剪辑池 \(additions.count)")
        let detail = skipped > 0 ? "，另有 \(skipped) 球需核对或已排除" : ""
        return Button { model.addToMontage(additions) } label: {
            Label(title, systemImage: additions.isEmpty ? (skipped > 0 ? "exclamationmark.circle" : "checkmark") : "plus")
                .monospacedDigit()
        }
        .controlSize(.small).fixedSize()
        .disabled(additions.isEmpty || model.currentProjectHistoryID == nil || model.operation != nil)
        .help("按原片顺序追加筛选结果中的 \(additions.count) 球，保留池内顺序和剪点" + detail)
    }

    @ViewBuilder private func activeFilters(count: Int, total: Int, playable: Set<UUID>, available: Set<UUID>) -> some View {
        if filteringRallies, exportPicks == nil {
            let hasFilters = !columnFilters.isEmpty || rallyFilter != .highlight(.all)
            let partial = available.count < count
            let summary = partial ? "可导出 \(available.count)/\(count) 球" : "\(count)/\(total) 球"
            let separateSummary = hasFilters || ledgerWidth < 345 || (partial && ledgerWidth < 450)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    playListButton(playable, title: ledgerWidth < 450 ? "连播" : "连播筛选结果")
                    if count > 0 {
                        filteredPoolButton(available, count: count)
                        filteredExportMenu(available)
                    }
                    if !separateSummary {
                        Text(ledgerWidth < 380 ? "\(count) 球" : summary).bold().monospacedDigit()
                    }
                }
                .controlSize(.small)
                if separateSummary {
                    HStack(spacing: 6) {
                        Text(summary).bold().monospacedDigit().fixedSize()
                            .help(partial ? "另有 \(count - available.count) 球需核对剪点或已排除" : "当前筛选球数 / 总球数")
                        if hasFilters { filterChips }
                    }
                }
            }
            .font(.caption).foregroundStyle(accent).padding(.horizontal, 9).padding(.bottom, 4)
        }
    }

    private func prepareFilterChange() {
        if betweenDraft?.review != nil { cancelBetweenPreview() }
        if !model.listPreviewIDs.isEmpty { model.pausePlayback() }
    }

    private func setColumn(_ field: LedgerField, to values: Set<String>) {
        prepareFilterChange()
        columnFilters[field] = values.isEmpty ? nil : values
    }

    private func filterChip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "xmark").font(.system(size: 8))
            }
            .padding(.horizontal, 6).frame(height: 20)
            .background(studioBlue.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain).help("移除筛选 · " + title)
        .accessibilityLabel("移除筛选 · " + title)
    }

    @ViewBuilder private var filterChips: some View {
        let filters = rallyFilter
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(filters.options.indices, id: \.self) { index in
                    let option = filters.options[index]
                    filterChip(option.title(board: model.scoreboard)) {
                        prepareFilterChange()
                        selectedRallyFilter = filters.toggling(option)
                    }
                }
                ForEach([LedgerField.number, .server, .player(ledgerFirst), .player(ledgerFirst.opposite),
                         .score, .stage, .hand, .reason, .highlight, .inclusion], id: \.self) { field in
                    if let values = columnFilters[field] {
                        ForEach(values.sorted(by: ledgerValueOrder), id: \.self) { value in
                            filterChip(value) { setColumn(field, to: values.subtracting([value])) }
                        }
                    }
                }
            }
        }
        Button("清空筛选") {
            prepareFilterChange()
            columnFilters.removeAll()
            selectedRallyFilter = .highlight(.all)
        }.buttonStyle(.plain).foregroundStyle(studioBlue).fixedSize()
    }

    // Keep keyboard navigation and the picture controls in the same order as the list,
    // including when the sidebar is collapsed.
    private func rallyListContent(ledger: RallyListScores? = nil) -> (
        scope: RallyListScope, base: [RallyListRow], rows: [RallyListRow], ranks: [UUID: Int], hasCandidates: Bool
    ) {
        let ranked = model.clipMode == .highlights ? model.rankedHighlights : []
        let ranks = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset + 1) })
        let hasVisualCandidates = model.clipMode == .highlights && model.rallies.contains { $0.reviewSuggestion?.exchange != nil }
        let gameIDs: Set<Double>? = model.clipMode == .allRallies ? (listGameIDs ?? [model.reviewGame.id]) : nil
        let scope = RallyListScope(board: model.scoreboard, rallies: model.rallies, gameIDs: gameIDs)
        let turns = scope.turns
        let baseRows = scope.rows.filter {
            rallyFilter.includes($0.rally, board: model.scoreboard, server: turns[$0.rally.id]?.player)
        }
        let columnScores = ledger ?? (columnFilters.isEmpty ? nil :
            RallyListScores(board: model.scoreboard, rallies: model.rallies, game: model.reviewGame))
        let filtered = columnScores.map { scores in
            columnFilters.isEmpty ? baseRows : baseRows.filter { ledgerMatches($0, scores: scores, turns: turns) }
        } ?? baseRows
        let rows = hasVisualCandidates && rallyFilter == .highlight(.suggested)
            ? filtered.filter { ranks[$0.rally.id] != nil }.sorted { ranks[$0.rally.id, default: 0] < ranks[$1.rally.id, default: 0] }
            : filtered
        return (scope, baseRows, rows, ranks, hasVisualCandidates)
    }

    private func navigationClips(_ rows: [RallyListRow]) -> [Rally] {
        let queue = model.listPreviewIDs
        if !queue.isEmpty { return model.rallies.filter { queue.contains($0.id) } }
        return rows.map(\.rally)
    }

    private var navigatingStars: Bool {
        !filteringRallies && model.listPreviewIDs.isEmpty && model.autoplay?.starsOnly == true
    }

    private func navigateRallies(previous: Bool) {
        let target: Rally?
        if navigatingStars, let clip = model.selection {
            target = model.highlightNeighbor(of: clip, previous: previous)
        } else {
            let clips = navigationClips(rallyListContent().rows)
            target = RallyListRow.neighbor(in: clips, selected: model.selectedID, previous: previous)
        }
        guard let target else { return }
        selectedRallyIDs = [target.id]
        rallySelectionAnchor = target.id
        if model.isPlaying || !model.listPreviewIDs.isEmpty {
            model.previewListItem(target)
        } else {
            model.select(target)
        }
    }

    private var sidebar: some View {
        let review = model.clipMode == .allRallies ? model.audit(for: model.reviewGame) : nil
        let ledger = (simpleReview || listGameIDs != nil) && exportPicks == nil
            ? RallyListScores(board: model.scoreboard, rallies: model.rallies, game: model.reviewGame) : nil
        let inlineGames = listGameIDs == nil && model.selectedGames.count <= (ledger == nil ? 2 : 1)
        let (scope, baseRows, rows, ranks, hasVisualCandidates) = rallyListContent(ledger: ledger)
        let turns = scope.turns
        let shortlistCount = min(10, ranks.count)
        let rowIDs = rows.map { $0.rally.id }
        let playable = Set(rows.compactMap { model.isFoldableRally($0.rally) && model.includesRally($0.rally) ? $0.rally.id : nil })
        let available = filteringRallies || exportPicks != nil
            ? Set(rows.compactMap { model.canExportRally($0.rally) ? $0.rally.id : nil }) : []
        let actions = listGameIDs == nil ? betweenRallyActions(rows) : [:]
        let picked = selectedRallyIDs.intersection(rowIDs)
        let canInclude = rows.contains { picked.contains($0.rally.id) && model.canExportRally($0.rally) }
        let risky = Set((review?.duplicates ?? []).map(\.id) + (review?.crossingBoundary ?? []).map(\.id))
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let ids = listGameIDs {
                        Text("已选 \(ids.count) \(model.scoreboard.unit)").font(.callout.bold())
                        Button("全选") { setListGames(Set(model.selectedGames.map(\.id))) }
                        Button("清空") { setListGames([]) }.disabled(ids.isEmpty)
                    } else if let review {
                        if inlineGames {
                            HStack(spacing: 4) { gameButtons() }
                        }
                        if let ledger {
                            playerTag(ledgerFirst)
                            if let total = ledger.points(before: model.gameRange(model.reviewGame).end) {
                                let score = ledgerPoints(total)
                                Text("\(score.left) : \(score.right)").font(.headline.monospacedDigit()).fixedSize()
                                    .foregroundStyle(gold).padding(.horizontal, 8).frame(height: 23)
                                    .background(accent, in: RoundedRectangle(cornerRadius: 5))
                            } else { Text("—").help("请核对本段起始比分") }
                            playerTag(ledgerFirst.opposite)
                        } else if let score = review.roundListScore {
                            Text("\(score.left):\(score.right)").monospacedDigit()
                                .help("本\(model.scoreboard.unit)已确认得分")
                        } else {
                            Text("—").help("本段记分低于起始比分，请核对记分")
                        }
                    } else { Text("回合").font(.headline) }
                    Spacer()
                    if listGameIDs == nil {
                        let clips = model.visibleRallies
                        Text("已核对 \(clips.count { !model.needsReview($0) })/\(clips.count)").font(.caption)
                    }
                    if review != nil && model.selectedGames.count > 1 {
                        Button(listGameIDs == nil ? "选多" + model.scoreboard.unit : "返回单" + model.scoreboard.unit) {
                            setListGames(listGameIDs == nil ? [model.reviewGame.id] : nil)
                        }
                        .disabled(betweenDraft != nil || splitDraft != nil || guided != nil || checkingCuts != nil || coverageReview != nil)
                        .help("选择多" + model.scoreboard.unit + "，一起筛选、连播或导出回合")
                    }
                    Button { showingDetectionSettings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless).accessibilityLabel("回合设置")
                        .popover(isPresented: $showingDetectionSettings) {
                            VStack(alignment: .leading, spacing: 10) {
                                if let rally = model.selection {
                                    let number = model.visibleRallies.firstIndex { $0.id == rally.id }.map { $0 + 1 }
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(number.map { "第 \($0) 球标记" } ?? "当前回合标记")
                                            .font(.caption.weight(.semibold)).foregroundStyle(accent)
                                        RallyMarkControls(rally: rally,
                                                          setRating: { model.setRallyRating($0, for: rally.id) },
                                                          setColor: { model.setRallyLabelColor($0, for: rally.id) })
                                    }
                                    Divider()
                                }
                                Toggle("原因旁显示拍次", isOn: $showStrokeInList)
                                Toggle("核对完成后自动下一球", isOn: $model.autoAdvanceReview)
                                if let review {
                                    Button("生成本局判分建议") { showingDetectionSettings = false; model.requestTableCalibration(game: model.reviewGame) }
                                        .disabled(review.pending.isEmpty && !review.pendingBoundaries.contains { !model.scoreboard.isConfirmed($0) })
                                }
                                rallyDetectionSettings
                            }.padding(14).frame(width: 310)
                        }
                }
                if ledger == nil, review != nil, let matchup = model.scoreboard.matchup(in: model.reviewGame) {
                    Label(matchup, systemImage: "person.2").font(.caption).foregroundStyle(steel).lineLimit(1)
                        .help(matchup)
                }
                if review != nil, !inlineGames {
                    let games = model.selectedGames.count
                    let rows = max(1, (games + 5) / 6)
                    let columns = max(1, (games + rows - 1) / rows)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: columns),
                              alignment: .leading, spacing: 4) {
                        gameButtons(inGrid: true)
                    }
                }
                if listGameIDs == nil {
                    ViewThatFits(in: .horizontal) {
                        reviewToolbar(hasGame: review != nil, showsLegend: true)
                        reviewToolbar(hasGame: review != nil, showsLegend: false)
                    }
                }
            }
            .controlSize(.small).disabled(model.operation != nil).padding(9)
            if hasVisualCandidates {
                HStack {
                    Picker("精彩类型", selection: $model.highlightFocus) {
                        ForEach(HighlightFocus.allCases) { focus in
                            Text(focus.rawValue).tag(focus)
                        }
                    }
                    .labelsHidden().fixedSize()
                    .onChange(of: model.highlightFocus) {
                        selectedRallyFilter = .highlight(.suggested)
                        model.pausePlayback()
                    }
                    .disabled(model.operation != nil)
                    Spacer()
                    Button {
                        if model.isPreviewingRallies { model.togglePlayback() }
                        else { model.previewTopHighlights() }
                    } label: {
                        Label(model.isRallyPreviewPaused ? "继续连播" : model.isPreviewingRallies ? "暂停连播" : shortlistCount == 0 ? "暂无候选" : "连播前 \(shortlistCount) 段",
                              systemImage: model.isPreviewingRallies && !model.isRallyPreviewPaused ? "pause.fill" : "play.fill")
                    }
                    .help("按画面证据排序预览，跳过其余片段")
                    .disabled(!model.playbackReady || model.operation != nil || (shortlistCount == 0 && !model.isPreviewingRallies))
                }
                .controlSize(.small).padding(.horizontal, 9).padding(.bottom, 7)
            }
            if model.showsPreviousDetection {
                Label("当前为旧识别结果，点「自动剪辑」按新范围和球网重算。", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.bottom, 6)
            }
            if listGameIDs == nil, let review, !model.rallies.isEmpty {
                let opening = model.openingCoverageGap(for: model.reviewGame)
                if let gap = opening ?? review.gaps.first(where: { gap in
                    gap.duration >= 24 && !actions.values.contains { $0.gap == gap }
                }) {
                    Button {
                        if model.canInsertRally(in: gap) {
                            beginBetweenPreview(gap, after: model.visibleRallies.prefix { $0.end <= gap.start }.count)
                        } else {
                            betweenDraft = nil
                            model.previewCoverageGap(gap, in: model.reviewGame)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.circle")
                            Text(opening == nil ? "疑似漏球 · \(formatTime(model.navigationOffset(at: gap.start)))" : "开局疑似漏球")
                            Spacer(minLength: 4)
                            Text("回看").fontWeight(.semibold)
                            Image(systemName: "play.fill")
                        }
                        .font(.caption)
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(gold.opacity(0.34), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 9).padding(.bottom, 7)
                    .disabled(model.operation != nil || !model.playbackReady)
                }
            }
            Divider().overlay(line)
            if let exportPicks {
                exportPickerBar(exportPicks, available: available)
                Text(listGameIDs == nil ? "选相邻两段可合并为一球 · 导出不改成片勾选" : "按原片顺序连播或导出 · 不改成片勾选")
                    .font(.caption).foregroundStyle(steel).padding(.horizontal, 10).padding(.bottom, 5)
            } else {
                HStack(spacing: 5) {
                    if ledger != nil && picked.count <= 1 {
                        Text("回合列表").font(.callout.bold()).foregroundStyle(accent)
                            .fixedSize()
                        Spacer(minLength: 1)
                    }
                    if picked.count <= 1, ledger == nil {
                        Text(model.clipMode == .highlights ? "精彩片段" : "回合列表")
                            .font(.caption.weight(.semibold)).fixedSize()
                    }
                    Button(listGameIDs == nil ? "多选" : "选回合") {
                        timelineSelection = nil
                        exportPicks = picked.count > 1 ? picked : []
                        selectedRallyIDs = []
                        rallySelectionAnchor = nil
                    }
                    .disabled(rowIDs.isEmpty).fixedSize().help("点选多个回合，连播或合并导出")
                    if picked.count <= 1 { poolButton() }
                    if picked.count > 1 {
                        poolButton(picked)
                        playListButton(picked.intersection(playable), title: "连播")
                        if listGameIDs == nil { mergePickedButton(picked) }
                        pickedExportButton(picked)
                        Button(role: .destructive) { requestDeletion(picked) } label: {
                            Image(systemName: "trash").foregroundStyle(pointRed)
                        }
                        .help("删除所选 \(picked.count) 个回合（Delete）")
                        .accessibilityLabel("删除所选 \(picked.count) 个回合")
                    }
                    if listGameIDs == nil, model.clipMode == .allRallies, picked.count <= 1 {
                        Button(ledger == nil ? "得失分建议" : "建议") { showingPointReasons.toggle() }
                            .disabled(!model.canReviewConfirmedRallies)
                            .fixedSize()
                            .help("分析本局画面，核对并采用得失分建议")
                            .popover(isPresented: $showingPointReasons) {
                                PointReasonsPanel(model: model) { showingPointReasons = false }.id(model.reviewGame.id)
                            }
                    }
                    Menu {
                        RallyFilterOptions(selection: Binding(get: { rallyFilter }, set: { filter in
                            prepareFilterChange()
                            selectedRallyFilter = filter
                        }), board: model.scoreboard, resetColumns: { columnFilters.removeAll() })
                        Divider()
                        Button("全选当前列表") {
                            timelineSelection = nil
                            selectedRallyIDs = Set(rowIDs)
                            rallySelectionAnchor = rowIDs.first
                        }
                        .keyboardShortcut("a", modifiers: .command).disabled(rowIDs.isEmpty)
                        playListButton(picked.intersection(playable), title: "连播所选回合")
                        Button("加入所选回合到成片") { model.setIncluded(true, ids: picked) }.disabled(!canInclude)
                        Button("从成片移除所选回合") { model.setIncluded(false, ids: picked) }.disabled(!canInclude)
                        Button("对比所选回合的发接发…") { openServeStudy(selected: picked) }
                            .disabled(picked.isEmpty || picked.count > ServeStudySettings.maxClips)
                    } label: {
                        Label(columnFilters.isEmpty ? rallyFilter.title(board: model.scoreboard) : "筛选", systemImage: "line.3.horizontal.decrease.circle").lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .help("筛选回合 · " + rallyFilter.title(board: model.scoreboard))
                }
                .font(.caption).controlSize(.small)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .disabled(model.operation != nil)
            }
            activeFilters(count: rows.count, total: scope.rows.count, playable: playable, available: available)
            if rows.isEmpty {
                if let ledger, !columnFilters.isEmpty, model.clipMode == .allRallies {
                    recordHeader(baseRows, scores: ledger, turns: turns)
                }
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 29, weight: .light)).foregroundStyle(.tertiary)
                    Text(listGameIDs?.isEmpty == true ? "点上方局号，可选多局" : columnFilters.isEmpty && rallyFilter == .highlight(.all) ? "还没有回合" : "没有符合筛选条件的回合")
                        .font(.callout.weight(.medium))
                    if rallyFilter == .highlight(.suggested), !model.visibleRallies.isEmpty {
                        Text(hasVisualCandidates ? "可切换精彩类型，或在「全部回合」里手动挑选。" :
                             "可切换到「全部回合」手动挑选，或开启画面识别后重新分析。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if rallyFilter.filtersByServer, !model.visibleRallies.isEmpty, turns.isEmpty {
                        Text("在记分牌点一次「谁先发」，本局自动换发。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if listGameIDs == nil, columnFilters.isEmpty, rallyFilter == .highlight(.all), model.source != nil {
                        Text(model.clipMode == .highlights ? "点「快速找精彩」筛选当前录像。" :
                             "点「自动剪辑」找出回合，\n也可以从播放位置添加片段。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if exportPicks == nil, model.clipMode == .allRallies {
                    let board = model.scoreboard
                    if let draft = betweenDraft {
                        Label(betweenTitle(draft), systemImage: draft.junction != nil ? "slider.horizontal.3" : (draft.merge == nil ? "scissors" : "arrow.triangle.merge"))
                            .font(.callout.bold()).foregroundStyle(amberInk)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .padding(.horizontal, 10).background(gold.opacity(0.17))
                    } else if let clip = model.selection, let index = model.visibleRallies.firstIndex(where: { $0.id == clip.id }),
                       rowIDs.contains(clip.id), picked.count <= 1 {
                        if ledger == nil {
                            serviceHeader(clip, number: index + 1, turn: turns[clip.id])
                        }
                    }
                    if let ledger {
                        if listGameIDs == nil, let expected = model.reviewGame.expected, let review, expected != review.confirmed {
                            scoreDifference(expected: expected, recorded: review.confirmed)
                        }
                        recordHeader(baseRows, scores: ledger, turns: turns)
                    } else {
                        let label = board.markedPlayer.map { board.lineupName($0, in: model.reviewGame) + "得失分" } ?? "得失分原因"
                        rallyColumns("回合", note: label, symbol: nil) { side in
                            Text(board.lineupName(side, in: model.reviewGame))
                        }
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                    }
                }
                GeometryReader { geometry in
                    let list = rallyRows(rows, ids: rowIDs, risky: risky, turns: turns, ranks: ranks, actions: actions, ledger: ledger)
                    if listGameIDs != nil {
                        list
                    } else if simpleReview, exportPicks == nil, selectedRallyIDs.count <= 1 {
                        VStack(spacing: 0) {
                            list.frame(maxHeight: .infinity)
                            Divider()
                            listTools(model.selection.flatMap { rowIDs.contains($0.id) ? $0 : nil })
                        }
                    } else if exportPicks == nil, let rally = model.selection, rowIDs.contains(rally.id) {
                        let rowHeight: CGFloat = model.clipMode == .highlights ? 43 : 30
                        let limits = WorkspaceSizing.listLimits(for: geometry.size.height, rowHeight: rowHeight,
                                                                 count: rows.count,
                                                                 editorHeight: checkingCuts != nil ? 225 : (model.clipMode == .allRallies ? 166 : 110))
                        let preferred = rallyListHeight > 0 ? rallyListHeight : rowHeight * 6
                        let height = WorkspaceSizing.clamp(preferred, to: limits)
                        VStack(spacing: 0) {
                            list.frame(height: height)
                            if limits.lowerBound < limits.upperBound {
                                WorkspaceDivider(axis: .vertical, label: "回合列表高度", size: height, limits: limits,
                                                 change: { rallyListHeight = $0 }, reset: { rallyListHeight = 0 })
                            } else {
                                Divider().overlay(line)
                            }
                            rallyEditor(rally)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .disabled(model.operation != nil)
                        }
                    } else {
                        list
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: {
            ledgerWidth = $0
        }
        .onChange(of: model.clipMode) { selectedRallyFilter = nil; exportPicks = nil; listGameIDs = nil; columnFilters.removeAll() }
        .onChange(of: model.reviewGame.id) { if listGameIDs == nil { columnFilters.removeAll() } }
        .onChange(of: model.selectedGames.map(\.id)) { _, games in
            if let ids = listGameIDs { setListGames(games.count > 1 ? ids.intersection(games) : nil) }
        }
        .onChange(of: showStrokeInList) { if !showStrokeInList { columnFilters[.stage] = nil } }
        .onChange(of: playable, initial: true) {
            listedPreviewIDs = playable
            if !model.listPreviewIDs.isEmpty && !model.listPreviewIDs.isSubset(of: playable) { model.pausePlayback() }
        }
        .onDisappear { listedPreviewIDs = [] }
        .onChange(of: rowIDs) {
            exportPicks?.formIntersection(rowIDs)
            selectedRallyIDs.formIntersection(rowIDs)
            if let anchor = rallySelectionAnchor, !rowIDs.contains(anchor) { rallySelectionAnchor = nil }
        }
        .modifier(PanelStyle())
    }

    private func reviewToolbar(hasGame: Bool, showsLegend: Bool) -> some View {
        HStack(spacing: 5) {
            if hasGame { openingServerMenu(model.reviewGame) }
            if hasGame, model.clipMode == .allRallies {
                Button { startGuided(model.reviewGame) } label: {
                    Label("连续复盘", systemImage: "play.fill")
                }.buttonStyle(.borderedProminent).tint(accent).disabled(!model.playbackReady)
                .help("依次核对本局漏球、剪点和得分。点选后自动进入下一项。")
                Menu("单项") {
                    Button("只判分") { startQuickReview(model.reviewGame) }
                        .disabled(!model.playbackReady || model.quickPoints(in: model.reviewGame).isEmpty)
                        .help("只看本局待判球的末拍，按 1 或 2 记分后自动下一球")
                    Button("只补原因") { startGuided(model.reviewGame, reasons: true) }
                    Button(checkingCuts == nil ? "核回合" : "退出核对") {
                        if checkingCuts == nil { startCutReview(model.reviewGame) }
                        else { checkingCuts = nil; model.pausePlayback() }
                    }
                    .disabled(checkingCuts == nil && model.pendingCuts(in: model.reviewGame).isEmpty)
                    Button("只看疑点") { beginCoverageReview(for: [model.reviewGame]) }
                        .disabled(currentCoverageFindings.isEmpty)
                    Button("逐球核对") { model.startRallyReview() }
                }.fixedSize().disabled(!model.playbackReady)
                if checkingCuts != nil {
                    Button("退出核对") { checkingCuts = nil; model.pausePlayback() }
                }
            } else {
                Button("开始核对") {
                    if rallyFilter.requiresConfirmedScore { selectedRallyFilter = .highlight(.all) }
                    if !hasGame || !beginCoverageReview(for: [model.reviewGame]) { model.startRallyReview() }
                }
                .disabled(model.firstRallyToReview == nil && (!hasGame || currentCoverageFindings.isEmpty))
            }
            if hasGame {
                if !model.scoreboard.inferredGameStarts(in: model.rallies).isEmpty {
                    Button("按比分分局") { model.splitGamesFromScores() }
                }
                Button("待核对清单") { showingGameAudit.toggle() }.popover(isPresented: $showingGameAudit) {
                    GameAuditPanel(model: model, game: model.reviewGame, start: { game, findings in
                        showingGameAudit = false
                        coverageReview = CoverageReviewSession([(game, findings)])
                    }, dismiss: { showingGameAudit = false }).id(model.reviewGame.id)
                }
            }
            Spacer(minLength: 0)
            if showsLegend && !simpleReview {
                HStack(spacing: 2) {
                    servicePaddle
                    Text("发球")
                    pointBadge("+1")
                    Text("得分")
                }.font(.caption2).fixedSize()
            }
        }
    }

    private var currentCoverageFindings: [CoverageFinding] {
        model.coverageFindings(for: model.reviewGame, audit: model.audit(for: model.reviewGame))
    }

    @discardableResult
    private func beginCoverageReview(for games: [GameMark]) -> Bool {
        let session = CoverageReviewSession(games.map { ($0, model.coverageFindings(for: $0, audit: model.audit(for: $0))) })
        guard !session.items.isEmpty else { return false }
        showingGameAudit = false
        checkingCuts = nil
        selectedRallyFilter = .highlight(.all)
        model.editorPane = .rallies
        coverageReview = session
        return true
    }

    private func resetCoverageReview() {
        coverageReview = nil
        showMatchReviewAfterCoverage = false
    }

    private func serviceHeader(_ clip: Rally, number: Int, turn: Scoreboard.ServiceTurn?) -> some View {
        let board = model.scoreboard
        let game = model.reviewGame
        let rule = board.serviceRule(for: game)
        return HStack(spacing: 6) {
            Text("第 \(number) 球").fontWeight(.semibold).fixedSize()
            Divider().frame(height: 14)
            if board.isNoServeSegment(clip) || clip.excludedAsDuplicate {
                Text("无发球").foregroundStyle(steel)
            } else {
                if turn != nil { servicePaddle }
                RallyServerMenu(model: model, game: game, clip: clip, turn: turn)
                    .fontWeight(.semibold).frame(maxWidth: 136, alignment: .leading)
                if let order = turn?.numberInRun, rule.rawValue > 1 {
                    Text("第 \(order) 发").foregroundStyle(steel).fixedSize()
                }
            }
            Spacer(minLength: 0)
            Menu(rule.label) { ServiceRuleOptions(model: model, game: game) }
                .fixedSize().help("本" + board.unit + "换发规则")
        }
        .font(.callout).foregroundStyle(accent).controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
        .disabled(model.operation != nil)
    }

    private struct BetweenRallyActions {
        let gap: AnalysisRange?
        let merge: StudioModel.MergePreview?
        let junction: StudioModel.TwoRallyPreview?
        var hasTools: Bool { junction != nil || merge != nil || (gap?.duration ?? 0) >= Rally.minimumLength }
    }

    // A filter may hide a third rally. A merge is still possible with no insertable gap.
    private func betweenRallyActions(_ rows: [RallyListRow]) -> [UUID: BetweenRallyActions] {
        guard exportPicks == nil, selectedRallyIDs.count <= 1, model.clipMode == .allRallies else { return [:] }
        var result: [UUID: BetweenRallyActions] = [:]
        for (a, b) in zip(rows, rows.dropFirst()) where b.number == a.number + 1 {
            let span = AnalysisRange(start: a.rally.end, end: b.rally.start)
            let gap = model.canPreviewGap(in: span) ? span : nil
            let ids: Set<UUID> = [a.rally.id, b.rally.id]
            let merge = model.mergePreview(ids)
            let junction = model.junctionPreview(ids)
            if gap != nil || merge != nil || junction != nil {
                result[a.rally.id] = BetweenRallyActions(gap: gap, merge: merge, junction: junction)
            }
        }
        return result
    }

    private func betweenTitle(_ draft: BetweenDraft) -> String {
        if let number = splittingNumber { return "拆分第 \(number) 球 · 确认后继续调衔接" }
        if draft.junction != nil { return "调衔接 · 第 \(draft.after) 和 \(draft.after + 1) 球" }
        if draft.merge != nil { return "预览合并 · 第 \(draft.after) 和 \(draft.after + 1) 球" }
        if draft.after == 0 { return "开局补球" }
        if draft.after == model.visibleRallies.count { return "末尾补球" }
        return "第 \(draft.after) 与 \(draft.after + 1) 球之间补球"
    }

    private func beginBetweenPreview(_ gap: AnalysisRange, after: Int, merge: StudioModel.MergePreview? = nil,
                                     review: StudioModel.JunctionReview? = nil,
                                     returningTo origin: StudioModel.JunctionReview? = nil) {
        let junction = review?.draft
        var track = gap
        guard model.playbackReady else { return }
        if let junction {
            guard model.isCurrentPair(junction) else { return }
        } else if let merge {
            guard let available = model.mergeTrack(for: merge) else { return }
            track = available
        } else if let origin {
            guard model.insertionGap(for: origin) == gap else { return }
        } else if !model.canInsertRally(in: gap) { return }
        if junction == nil && betweenDraft?.junction == nil && betweenDraft?.gap == track && betweenDraft?.merge == merge {
            model.previewTimelineRange(betweenDraft?.bounds ?? gap)
            return
        }
        let fromPausedGap = model.currentGap == gap && betweenDraft == nil && splitDraft == nil && merge == nil && junction == nil
        let bounds: AnalysisRange
        if fromPausedGap {
            guard let selection = model.prepareGapInsertion(in: gap) else { return }
            bounds = selection
        } else {
            bounds = gap
        }
        let draft = BetweenDraft(gap: track, merge: merge, after: after, previousID: betweenDraft?.previousID ?? model.selectedID,
                             previousTime: betweenDraft?.previousTime ?? model.position,
                             cutReview: merge == nil ? nil : checkingCuts, bounds: bounds, fromPausedGap: fromPausedGap,
                             review: review, returnReview: origin)
        checkingCuts = nil
        guided = nil
        detailID = nil
        timelineSelection = nil
        selectedRallyIDs = []
        rallySelectionAnchor = nil
        splitDraft = nil
        betweenDraft = draft
        model.selectedID = nil
        if let junction {
            splitFirst = true
            splitPlayback = .junction
            model.previewPair(junction, part: .junction)
        } else if !fromPausedGap {
            model.previewTimelineRange(gap)
        }
    }

    private func cancelBetweenPreview() {
        guard let draft = betweenDraft else { return }
        splitDraft = nil
        if let review = draft.returnReview, model.isCurrentPair(review.draft) {
            showJunction(review)
            return
        }
        betweenDraft = nil
        if let game = draft.cutReview { checkingCuts = game }
        model.selectedID = draft.previousID.flatMap { id in model.rallies.contains { $0.id == id } ? id : nil }
        if draft.fromPausedGap && model.canPreviewGap(in: draft.gap) {
            model.seekInGap(draft.gap, to: draft.previousTime)
        } else {
            model.seek(to: draft.previousTime)
        }
    }

    private func toggleBetweenPreview(_ bounds: AnalysisRange) {
        if model.isPlaying { model.pausePlayback() }
        else { model.previewTimelineRange(bounds) }
    }

    private func gapButton(_ gap: AnalysisRange, after number: Int, compact: Bool = false) -> some View {
        let active = model.currentGap == gap
        let playing = model.previewingGap == gap
        let elapsed = min(gap.duration, max(0, model.position - gap.start))
        let duration = String(format: "%.1f", gap.duration)
        let icon = playing ? "pause.fill" : active && model.gapAtEnd ? "arrow.counterclockwise" : "play.fill"
        return Button {
            guard model.rallyNumber(before: gap) == number else { return }
            model.toggleGapPreview(gap)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                if active && !compact {
                    Text(String(format: "%.1f / %@ 秒", elapsed, duration))
                } else {
                    Text((compact ? "" : "空档 ") + duration + " 秒")
                }
            }
            .font(.caption.monospacedDigit().weight(.semibold)).fixedSize()
            .frame(minHeight: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(accent)
        .disabled(!model.playbackReady || pictureDraft != nil || pictureTrimID != nil ||
                  knife != nil || splitDraft != nil || betweenDraft != nil)
        .accessibilityLabel("第 \(number) 球后空档 \(duration) 秒，" + (playing ? "暂停" : "播放"))
        .help(playing ? "暂停空档预览" : "预览第 \(number) 球后的空档")
    }

    private func gapFooter(_ item: RallyListRow, pair: BetweenRallyActions,
                           groups: [StudioModel.JunctionReview.Group]) -> some View {
        let watching = pair.gap != nil && pair.gap == model.currentGap
        return HStack(spacing: 5) {
            Text("第 \(item.number) 球后").foregroundStyle(steel).fixedSize()
            if let gap = pair.gap {
                gapButton(gap, after: item.number, compact: narrowRallyList)
            }
            Spacer(minLength: 0)
            if watching, let gap = pair.gap {
                Button("＋补球") { beginGapInsertion(gap) }
                    .disabled(!model.canInsertRally(in: gap))
                Button("没漏球，下一处") { model.confirmGapAndAdvance(gap) }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled(!model.playbackReady)
            } else if pair.hasTools {
                betweenButtons(pair, after: item.number, groups: groups)
            }
        }
        .font(.caption.weight(.medium)).controlSize(.small).lineLimit(1)
        .padding(.horizontal, 7).frame(height: 34).background(panel)
        .overlay(alignment: .top) { Divider() }
    }

    private func betweenButtons(_ actions: BetweenRallyActions, after number: Int,
                                groups: [StudioModel.JunctionReview.Group]) -> some View {
        let active = betweenDraft?.after == number
        let inset: CGFloat = narrowRallyList ? 3 : 6
        return HStack(spacing: narrowRallyList ? 2 : 4) {
            if let gap = actions.gap, gap.duration >= Rally.minimumLength {
                Button { beginBetweenPreview(gap, after: number) } label: {
                    Label("补球", systemImage: "plus")
                        .padding(.horizontal, inset).frame(height: 20).contentShape(Rectangle())
                }
                .background(active && betweenDraft?.merge == nil && betweenDraft?.junction == nil ? gold.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("在第 \(number) 和 \(number + 1) 球之间补球")
                .help("查看空档，拖动起点和终点后加入回合")
            }
            if let junction = actions.junction, let index = groups.firstIndex(where: { $0.number == number }) {
                if let gap = actions.gap, gap.duration >= Rally.minimumLength { Divider().frame(height: 11) }
                let item = betweenDraft?.review?.groups.first { $0.draft.clip.id == junction.clip.id }
                let pending = item?.draft.hasChanges == true
                let checked = item?.checked == true && !pending
                Button {
                    navigateJunction(to: index, groups: groups)
                } label: {
                    Label(pending && !active ? "已暂存" : checked ? "已确认" : "调衔接",
                          systemImage: checked ? "checkmark" : "slider.horizontal.3")
                        .foregroundStyle(pending ? amberInk : steel)
                        .padding(.horizontal, inset).frame(height: 20).contentShape(Rectangle())
                }
                .background(active && betweenDraft?.junction != nil ? gold.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("调整第 \(number) 和 \(number + 1) 球的衔接")
                .help("在画面下方调整前球终点和后球起点，连看后一起保存")
            }
            if let merge = actions.merge {
                if actions.junction != nil || (actions.gap?.duration ?? 0) >= Rally.minimumLength { Divider().frame(height: 11) }
                Button { beginBetweenPreview(merge.span, after: number, merge: merge) } label: {
                    Label("合并", systemImage: "arrow.triangle.merge")
                        .padding(.horizontal, inset).frame(height: 20).contentShape(Rectangle())
                }
                .background(betweenDraft?.merge == merge ? gold.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("预览合并第 \(number) 和 \(number + 1) 球")
                .help("从前一球开始连续播放到后一球结束，确认后才合并")
            }
        }
        .font(.caption.weight(.medium)).foregroundStyle(steel)
        .buttonStyle(.plain).disabled(!model.playbackReady)
        .lineLimit(1).padding(.horizontal, 4)
        .background(steel.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(line).allowsHitTesting(false) }
    }

    private func rallyBoundary(_ item: RallyListRow, actions: BetweenRallyActions,
                               groups: [StudioModel.JunctionReview.Group], expanded: Bool, floating: Bool = false) -> some View {
        let status = betweenDraft?.review?.groups.first { $0.draft.clip.id == item.rally.id }
        let pending = status?.draft.hasChanges == true
        return Color.clear
            .frame(height: 20)
            .overlay {
                if expanded || (hoveredLedgerRow == item.id && betweenDraft == nil && splitDraft == nil) {
                    // Keep the preview target under the pointer when edit tools appear.
                    HStack(spacing: 3) {
                        Spacer(minLength: 0)
                        if expanded && actions.hasTools {
                            betweenButtons(actions, after: item.number, groups: groups)
                                .background(panel, in: RoundedRectangle(cornerRadius: 6))
                                .shadow(color: accent.opacity(0.14), radius: 2, y: 1)
                        }
                        Spacer(minLength: 0)
                        if let gap = actions.gap {
                            gapButton(gap, after: item.number, compact: true)
                                .padding(.horizontal, 6)
                                .background(panel, in: Capsule())
                                .overlay { Capsule().strokeBorder(line).allowsHitTesting(false) }
                                .shadow(color: accent.opacity(0.14), radius: 2, y: 1)
                                .padding(.trailing, 2)
                        }
                    }
                } else if pending || status?.checked == true {
                    Image(systemName: pending ? "circle.fill" : "checkmark")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(pending ? amberInk : steel)
                        .accessibilityLabel(pending ? "衔接已暂存" : "衔接已确认")
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredBoundary = item.id }
                else if hoveredBoundary == item.id { hoveredBoundary = nil }
            }
            .onDisappear {
                if hoveredBoundary == item.id { hoveredBoundary = nil }
            }
            .frame(height: floating ? RallyLedgerLayout.toolHeight : 12)
    }

    private func showJunction(_ review: StudioModel.JunctionReview) {
        let pair = review.draft
        beginBetweenPreview(AnalysisRange(start: pair.clip.start, end: pair.end),
                            after: review.groups[review.index].number, review: review)
    }

    private func navigateJunction(to index: Int, groups: [StudioModel.JunctionReview.Group]) {
        guard groups.indices.contains(index) else { return }
        if var review = betweenDraft?.review {
            let target = groups[index].draft
            guard let index = review.groups.firstIndex(where: {
                $0.draft.clip.id == target.clip.id && $0.draft.following?.id == target.following?.id
            }) else { return }
            if review.index == index && splitDraft == nil { playSplit(review.draft, part: .junction); return }
            guard review.move(to: index, in: model) else { return }
            showJunction(review)
        } else {
            showJunction(.init(groups: groups, index: index))
        }
    }

    private func confirmAndContinue() {
        guard var review = betweenDraft?.review else { return }
        if review.finished {
            if let pending = review.pending {
                navigateJunction(to: pending, groups: review.groups)
            } else {
                betweenDraft = nil
                model.selectedID = review.draft.following?.id
                model.seek(to: review.draft.secondStart)
            }
            return
        }
        let last = review.isLast
        guard review.confirm(in: model) else { return }
        if last {
            model.pausePlayback()
            betweenDraft?.review = review
        } else {
            showJunction(review)
        }
    }

    private func restoreJunction() {
        guard var review = betweenDraft?.review else { return }
        if review.draft.hasChanges {
            guard let next = review.draft.following,
                  let original = model.junctionPreview([review.draft.clip.id, next.id]) else { return }
            review.draft = original
        } else if !review.undo(in: model) { return }
        showJunction(review)
    }

    private func junctionNeighbour(_ review: StudioModel.JunctionReview, previous: Bool) -> some View {
        let target = review.index + (previous ? -1 : 1)
        let group = review.groups.indices.contains(target) ? review.groups[target] : nil
        let title = previous ? "上一组" : "下一组"
        let frame = group.map { max($0.draft.clip.start, $0.draft.firstEnd - 1) }
        return Button { navigateJunction(to: target, groups: review.groups) } label: {
            HStack(spacing: 8) {
                if previous { Image(systemName: "chevron.left") }
                if previous, let frame { JunctionThumbnail(model: model, time: frame) }
                VStack(alignment: previous ? .leading : .trailing, spacing: 1) {
                    Text(title).font(.callout.bold())
                    if let group {
                        Text("\(group.number) → \(group.number + 1) 球").monospacedDigit()
                    } else {
                        Text(previous ? "已到开头" : "已到末尾")
                    }
                }
                if !previous, let frame { JunctionThumbnail(model: model, time: frame) }
                if !previous { Image(systemName: "chevron.right") }
            }
            .font(.caption).foregroundStyle(accent)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(panel, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(group == nil).opacity(group == nil ? 0.45 : 1)
        .help("只切换预览，未确认的调整会暂存到退出调衔接为止")
    }

    private func junctionRepairButtons(_ review: StudioModel.JunctionReview) -> some View {
        let pair = review.draft
        let number = review.groups[review.index].number
        let gap = model.insertionGap(for: review)
        let merge = pair.following.flatMap { model.mergePreview([pair.clip.id, $0.id]) }
        return HStack(spacing: 5) {
            Button {
                if let gap { beginBetweenPreview(gap, after: number, returningTo: review) }
            } label: {
                Label("补球", systemImage: "plus")
            }
            .disabled(gap == nil)
            .help(gap == nil ? "两球之间需留出空档，并保留原记分点" : "播放这段空档，拖动两端选出漏球")
            Button {
                if let merge { beginBetweenPreview(merge.span, after: number, merge: merge, returningTo: review) }
            } label: {
                Label("合并", systemImage: "arrow.triangle.merge")
            }
            .disabled(merge == nil)
            .help(merge == nil ? "两球间有独立记分点，不能合并" : "接回中间画面，预览后再确认合并")
        }
        .fixedSize()
    }

    private func junctionControls(_ review: StudioModel.JunctionReview) -> some View {
        let draft = review.draft
        let group = review.groups[review.index]
        let conflict = model.conflictsWithScore(draft)
        let fits = review.fitsNeighbours(draft, at: review.index)
        let title = review.finished ? (review.pending == nil ? "完成" : "回到暂存组") :
            (review.isLast ? "确认本组" : "确认并看下一组")
        return VStack(spacing: 5) {
            HStack(spacing: 3) {
                ForEach(review.groups.indices, id: \.self) { i in
                    let item = review.groups[i]
                    Capsule().fill(i == review.index ? gold : (item.checked && !item.draft.hasChanges ? accent : line))
                        .frame(height: 4)
                }
            }
            HStack(spacing: 7) {
                Text("第 \(group.number)、\(group.number + 1) 球").fontWeight(.semibold)
                Text("\(review.index + 1) / \(review.groups.count) 组").monospacedDigit().foregroundStyle(steel)
                splitButton(draft, .junction, "看衔接")
                    .help("跳过空档，预览前球末尾和后球开头各 3 秒")
                splitButton(draft, .both, "连看两球")
                Divider().frame(height: 14)
                junctionRepairButtons(review)
                Spacer(minLength: 0)
                if conflict || !fits {
                    Text(conflict ? "请保留原记分点" : "与邻组草稿冲突").foregroundStyle(amberInk)
                } else if draft.hasChanges {
                    Text("待确认").foregroundStyle(amberInk)
                } else if group.checked {
                    Label("已确认", systemImage: "checkmark").foregroundStyle(steel)
                }
                if let action = review.undoableAction {
                    let undoTitle = switch action {
                    case .deletion: "撤销删除"
                    case .score: "撤销记分"
                    case .correction: "撤销改判"
                    case .timing: "撤销调时"
                    case .reason: "撤销原因"
                    case .server: "撤销换发"
                    }
                    Button(undoTitle) {
                        var restored = review
                        if restored.undoLastAction(in: model) { showJunction(restored) }
                    }
                } else {
                    Button(draft.hasChanges ? "还原" : "撤销", action: restoreJunction)
                        .disabled(!draft.hasChanges && !review.canUndo)
                }
                Button(review.pending == nil ? "退出" : "放弃草稿并退出", action: cancelBetweenPreview)
                    .help("保留已确认的剪点，丢弃本次未确认的调整")
            }
            .font(.callout).controlSize(.small)
            PairTrimRail(model: model, draft: draft, split: beginJunctionSplit, remove: { id in
                requestDeletion([id], junction: review)
            }) { updated, first in
                guard activePair == draft else { return }
                adjustSplit(updated, first: first, preview: true)
            }
            .id(group.number)
            if let next = draft.following {
                let turns = model.scoreboard.serviceTurns(in: model.rallies(in: model.reviewGame))
                let changes = model.scoreboard.allChanges
                HStack(spacing: 10) {
                    junctionPoint(review, clip: draft.clip, number: group.number, first: true, turn: turns[draft.clip.id], changes: changes)
                    Divider().frame(height: 48)
                    junctionPoint(review, clip: next, number: group.number + 1, first: false, turn: turns[next.id], changes: changes)
                }
            }
            HStack(spacing: 8) {
                junctionNeighbour(review, previous: true)
                Button(action: confirmAndContinue) {
                    Label(title, systemImage: review.finished && review.pending != nil ? "arrow.uturn.left" : "checkmark")
                        .font(.body.bold()).foregroundStyle(accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(gold, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(conflict || !fits || !model.isCurrentPair(draft))
                .opacity(conflict || !fits ? 0.45 : 1)
                junctionNeighbour(review, previous: false)
            }
        }
    }

    private func junctionPoint(_ review: StudioModel.JunctionReview, clip: Rally, number: Int,
                               first: Bool, turn: Scoreboard.ServiceTurn?, changes: [ScoreCue]) -> some View {
        let pair = review.draft
        let part: StudioModel.TwoRallyPreview.Playback = first ? .first : .second
        return JunctionPointControl(model: model, pair: pair, clip: clip, number: number, first: first, turn: turn,
            endScore: model.scoreboard.rallyEndScore(for: clip, changes: changes),
            track: review.scoreTrack(for: clip.id),
            moveScore: { track, time in
                guard splitDraft == nil, var current = betweenDraft?.review, current.draft == pair,
                      current.moveScore(track, to: time, in: model) else { return }
                splitPlayback = part
                betweenDraft?.review = current
            },
            playing: model.isPlaying && splitPlayback == part, play: { playSplit(pair, part: part) },
            changeServer: { side, lastServe in
                guard splitDraft == nil, var review = betweenDraft?.review, review.draft == pair,
                      review.changeServer(side, for: clip.id, lastServe: lastServe, in: model) else { return }
                betweenDraft?.review = review
            },
            reverseWinner: { point in
                guard splitDraft == nil, var review = betweenDraft?.review, review.draft == pair,
                      review.reverseWinner(point, in: model) else { return }
                betweenDraft?.review = review
            },
            save: { original, choice, reason in
                guard splitDraft == nil, var review = betweenDraft?.review, review.draft == original,
                      review.recordPoint(choice, reason: reason, in: model) else {
                    model.errorMessage = "无法记分，请核对当前回合、记分点和得分方。"
                    return
                }
                betweenDraft?.review = review
            })
            .id(clip.id)
    }

    private var splittingNumber: Int? {
        guard let split = splitDraft, let active = betweenDraft, let pair = active.junction else { return nil }
        return active.after + (split.clip.id == pair.clip.id ? 0 : 1)
    }

    private func beginJunctionSplit(first: Bool) {
        guard model.playbackReady, let review = betweenDraft?.review,
              let draft = model.splitPreview(in: review, first: first, at: model.position) else { return }
        splitDraft = draft
        splitFirst = true
        splitPlayback = .junction
        model.previewPair(draft, part: .junction)
    }

    private func finishSplit(_ draft: StudioModel.TwoRallyPreview) {
        guard splitDraft == draft else { return }
        if let review = betweenDraft?.review {
            guard let resumed = model.confirmSplit(draft, in: review) else { return }
            revealNewRally()
            showJunction(resumed)
        } else if model.confirmSplit(draft) {
            splitDraft = nil
            revealNewRally()
        }
    }

    private func beginSplit() {
        guard model.playbackReady, pictureDraft == nil, let draft = model.splitPreview(at: model.position) else { return }
        betweenDraft = nil
        splitDraft = draft
        splitFirst = true
        splitPlayback = .first
        model.previewPair(draft, part: .first)
    }

    private func cancelSplit() {
        if let review = betweenDraft?.review {
            if splitDraft != nil { showJunction(review) }
            else { cancelBetweenPreview() }
            return
        }
        guard let draft = splitDraft else { return }
        splitDraft = nil
        model.seek(to: draft.cut)
    }

    private func adjustSplit(_ updated: StudioModel.TwoRallyPreview, first: Bool, preview: Bool) {
        guard activePair?.clip == updated.clip, activePair?.following == updated.following,
              model.isCurrentPair(updated) else { return }
        if updated.following != nil { betweenDraft?.review?.draft = updated }
        else { splitDraft = updated }
        splitFirst = first
        splitPlayback = first ? .first : .second
        if preview { model.previewPair(updated, part: splitPlayback, nearEdge: true) }
        else { model.seek(to: first ? updated.firstEnd - 1 / 60_000 : updated.secondStart) }
    }

    private func playSplit(_ draft: StudioModel.TwoRallyPreview, part: StudioModel.TwoRallyPreview.Playback) {
        if model.isPlaying && splitPlayback == part { model.pausePlayback(); return }
        if part == .first || part == .second { splitFirst = part == .first }
        splitPlayback = part
        model.previewPair(draft, part: part)
    }

    private func splitButton(_ draft: StudioModel.TwoRallyPreview, _ part: StudioModel.TwoRallyPreview.Playback,
                             _ title: String) -> some View {
        let playing = model.isPlaying && splitPlayback == part
        return Button { playSplit(draft, part: part) } label: {
            Label(playing ? "暂停" : title, systemImage: playing ? "pause.fill" : "play.fill")
        }
    }

    private func previewSplitPoint(_ draft: StudioModel.TwoRallyPreview, updated: StudioModel.TwoRallyPreview,
                                   newSide: Bool? = nil) {
        guard splitDraft == draft, model.isCurrentPair(draft),
              let first = newSide ?? updated.splitOwner else { return }
        let score = newSide == nil ? updated.splitScoreTrack : updated.newScoreTrack(first: first)
        guard let track = score else { return }
        splitDraft = updated
        splitFirst = first
        splitPlayback = first ? .first : .second
        playScoreWindow(track)
    }

    private func splitChoice(_ draft: StudioModel.TwoRallyPreview, first: Bool) -> some View {
        let selected = draft.splitOwner == first
        let title = first ? "前球" : "后球"
        return Button {
            previewSplitPoint(draft, updated: draft.keepingSplitPoint(first: first))
        } label: {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                .font(.callout.weight(.medium)).foregroundStyle(selected ? gold : accent)
                .padding(.horizontal, 9).frame(height: 26)
                .background(selected ? accent : panel, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!selected && draft.hasNewScores)
        .opacity(!selected && draft.hasNewScores ? 0.45 : 1)
        .help(!selected && draft.hasNewScores ? "先清除补记，再切换原记分归属" : "原记分留在" + title)
        .accessibilityLabel("原记分留在" + title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func splitScoreControls(_ draft: StudioModel.TwoRallyPreview) -> some View {
        if let point = draft.award {
            HStack(spacing: 6) {
                let name = model.scoreboard.lineupName(point.winner, in: model.reviewGame)
                Text(name + (point.automatic ? "（待核对）" : "得分") + "留在")
                    .font(.callout.bold()).lineLimit(1).foregroundStyle(accent)
                splitChoice(draft, first: true)
                splitChoice(draft, first: false)
                if let track = draft.splitScoreTrack {
                    JunctionScoreRail(model: model, track: track, label: draft.originalIsFirst ? "拆分前球" : "拆分后球",
                                      relativeTo: draft.clip.start) { time in
                        let updated = draft.movingSplitPoint(to: time)
                        guard updated != draft else { return }
                        previewSplitPoint(draft, updated: updated)
                    }
                    .id(draft.splitOwner)
                    Button("看记分") { previewSplitPoint(draft, updated: draft) }.controlSize(.small)
                } else {
                    Text("原记分在空档，请选前球或后球").font(.caption.bold()).foregroundStyle(amberInk)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func pairControls(_ draft: StudioModel.TwoRallyPreview) -> some View {
        let conflict = model.conflictsWithScore(draft)
        let fits = betweenDraft?.review?.fitsSplit(draft) ?? true
        return VStack(spacing: 5) {
            PairTrimRail(model: model, draft: draft) { updated, first in
                guard splitDraft == draft else { return }
                adjustSplit(updated, first: first, preview: true)
            }
            .id(draft.clip.id)
            splitScoreControls(draft)
            ForEach([true, false], id: \.self) { first in
                if model.canScoreSplit(draft, first: first) || draft.newScoreTrack(first: first) != nil {
                    SplitPointRow(model: model, draft: draft, first: first) { updated in
                        guard splitDraft == draft, model.isCurrentPair(draft) else { return }
                        if updated.newScoreTrack(first: first) == nil {
                            model.pausePlayback()
                            splitDraft = updated
                        } else {
                            previewSplitPoint(draft, updated: updated, newSide: first)
                        }
                    }
                }
            }
            HStack(spacing: 7) {
                if let number = splittingNumber {
                    Text("拆第 \(number) 球").font(.callout.bold())
                }
                splitButton(draft, .first, "预览前球")
                splitButton(draft, .second, "预览后球")
                splitButton(draft, .both, "连看两球")
                    .help("跳过中间空档，从前球开始播放到后球结束")
                if !draft.removesPoint && (conflict || !fits) {
                    Label(conflict ? (draft.hasNewScores ? "请检查补记与已有记分" : "空档有独立记分点") : "与邻组草稿冲突", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundStyle(amberInk)
                }
                Spacer(minLength: 0)
                Button(splittingNumber == nil ? "取消" : "返回调衔接", action: cancelSplit)
                Button("确认拆分") { finishSplit(draft) }
                .buttonStyle(.borderedProminent).tint(accent)
                .disabled(conflict || !fits || !model.isCurrentPair(draft))
            }
            .controlSize(.small)
        }
    }

    private func draftTrimRail(_ draft: BetweenDraft) -> some View {
        DraftTrimRail(model: model, track: draft.gap, bounds: draft.bounds, merge: draft.merge,
                      scoring: draft.scoring, gapTime: draft.insertion.score?.point.time, sourceClock: showsSourceClock) { range, start in
            guard let active = betweenDraft, active.gap == draft.gap, active.bounds == draft.bounds,
                  active.review == nil, active.merge == draft.merge, active.scoring == draft.scoring, active.insertion == draft.insertion,
                  model.operation == nil else { return }
            betweenDraft?.bounds = range
            model.playPreview(from: start ? range.start : max(range.start, range.end - 3), to: range.end)
        }
        .id(draft.merge?.first.id.uuidString ?? String(draft.gap.start))
    }

    private var mergePlayback: StudioModel.MergePlayback? {
        guard let draft = betweenDraft, let preview = draft.merge, draft.scoreTrack != nil else { return nil }
        return model.mergePlayback(preview, bounds: draft.bounds, score: draft.scoring)
    }

    private func previewMergePoint(_ draft: BetweenDraft) {
        guard let track = draft.scoreTrack else { return }
        playScoreWindow(track)
    }

    private func playScoreWindow(_ track: StudioModel.JunctionReview.ScoreTrack) {
        let time = track.point.time
        model.playPreview(from: max(track.range.start, time - 1.5), to: min(track.range.end, time + 1.5))
    }

    private func mergeChoice(_ point: PointAward, first: Bool, draft: BetweenDraft) -> some View {
        let selected = draft.scoring.keptID == point.id
        let title = first ? "前一分" : "后一分"
        let name = model.scoreboard.lineupName(point.winner, in: model.reviewGame)
        return Button {
            guard currentMerge(draft) else { return }
            var updated = draft
            updated.scoring.keep(point.id)
            betweenDraft = updated
            previewMergePoint(updated)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title + " · " + name + (point.automatic ? "（待核对）" : "")).lineLimit(1)
            }
            .font(.callout.weight(.medium)).foregroundStyle(selected ? gold : accent)
            .padding(.horizontal, 9).frame(height: 26)
            .background(selected ? accent : panel, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("保留" + title + "，" + name + "得分")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func mergeScoreControls(_ preview: StudioModel.MergePreview, draft: BetweenDraft) -> some View {
        if let first = preview.firstPoint, let second = preview.secondPoint {
            HStack(spacing: 6) {
                Text("保留").font(.callout.bold()).foregroundStyle(accent)
                mergeChoice(first, first: true, draft: draft)
                mergeChoice(second, first: false, draft: draft)
                if draft.scoreTrack == nil {
                    Text("选一分后预览").font(.caption).foregroundStyle(amberInk)
                }
                Spacer(minLength: 0)
            }
        }
        if let track = draft.scoreTrack {
            HStack(spacing: 6) {
                if !preview.requiresChoice {
                    Text(model.scoreboard.lineupName(track.point.winner, in: model.reviewGame) +
                         (track.point.automatic ? " · 待核对" : "得分")).font(.callout).lineLimit(1)
                }
                JunctionScoreRail(model: model, track: track, label: "合并", sourceClock: showsSourceClock) { time in
                    guard currentMerge(draft) else { return }
                    var updated = draft
                    updated.scoring.move(track, to: time)
                    guard updated.scoring != draft.scoring else { return }
                    betweenDraft = updated
                    previewMergePoint(updated)
                }
                .id(track.point.id)
                Button("看记分") { previewMergePoint(draft) }.controlSize(.small)
            }
        }
    }

    private func mergeControls(_ preview: StudioModel.MergePreview, draft: BetweenDraft) -> some View {
        let span = draft.bounds
        return VStack(spacing: 5) {
            draftTrimRail(draft)
            mergeScoreControls(preview, draft: draft)
            HStack(spacing: 8) {
                Button { toggleBetweenPreview(span) } label: {
                    Label(model.isPlaying ? "暂停" : "重播", systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                }
                Button("看衔接") { model.previewTimelineRange(preview.junction(in: span)) }
                    .help("从前一球末尾播放到后一球开头，包含中间的画面")
                Text("合并后 \(span.duration, specifier: "%.2f") 秒").monospacedDigit().foregroundStyle(steel)
                Spacer(minLength: 0)
                Button(betweenDraft?.returnReview == nil ? "取消" : "返回调衔接", action: cancelBetweenPreview)
                Button("确认合并") { confirmRallyMerge(draft) }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled((preview.requiresChoice && draft.scoreTrack == nil) ||
                              !preview.allows(span, in: draft.gap, score: draft.scoring) ||
                              model.mergePreview(preview.ids) != preview ||
                              betweenDraft?.returnReview.map { !model.isCurrentPair($0.draft) } == true)
            }
        }
        .disabled(model.operation != nil || !model.playbackReady)
    }

    private var insertionPlayback: StudioModel.InsertionPlayback? {
        guard let draft = betweenDraft, draft.merge == nil, draft.review == nil else { return nil }
        return model.insertionPlayback(in: draft.bounds, draft: draft.insertion, from: draft.returnReview)
    }

    private func updateInsertion(_ insertion: StudioModel.InsertionDraft, for draft: BetweenDraft) {
        guard let active = betweenDraft, active.review == nil, active.merge == nil,
              active.bounds == draft.bounds, active.insertion == draft.insertion, model.operation == nil else { return }
        let scoreChanged = insertion.score != active.insertion.score
        if insertion.score != nil || !scoreChanged {
            guard model.insertionPlayback(in: active.bounds, draft: insertion, from: active.returnReview) != nil else { return }
        }
        betweenDraft?.insertion = insertion
        if scoreChanged {
            if let score = insertion.score { playScoreWindow(score.track(in: active.bounds)) }
            else { model.pausePlayback() }
        } else {
            model.playPreview(from: active.bounds.start, to: min(active.bounds.end, active.bounds.start + 3))
        }
    }

    private func updateGapScore(_ score: StudioModel.DraftScore?, for draft: BetweenDraft) {
        var updated = draft.insertion
        updated.score = score
        updateInsertion(updated, for: draft)
    }

    private func gapServer(_ draft: BetweenDraft, preview: StudioModel.InsertionPlayback) -> some View {
        let service = preview.service
        let rule = preview.board.serviceRule(for: preview.game)
        return HStack(spacing: 5) {
            Text("发球").font(.caption.bold()).foregroundStyle(accent).fixedSize()
            PreviewServerControl(board: preview.board, game: preview.game, clip: preview.added,
                                 turn: service.current, label: "补球") { side, last in
                var updated = draft.insertion
                updated.server = side
                updated.lastServe = side != nil && last
                updateInsertion(updated, for: draft)
            }
            .frame(maxWidth: 124)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(rule.label)
                    if let next = service.next {
                        Text("下球 " + preview.board.lineupName(next.player, in: preview.game))
                    }
                }.fixedSize()
                Text(rule.label).fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }.font(.caption).foregroundStyle(steel)
        }
    }

    private func gapPointRow(_ draft: BetweenDraft) -> some View {
        let score = draft.insertion.score
        let range = draft.bounds
        return DraftPointRow(model: model, title: "补球记分", track: score?.track(in: range),
            sourceClock: showsSourceClock, record: { winner, _, reason in
                guard let updated = model.gapScore(in: range, draft: draft.insertion, winner: winner, reason: reason) else { return }
                updateGapScore(updated, for: draft)
            }, move: { time in
                guard let updated = score?.moving(to: time, in: range), updated != score else { return }
                updateGapScore(updated, for: draft)
            }, replay: { if let score { playScoreWindow(score.track(in: range)) } },
            clear: { updateGapScore(nil, for: draft) })
    }

    private func gapControls(_ draft: BetweenDraft) -> some View {
        let bounds = draft.bounds
        let preview = insertionPlayback
        let scored = draft.insertion.score != nil
        let manual = model.scoreboard.hasManualPoint(from: bounds.start, to: bounds.end)
        let title = scored ? "确认补球和记分" : (draft.insertion.server == nil ? "加入回合" : "确认补球和发球")
        return VStack(spacing: 5) {
            draftTrimRail(draft)
            if manual || preview == nil {
                HStack {
                    Text(manual ? "选段内已有独立记分，请缩小选段再记分" : "请先把选段收回原空档，补球不会改动前后球")
                    Spacer()
                    if scored { Button("清除补记") { updateGapScore(nil, for: draft) } }
                }.font(.caption)
            } else {
                gapPointRow(draft)
            }
            HStack(spacing: 8) {
                Button { toggleBetweenPreview(bounds) } label: {
                    Label(model.isPlaying ? "暂停" : "预览选段", systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                }
                Button("看结尾") { model.playPreview(from: max(bounds.start, bounds.end - 3), to: bounds.end) }
                Text("\(bounds.duration, specifier: "%.2f") 秒").monospacedDigit().foregroundStyle(steel)
                if let preview { gapServer(draft, preview: preview) }
                Spacer(minLength: 0)
                Button(draft.returnReview == nil ? "取消" : "返回调衔接", action: cancelBetweenPreview)
                Button(action: quickAddRally) { Label(title, systemImage: scored || draft.insertion.server != nil ? "checkmark" : "plus") }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled(preview == nil)
            }
        }
        .disabled(model.operation != nil || !model.playbackReady)
    }

    @ViewBuilder private func ledgerTools(_ item: RallyListRow, ids: [UUID], actions: BetweenRallyActions?,
                                          groups: [StudioModel.JunctionReview.Group], expanded: Bool) -> some View {
        let rally = item.rally
        let board = model.scoreboard
        if reasonShortcuts == item.id, selectedRallyIDs.count <= 1,
           rally.isBoundaryConfirmed, !rally.excludedAsDuplicate, !board.isNonPoint(rally),
           let point = board.award(for: rally), !point.automatic {
            RallyReasonShortcuts(model: model, point: point, player: model.pointReasonPlayer(for: point),
                                 number: item.number, legacyStage: rally.lossStage,
                                 selectRow: { selectRallyRow(rally, in: ids) },
                                 dismiss: { reasonShortcuts = nil })
                .background(panel, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(line).allowsHitTesting(false) }
                .shadow(color: accent.opacity(0.16), radius: 3, y: 1)
        } else if let actions {
            rallyBoundary(item, actions: actions, groups: groups, expanded: expanded, floating: true)
        }
    }

    private func rallyRows(_ rows: [RallyListRow], ids: [UUID], risky: Set<UUID>,
                           turns: [UUID: Scoreboard.ServiceTurn], ranks: [UUID: Int],
                           actions: [UUID: BetweenRallyActions], ledger: RallyListScores?) -> some View {
        let groups = rows.compactMap { row -> StudioModel.JunctionReview.Group? in
            guard let pair = actions[row.rally.id]?.junction else { return nil }
            return .init(number: row.number, draft: pair)
        }
        let watchingAfter = model.currentGap.flatMap { gap in
            rows.first { actions[$0.rally.id]?.gap == gap }?.number
        }
        // Show the game at the first *matching* rally even when ball 1 is hidden.
        var sectionTitles: [UUID: String] = [:]
        if listGameIDs != nil {
            let board = model.scoreboard
            var previous: Double?
            for item in rows {
                let id = board.gameID(at: item.rally.pointTime)
                if id != previous {
                    sectionTitles[item.rally.id] = "第 \(model.selectedGameNumber(at: id)) \(board.unit)"
                    previous = id
                }
            }
        }
        let labels = sectionTitles
        let fixedTools = ledger != nil && splitDraft == nil && betweenDraft == nil
        let anchor = RallyListRow.toolAnchor(in: rows, available: Set(actions.keys), selected: model.selectedID,
                                             activeAfter: watchingAfter ?? betweenDraft?.after,
                                             hovered: fixedTools ? nil : hoveredBoundary)
        func scrollID(_ id: UUID?) -> RallyListRow.ID? {
            guard let id else { return nil }
            return rows.first { $0.rally.id == id }?.id
        }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: ledger == nil ? 2 : 0) {
                    ForEach(rows) { item in
                        let rally = item.rally
                        // One lazy child per rally, even when the gap tools appear or disappear.
                        VStack(spacing: ledger == nil ? 2 : 0) {
                            if let label = labels[rally.id] {
                                Text(label).font(.caption.bold()).foregroundStyle(steel)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 6).padding(.vertical, 4)
                            }
                            if exportPicks != nil {
                                exportPickerRow(rally, number: item.number, enabled: model.canExportRally(rally))
                            } else if model.clipMode == .highlights {
                                highlightRow(rally, number: item.number, rank: ranks[rally.id], rowIDs: ids)
                            } else {
                                row(rally, number: item.number, needsReview: risky.contains(rally.id),
                                    turn: turns[rally.id], rowIDs: ids, ledger: ledger)
                                    .overlay(alignment: .trailing) {
                                        if ledger != nil, let gap = actions[rally.id]?.gap,
                                           gap.duration >= 15, !model.isGapReviewed(gap) {
                                            Circle().fill(model.selectedID == rally.id ? gold : Color.orange)
                                                .frame(width: 5, height: 5).padding(.trailing, 3)
                                                .allowsHitTesting(false).accessibilityLabel("球后有较长空档")
                                        }
                                    }
                            }
                            if ledger == nil, let options = actions[rally.id] {
                                rallyBoundary(item, actions: options, groups: groups, expanded: anchor == rally.id)
                            }
                        }
                        .modifier(FloatingRallyTools(enabled: ledger != nil && listGameIDs == nil, item: item.id,
                                                     hovered: $hoveredLedgerRow, shortcuts: $reasonShortcuts) {
                            ledgerTools(item, ids: ids, actions: actions[rally.id], groups: groups,
                                        expanded: fixedTools ? (hoveredBoundary == item.id && anchor != rally.id) : anchor == rally.id)
                        })
                        .zIndex(hoveredLedgerRow == item.id ? 1 : 0)
                    }
                }
                .padding(.horizontal, 6)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if fixedTools, let anchor, let item = rows.first(where: { $0.rally.id == anchor }),
                   let pair = actions[anchor] {
                    gapFooter(item, pair: pair, groups: groups)
                }
            }
            .onChange(of: model.currentGap) { _, gap in
                guard let gap, let item = rows.first(where: { actions[$0.rally.id]?.gap == gap }) else { return }
                timelineSelection = nil
                selectedRallyIDs = [item.rally.id]
                rallySelectionAnchor = item.rally.id
                model.selectedID = item.rally.id
            }
            .onChange(of: betweenDraft?.junction?.clip.id) { _, id in
                if let target = scrollID(id) { reader.scrollTo(target) }
            }
            .onAppear {
                if let target = scrollID(model.selectedID) { reader.scrollTo(target, anchor: .center) }
            }
            .onChange(of: model.selectedID) { _, id in
                if let target = scrollID(id) { reader.scrollTo(target) }
            }
        }
        .disabled(model.operation != nil)
    }

    private var rallyDetectionSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text("检测灵敏度")
                Slider(value: $model.sensitivity, in: 0...1)
                    .accessibilityLabel("检测灵敏度")
                Text("\(Int(model.sensitivity * 100))%")
                    .monospacedDigit().frame(width: 38, alignment: .trailing)
            }
            .help("录音较弱时可以提高灵敏度，球馆嘈杂时可以降低。")
            if !model.useVideoForRallies || !model.useVisualServeDetection {
                HStack(spacing: 10) {
                    Text("回合间隔")
                    Slider(value: $model.rallyGap, in: RallyDetector.rallyGaps, step: 0.1)
                        .accessibilityLabel("回合间隔")
                    Text(String(format: "%.1f 秒", model.rallyGap)).monospacedDigit().fixedSize()
                }
                .help("同一回合被切碎时调长，两球被连在一起时调短，再点「自动剪辑」。")
            }
            HStack(spacing: 10) {
                Text("回合后保留")
                Slider(value: $model.reactionSeconds, in: Rally.reactionOptions, step: 0.1)
                    .accessibilityLabel("回合后保留时间")
                Text(String(format: "%.1f 秒", model.reactionSeconds)).monospacedDigit().fixedSize()
            }
            .help("自动剪辑时，尽量在回合结束后保留这段时间的画面和原声。遇到下一球、分局或选段结尾时提前停。")
            if !model.rallies.isEmpty {
                HStack {
                    Button(model.rallies.contains { !$0.included && model.canExportRally($0) } ? "全选全部局" : "取消全选") { model.selectAll() }
                    Button("按模式勾选") { model.resetModeSelection() }
                        .disabled(!model.rallies.contains(where: \.isAutomatic))
                }
                .controlSize(.small)
            }
        }
    }

    private func playerTag(_ side: MatchSide) -> some View {
        let name = model.scoreboard.lineupName(side, in: model.reviewGame)
        return Text(name).lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
            .font(.callout.weight(.semibold)).foregroundStyle(accent)
            .frame(height: 21)
            .help(name)
    }

    // Reorder only the list. Project sides and the strip's end switches stay independent.
    private func listName(_ side: MatchSide) -> String {
        let board = model.scoreboard
        return listGameIDs == nil ? board.lineupName(side, in: model.reviewGame) : board.name(side)
    }

    private var ledgerFirst: MatchSide {
        if listGameIDs != nil { return listName(.right).contains("小八") ? .right : .left }
        let board = model.scoreboard
        for side in [MatchSide.left, .right] where board.lineupName(side, in: model.reviewGame).contains("小八") {
            return side
        }
        return board.name(.right).contains("小八") && !board.name(.left).contains("小八") ? .right : .left
    }

    private func ledgerPoints(_ points: GamePoints) -> GamePoints {
        ledgerFirst == .left ? points : GamePoints(left: points.right, right: points.left)
    }

    private func scoreDifference(expected: GamePoints, recorded: GamePoints) -> some View {
        let a = ledgerPoints(expected)
        let b = ledgerPoints(recorded)
        let delta = a.left + a.right - b.left - b.right
        let title = min(a.left - b.left, a.right - b.right) >= 0 ? "少记 \(delta) 分" :
            max(a.left - b.left, a.right - b.right) <= 0 ? "多记 \(-delta) 分" : "比分不符"
        return Button { showingGameAudit = true } label: {
            HStack(spacing: 6) {
                Label(title, systemImage: "exclamationmark.circle").foregroundStyle(amberInk)
                Text("现场 \(a.left):\(a.right) · 已记 \(b.left):\(b.right)").foregroundStyle(steel)
                Spacer(minLength: 0)
                Text("核对差异 ›").foregroundStyle(accent)
            }
            .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 9).frame(height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func recordColumns<Index: View, Serve: View, Team: View, Score: View, Reason: View, Include: View>(
        stage: String, hand: String, header: ((LedgerField, String) -> LedgerFilterButton)? = nil,
        @ViewBuilder index: () -> Index, @ViewBuilder serve: () -> Serve,
        @ViewBuilder team: (MatchSide) -> Team, @ViewBuilder score: () -> Score,
        @ViewBuilder reason: () -> Reason,
        @ViewBuilder include: () -> Include
    ) -> some View {
        let first = ledgerFirst
        let roomy = ledgerWidth >= 450
        let teamWidth: CGFloat = roomy ? 43 : (ledgerWidth < 360 ? 28 : 30)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: roomy ? 4 : 1) {
                index().frame(width: roomy ? 32 : 26)
                serve().frame(width: roomy ? 32 : 23)
                team(first).frame(width: teamWidth)
                team(first.opposite).frame(width: teamWidth)
                score().frame(width: roomy ? 48 : 40)
                if showStrokeInList {
                    Group {
                        if let header { header(.stage, "板次") }
                        else { Text(stage).font(.caption.monospacedDigit().weight(.semibold)).allowsHitTesting(false) }
                    }.frame(width: roomy ? 32 : 25)
                }
                Group {
                    if let header { header(.hand, "手位") }
                    else { Text(hand).font(.caption).allowsHitTesting(false) }
                }.frame(width: roomy ? 36 : 28)
                if narrowRallyList {
                    Spacer(minLength: 0)
                } else {
                    reason().frame(maxWidth: .infinity, alignment: .leading)
                }
                include().frame(width: 56)
            }
            if narrowRallyList { reason().padding(.leading, 27).padding(.top, 4) }
        }
        .lineLimit(1).padding(.leading, 2).padding(.trailing, 9)
    }

    private func ledgerValue(_ field: LedgerField, row: RallyListRow, scores: RallyListScores,
                             turns: [UUID: Scoreboard.ServiceTurn]) -> String {
        let clip = row.rally
        let board = model.scoreboard
        switch field {
        case .number: return "第 \(row.number) 球"
        case .server:
            if clip.excludedAsDuplicate || board.isNoServeSegment(clip) { return "无发球" }
            guard let side = turns[clip.id]?.player else { return "发球待定" }
            return listName(side) + "发球"
        case .highlight:
            if clip.highlightStars == 2 { return "非常精彩" }
            if clip.highlightStars == 1 { return "精彩" }
            return HighlightFilter.kind(of: clip, board: board) == nil ? "未标星" : "精彩候选"
        case .inclusion: return clip.included && model.canExportRally(clip) ? "已勾选" : "未勾选"
        default: break
        }
        if field == .score, let points = scores.after(clip).map(ledgerPoints) {
            return "\(points.left):\(points.right)"
        }
        if clip.excludedAsDuplicate { return "重复" }
        if board.isNonPoint(clip) { return board.isServiceLet(clip) ? "重发" : "不计分" }
        guard let point = board.award(for: clip), !point.automatic else {
            return board.award(for: clip) == nil ? "待判" : "待确认"
        }
        if case .player(let side) = field {
            return listName(side) + (point.winner == side ? "得分" : "失分")
        }
        let player = model.pointReasonPlayer(for: point)
        let review = point.strokeReviews?[player.rawValue]
        switch field {
        case .stage:
            let label = ledgerStage(review, legacy: player == point.winner ? nil : clip.lossStage)
            return label.isEmpty ? "未填板次" : label == "5⁺" ? "第5板起（未细分）" : "第\(label)板"
        case .hand: return review?.recordedPosition?.rawValue ?? "未填手位"
        case .reason:
            return ledgerReason(point: point, player: player, showsStroke: showStrokeInList,
                                legacyStage: clip.lossStage) ?? "未填原因"
        default: return "待核对"
        }
    }

    private func ledgerMatches(_ row: RallyListRow, scores: RallyListScores,
                               turns: [UUID: Scoreboard.ServiceTurn], except: LedgerField? = nil) -> Bool {
        columnFilters.allSatisfy { field, values in
            field == except || values.contains(ledgerValue(field, row: row, scores: scores, turns: turns))
        }
    }

    private func matchesActiveColumns(_ clip: Rally) -> Bool {
        guard !columnFilters.isEmpty, model.clipMode == .allRallies else { return true }
        let clips = model.visibleRallies
        guard let index = clips.firstIndex(where: { $0.id == clip.id }) else { return false }
        let board = model.scoreboard
        return ledgerMatches(RallyListRow(rally: clip, number: index + 1),
                             scores: RallyListScores(board: board, rallies: model.rallies, game: model.reviewGame),
                             turns: board.serviceTurns(in: clips))
    }

    private func recordHeader(_ rows: [RallyListRow], scores: RallyListScores,
                              turns: [UUID: Scoreboard.ServiceTurn]) -> some View {
        let board = model.scoreboard
        let label = board.markedPlayer.map { listName($0) + "得失分原因" } ?? "失分原因"
        func header(_ field: LedgerField, _ title: String) -> LedgerFilterButton {
            LedgerFilterButton(title: title, selected: columnFilters[field] ?? [], options: {
                rows.filter { ledgerMatches($0, scores: scores, turns: turns, except: field) }
                    .map { ledgerValue(field, row: $0, scores: scores, turns: turns) }
            }, select: { setColumn(field, to: $0) })
        }
        return recordColumns(stage: "", hand: "", header: header) {
            header(.number, "球号")
        } serve: {
            header(.server, "发球")
        } team: { side in
            header(.player(side), listName(side))
                .overlay(alignment: .bottom) {
                    Capsule().fill(side == ledgerFirst ? gold : Color.blue)
                        .frame(width: 14, height: 2).offset(y: 2)
                }
        } score: {
            header(.score, "比分")
        } reason: {
            header(.reason, ledgerWidth < 380 && !narrowRallyList ? "原因" : label)
        } include: {
            HStack(spacing: 0) {
                header(.highlight, "精彩").frame(width: 28)
                header(.inclusion, "成片").frame(width: 28)
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(steel)
        .padding(.horizontal, 6).frame(height: narrowRallyList ? 48 : 28)
        .background(canvas.opacity(0.65))
        .overlay(alignment: .bottom) { Divider().overlay(line) }
    }

    private func recordScore(_ points: GamePoints) -> some View {
        HStack(spacing: 1) {
            Text(String(points.left)).frame(maxWidth: .infinity, alignment: .trailing)
            Text(":").fixedSize()
            Text(String(points.right)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout.monospacedDigit().weight(.semibold))
        .minimumScaleFactor(0.76).frame(minHeight: 25)
        .contentShape(Rectangle())
    }

    private var canCorrectFromList: Bool {
        model.operation == nil && betweenDraft == nil && selectedRallyIDs.count <= 1 &&
            guided == nil && checkingCuts == nil && coverageReview == nil
    }

    private func correctionButton(_ rally: Rally, point: PointAward, selected: Bool, rowIDs: [UUID]) -> some View {
        let name = model.scoreboard.lineupName(point.winner.opposite, in: model.reviewGame)
        return DoubleClickButton {
            guard NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
            if canCorrectFromList, model.correctRallyWinner(point) {
                keepVisibleAfterScoreChange(rally)
            }
        } label: {
            CorrectionHint(selected: selected).frame(width: 25, height: 26)
        }
        .onTapGesture {
            if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                selectRallyRow(rally, in: rowIDs)
            }
        }
        .accessibilityLabel("改判给" + name)
        .help("双击改判给\(name)，保留记分时间，清除本球原得失分原因和手位。可撤销")
    }

    private func ledgerStage(_ review: StrokeReview?, legacy: LossStage?) -> String {
        if let review {
            switch review.stroke {
            case .serve, .opponentServe: return "1"
            case .receive: return "2"
            case .third: return "3"
            case .fourth: return "4"
            case .later:
                if let exact = review.exactStroke, exact >= 5 { return String(exact) }
                return "5⁺"
            case .opponentError, .unclear: return ""
            }
        }
        switch legacy {
        case .serve: return "1"
        case .receive: return "2"
        case .third: return "3"
        case .fourth: return "4"
        case .fifthOrLater: return "5⁺"
        default: return ""
        }
    }

    @ViewBuilder private func recordDetails(_ rally: Rally, number: Int, turn: Scoreboard.ServiceTurn?,
                                            points: GamePoints?, note: String, warning: Bool,
                                            selected: Bool, rowIDs: [UUID]) -> some View {
        let board = model.scoreboard
        let point = board.award(for: rally)
        let noServe = board.isNoServeSegment(rally)
        let duplicate = rally.excludedAsDuplicate
        let nonPoint = board.isNonPoint(rally)
        let confirmed = point?.automatic == false && !nonPoint && !duplicate
        let winner = confirmed ? point?.winner : nil
        let player = point.map { model.pointReasonPlayer(for: $0) }
        let review = player.flatMap { point?.strokeReviews?[$0.rawValue] }
        let stage = ledgerStage(review, legacy: player == winner ? nil : rally.lossStage)
        let hand = review?.recordedPosition.map { $0 == .forehand ? "正手" : "反手" }
        recordColumns(stage: confirmed ? stage : "", hand: confirmed ? hand ?? "" : "") {
            ZStack {
                Circle().fill(LinearGradient(colors: selected ? [.white, gold, .orange] : [.white, canvas, line],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().strokeBorder(selected ? gold : line, lineWidth: 0.7)
                Text(String(number)).font(.callout.monospacedDigit().bold())
                    .foregroundStyle(accent).minimumScaleFactor(0.65).padding(1)
            }
            .frame(width: 24, height: 24)
            .overlay(alignment: .topTrailing) {
                if warning {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                        .foregroundStyle(selected ? gold : amberInk).offset(x: 3, y: -2)
                } else if let color = rally.labelColor {
                    Circle().fill(color.swatch).frame(width: 7, height: 7)
                } else if let rating = rally.starRating {
                    Image(systemName: "\(rating).circle.fill").font(.system(size: 9))
                        .foregroundStyle(selected ? gold : amberInk).accessibilityLabel("\(rating) 星评级")
                }
            }
            .overlay(alignment: .bottom) {
                if rally.speed != .normal {
                    Text(rally.speed.label).font(.system(size: 8).bold()).offset(y: 6)
                }
            }
            .allowsHitTesting(false)
        } serve: {
            if !noServe && !duplicate {
                RallyServerMenu(model: model, game: model.reviewGame, clip: rally, turn: turn,
                                paddleOnly: true, first: ledgerFirst)
                    .allowsHitTesting(selectedRallyIDs.count <= 1 && betweenDraft == nil && splitDraft == nil)
                    .accessibilityLabel(turn.map { board.lineupName($0.player, in: model.reviewGame) + "发球" } ?? "设置发球方")
            }
        } team: { side in
            if confirmed, let point, point.winner != side, canCorrectFromList {
                correctionButton(rally, point: point, selected: selected, rowIDs: rowIDs)
            } else if winner == side {
                pointBadge("+1").allowsHitTesting(false)
            } else {
                Color.clear.frame(width: 25, height: 18).allowsHitTesting(false)
            }
        } score: {
            if let points {
                if selected, confirmed, let point {
                    Button { editingRallyScore = rally.id } label: {
                        recordScore(points)
                    }
                    .buttonStyle(.plain).help("改判或撤销本球得分")
                    .accessibilityLabel("第\(number)球，\(points.left)比\(points.right)，改判")
                    .popover(isPresented: Binding(get: { editingRallyScore == rally.id },
                                                  set: { if !$0 { editingRallyScore = nil } })) {
                        scoreCorrection(rally, award: point)
                    }
                } else {
                    recordScore(points).allowsHitTesting(false)
                }
            } else {
                Text(duplicate ? "重复" : board.isServiceLet(rally) ? "重发" : nonPoint ? "不计分" :
                     confirmed ? "待核对" : point != nil ? "待确认" : "待判")
                    .font(.caption).allowsHitTesting(false)
            }
        } reason: {
            if confirmed, let point {
                reasonCell(point, number: String(number), note: note, selected: selected, ledger: true,
                           editable: rally.isBoundaryConfirmed, legacyStage: rally.lossStage, selectRow: { selectRallyRow(rally, in: rowIDs) })
                    .onHover { inside in
                        if inside && rally.isBoundaryConfirmed && selectedRallyIDs.count <= 1 {
                            reasonShortcuts = RallyListRow.ID(rallyID: rally.id, number: number)
                        }
                    }
            } else {
                Text(duplicate ? "疑似重复" : nonPoint ? note : points != nil ? "手动记分" :
                     warning ? "需核对" : !rally.isBoundaryConfirmed ? "待核剪点" : "")
                    .font(.caption).foregroundStyle(selected ? Color.white : steel)
                    .allowsHitTesting(false)
            }
        } include: {
            rallyFlags(rally, number: String(number), selected: selected)
        }
        .frame(minHeight: narrowRallyList ? 48 : 33)
        .font(.callout.weight(.medium)).foregroundStyle(selected ? Color.white : accent)
    }

    private func rallyColumns<Cell: View>(_ index: String, note: String, symbol: String?,
                                          marks: Rally? = nil, confirm: (() -> Void)? = nil, choosingWinner: Bool = false,
                                          selected: Bool = false, selectRow: (() -> Void)? = nil,
                                          @ViewBuilder cell: (MatchSide) -> Cell) -> some View {
        let point = marks.flatMap { model.scoreboard.award(for: $0) }
        let editable = point?.automatic == false && marks?.isBoundaryConfirmed == true &&
            marks?.excludedAsDuplicate == false && marks.map { !model.scoreboard.isNonPoint($0) } == true
        let below = narrowRallyList && editable
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                HStack(spacing: 3) {
                    Text(index).monospacedDigit().fixedSize().allowsHitTesting(false)
                    if let confirm {
                        Button(action: confirm) {
                            RallyReviewCue(.boundaries)
                        }
                        .buttonStyle(.plain)
                        .help("点击确认发球到结束都在片段内")
                        .accessibilityLabel("第 1 步，确认本球完整")
                    } else if choosingWinner {
                        RallyReviewCue(.winner)
                            .allowsHitTesting(false)
                    } else {
                        if let marks { RallyMarkBadge(rally: marks, showsColor: false).allowsHitTesting(false) }
                    }
                }
                .frame(width: 68, alignment: .leading)
                .layoutPriority(1)
                cell(.left).frame(width: narrowRallyList ? nil : 48).frame(maxWidth: narrowRallyList ? .infinity : nil)
                cell(.right).frame(width: narrowRallyList ? nil : 48).frame(maxWidth: narrowRallyList ? .infinity : nil)
                if !narrowRallyList {
                    Spacer().frame(width: 4)
                    if editable, let point, let selectRow {
                        reasonCell(point, number: index, note: note, selected: selected, selectRow: selectRow)
                    } else {
                        Text(note).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                            .allowsHitTesting(false)
                    }
                }
                VStack(spacing: 1) {
                    if let color = marks?.labelColor {
                        Circle().fill(color.swatch)
                            .overlay { Circle().strokeBorder(selected ? Color.white : accent.opacity(0.38)) }
                            .frame(width: 8, height: 8)
                    }
                    Group {
                        if let symbol { Image(systemName: symbol).font(.caption2) } else { Color.clear }
                    }.frame(width: 12, height: 12)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if let marks {
                    rallyFlags(marks, number: index, selected: selected)
                } else {
                    rallyFlagHeaders
                }
            }
            if below, let point, let selectRow {
                reasonCell(point, number: index, note: note, selected: selected, selectRow: selectRow)
                    .padding(.leading, 6)
            }
        }
        .lineLimit(1).padding(.horizontal, 4)
    }

    private func reasonCell(_ point: PointAward, number: String, note: String, selected: Bool,
                            ledger: Bool = false, editable: Bool = true, legacyStage: LossStage? = nil,
                            selectRow: @escaping () -> Void) -> some View {
        let player = model.pointReasonPlayer(for: point)
        return RallyReasonCell(model: model, point: point, player: player, number: number,
                               note: note, showsStroke: showStrokeInList, selected: selected, selectRow: selectRow, ledger: ledger, legacyStage: legacyStage,
                               editable: editable && selectedRallyIDs.count <= 1)
            .id(player)
    }

    private var rallyFlagHeaders: some View {
        HStack(spacing: 0) {
            Text("精彩").frame(width: 28).help("点星星确认精彩球，再点撤销。与成片勾选相互独立")
            Text("成片").frame(width: 28).help("勾选要加入成片的回合")
        }
        .font(.caption).fixedSize()
    }

    private func rallyFlags(_ rally: Rally, number: String, selected: Bool) -> some View {
        let confirmed = rally.highlightReview == true
        let suggested = !confirmed && HighlightFilter.kind(of: rally, board: model.scoreboard) != nil
        let ink = selected ? gold : Color(red: 0.89, green: 0.58, blue: 0.04)
        let action = confirmed ? "撤销精彩球确认" : "确认精彩球"
        return HStack(spacing: 0) {
            Button { model.reviewHighlight(rally.id, as: confirmed ? nil : true) } label: {
                HStack(spacing: 0) {
                    Image(systemName: confirmed ? "star.fill" : "star")
                    if rally.highlightStars == 2 { Image(systemName: "star.fill") }
                }
                    .font(.system(size: rally.highlightStars == 2 ? 11 : 14, weight: .medium))
                    .foregroundStyle(confirmed || suggested ? ink : (selected ? Color.white : steel).opacity(0.76))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.operation != nil || rally.excludedAsDuplicate)
            .accessibilityLabel("第 \(number) 球，" + action)
            .accessibilityAddTraits(confirmed ? .isSelected : [])
            .help(rally.excludedAsDuplicate ? "先恢复重复回合" :
                  confirmed ? "已确认精彩球，点此撤销" :
                  suggested ? "精彩候选，点此确认并加入精彩球库" : "确认精彩球并加入精彩球库")
            rallyInclusionButton(rally, number: number, selected: selected)
        }
        .fixedSize()
    }

    private func rallyInclusionButton(_ rally: Rally, number: String, selected: Bool = false) -> some View {
        let eligible = model.canExportRally(rally)
        let included = eligible && rally.included
        return Button { model.toggle(rally.id) } label: {
            Image(systemName: included ? "checkmark.square.fill" : "square")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.white : (included ? accent : steel))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!eligible || model.operation != nil)
        .opacity(eligible ? 1 : 0.42)
        .accessibilityLabel("第 \(number) 段\(included ? "已加入成片" : "加入成片")")
        .accessibilityAddTraits(included ? .isSelected : [])
        .help(included ? "从成片移除" : eligible ? "加入成片" : "先核对该片段，再加入成片")
    }

    private var servicePaddle: some View { ServicePaddle() }

    private func highlightRow(_ rally: Rally, number: Int, rank: Int?, rowIDs: [UUID]) -> some View {
        let confirmed = rally.highlightReview == true
        let selected = selectedRallyIDs.contains(rally.id) || model.selectedID == rally.id
        let kind = HighlightFilter.kind(of: rally, board: model.scoreboard)
        return HStack(spacing: 6) {
            Button { selectRallyRow(rally, in: rowIDs) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("第 \(number) 段").font(.callout.weight(.semibold))
                        RallyMarkBadge(rally: rally)
                        if let rank {
                            Text("候选 \(rank)").font(.caption2.weight(.medium)).foregroundStyle(accent)
                                .padding(.horizontal, 4).background(gold.opacity(0.45), in: Capsule())
                        }
                    }
                    Text(formatTime(model.navigationOffset(at: rally.start)) + " – " +
                         formatTime(model.navigationOffset(at: rally.end)))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(rally.markDescription)
            Button {
                model.reviewHighlight(rally.id, as: confirmed ? nil : true)
            } label: {
                Label(rally.highlightStars == 2 ? "非常精彩" : confirmed ? "已确认" : "确认精彩", systemImage: confirmed ? "star.fill" : "star")
            }
            .disabled(model.operation != nil || rally.excludedAsDuplicate)
            .help(confirmed ? "撤销精彩球确认" : "确认这段为精彩球")
            Button(role: .destructive) {
                if selectedRallyIDs.count > 1, selectedRallyIDs.contains(rally.id) {
                    requestDeletion(selectedRallyIDs)
                } else {
                    requestDeletion([rally.id])
                }
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("删除第 \(number) 段")
            .help("删除误识别片段 · 可撤销")
            rallyInclusionButton(rally, number: String(number))
        }
        .controlSize(.small)
        .padding(.horizontal, 7)
        .frame(minHeight: 40)
        .background(selected ? gold.opacity(0.24) : canvas, in: RoundedRectangle(cornerRadius: 5))
        .contextMenu {
            rallyMarkActions(rally)
            Divider()
            highlightReviewActions(rally)
        }
        .accessibilityHint(kind?.rawValue ?? "回合片段")
    }

    private func row(_ rally: Rally, number: Int, needsReview: Bool, turn: Scoreboard.ServiceTurn?, rowIDs: [UUID],
                     ledger: RallyListScores?) -> some View {
        let board = model.scoreboard
        func name(_ side: MatchSide) -> String { listName(side) }
        let award = board.award(for: rally)
        let noServe = board.isNoServeSegment(rally)
        let server = noServe ? "无发球" : turn.map { name($0.player) } ?? "待识别"
        let serverInfo = noServe ? server : server + "（" + (turn?.source ?? "待识别") + "）"
        let suggestion = ledger == nil ? model.suggestedRallyWinner(rally) : nil
        let winner = board.isNonPoint(rally) ? "不计分" : (award?.automatic == false ? award.map { name($0.winner) } :
            suggestion.map { name($0) + "（建议）" }) ?? "待判分"
        let points = ledger?.after(rally).map(ledgerPoints)
        let scoreText = points.map { "，球后比分\($0.left)比\($0.right)" } ?? ""
        let selected = model.selectedID == rally.id
        let junction = betweenDraft?.junction
        let inPair = junction?.clip.id == rally.id || junction?.following?.id == rally.id
        let step = model.reviewStep(for: rally)
        let serviceLet = board.isServiceLet(rally)
        let status = serviceLet ? "发球擦网重发 · 不计分" : step.title(for: rally, noServe: noServe)
        let mark = rally.markDescription.isEmpty ? "" : " · " + rally.markDescription
        let unclear = board.sourceRegion != nil && board.sourceUnclear?.contains(rally.id) == true && !board.isConfirmed(rally)
        let symbol = noServe ? "film" : needsReview || unclear ? "exclamationmark.triangle" : (model.needsReview(rally) ? nil : "checkmark")
        let note: String
        if serviceLet { note = "擦网重发" }
        else if board.isNonPoint(rally) { note = noServe ? "无发球" : "不计分" }
        else if unclear { note = "比分变化未匹配 · 待核对" }
        else if let award, !award.automatic {
            let player = model.pointReasonPlayer(for: award)
            let prefix = award.winner == player ? "得 · " : "失 · "
            if let entry = award.strokeReviews?[player.rawValue] {
                let scene = entry.reasonLabel
                if let scene, scene != "场景不确定" { note = prefix + scene }
                else { note = prefix + entry.stroke.rawValue }
            } else if player == award.winner, let play = award.winningPlay {
                note = prefix + play.rawValue
            } else if player != award.winner, let stage = rally.lossStage {
                note = prefix + stage.rawValue
            } else { note = prefix + "未记原因" }
        } else { note = "待判分" }
        let confirm: (() -> Void)? = selected && step == .boundaries && !rally.excludedAsDuplicate
            ? { if checkingCuts != nil { decideCut(.keep, rally) } else { model.confirmBoundaries(for: rally) } } : nil
        return ZStack {
            Button { selectRallyRow(rally, in: rowIDs) } label: {
                Color.clear.frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("第\(number)球，发球方：\(server)，得分方：\(winner)\(scoreText)，\(note)，\(status)\(mark)")
            .help("第\(number)球 · 发球：\(serverInfo) · 得分：\(winner) · \(note) · \(status) · \(HighlightFilter.kind(of: rally, board: board)?.rawValue ?? "普通回合")\(mark)")
            if ledger != nil {
                recordDetails(rally, number: number, turn: turn, points: points, note: note,
                              warning: needsReview || unclear, selected: selected, rowIDs: rowIDs)
                    .allowsHitTesting(listGameIDs == nil || board.gameID(at: rally.pointTime) == model.reviewGame.id)
            } else {
                rallyColumns(String(number), note: note, symbol: symbol,
                             marks: rally,
                             confirm: confirm, choosingWinner: selected && step == .winner && !rally.excludedAsDuplicate,
                             selected: selected, selectRow: { selectRallyRow(rally, in: rowIDs) }) { side in
                    HStack(spacing: 2) {
                        if turn?.player == side, !noServe {
                            RallyServerMenu(model: model, game: model.reviewGame, clip: rally, turn: turn, paddleOnly: true)
                                .accessibilityLabel("第 \(number) 球，\(name(side))发球，点此更正")
                                .allowsHitTesting(selectedRallyIDs.count <= 1)
                        } else {
                            Color.clear.frame(width: 18, height: 18).allowsHitTesting(false)
                        }
                        rallyScoreCell(rally, side: side, name: name(side), award: award, suggestion: suggestion,
                                       selected: selected, step: step, rowIDs: rowIDs)
                    }
                }
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : (rally.included ? Color.primary : steel))
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 4).fill(selected ? accent : (inPair ? Color.blue.opacity(0.09) : (number.isMultiple(of: 2) ? canvas : .clear)))
                .allowsHitTesting(false)
        }
        .overlay(alignment: .leading) {
            if selected || selectedRallyIDs.contains(rally.id) {
                Capsule().fill(gold).frame(width: 3, height: 14).allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button("查看事件顺序图") {
                model.select(rally)
                showingSequence = true
            }
            Button("预览回合") { model.preview(rally) }
            if offersGameStart {
                Button("从这球调" + model.scoreboard.unit + "起点…") { proposeGameStart(at: rally.start) }
                    .disabled(!canAdjustGameStart)
            }
            poolButton([rally.id])
            rallyMarkActions(rally)
            highlightReviewActions(rally)
            Divider()
            if selectedRallyIDs.count > 1, selectedRallyIDs.contains(rally.id) {
                Button("删除所选 \(selectedRallyIDs.count) 个回合…", role: .destructive) { requestDeletion(selectedRallyIDs) }
            } else {
                Button("删除误识别片段", role: .destructive) {
                    requestDeletion([rally.id])
                }
                .disabled(model.operation != nil)
            }
            Button(rally.included ? "从成片移除" : "加入成片") { model.toggle(rally.id) }
                .disabled(!model.canExportRally(rally))
            if selectedRallyIDs.count > 1, selectedRallyIDs.contains(rally.id) {
                mergePickedButton(selectedRallyIDs)
                Button("合并导出所选 \(selectedRallyIDs.count) 段…") { exportPicked(selectedRallyIDs) }
            }
            Button("仅导出此回合…") { model.requestExport(.combined, ids: [rally.id]) }
                .disabled(!model.canExportRally(rally) || model.operation != nil)
            Button("裁剪并导出…") { model.cropClip(from: rally) }
                .disabled(!model.canCropClip(rally))
        }
    }

    @ViewBuilder private func rallyScoreCell(_ rally: Rally, side: MatchSide, name: String, award: PointAward?, suggestion: MatchSide?,
                                             selected: Bool, step: RallyReviewStep, rowIDs: [UUID]) -> some View {
        if selected, step == .winner {
            let suggested = suggestion == side
            Button {
                if simpleReview, canUsePointPad, model.isPadCandidate(rally) {
                    if model.pictureRally?.id != rally.id { model.select(rally) }
                    scorePictureOnly(side, for: rally)
                } else {
                    model.markWinner(side, for: rally)
                }
            } label: {
                pointBadge("+1", fill: suggested ? Color(red: 1, green: 0.87, blue: 0.88) : panel,
                           ink: pointRed, outline: pointRed)
                    .frame(minWidth: 29, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name + "得分")
            .help(suggested ? "建议判给" + name + "，点选确认" : name + "得分")
        } else if let award, !award.automatic, award.winner != side, step != .nonPoint,
                  !rally.excludedAsDuplicate, canCorrectFromList {
            correctionButton(rally, point: award, selected: selected, rowIDs: rowIDs)
        } else if selected, let award, !award.automatic, award.winner == side, step != .nonPoint {
            Button {
                editingRallyScore = rally.id
            } label: {
                pointBadge("+1").frame(minHeight: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name + "得分，改判")
            .help(award.fromSourceScore == true ? "原片比分识别，点此改判" : "已确认得分，点此改判")
            .popover(isPresented: Binding(get: { editingRallyScore == rally.id },
                                          set: { if !$0 { editingRallyScore = nil } })) {
                scoreCorrection(rally, award: award)
            }
        } else if step != .nonPoint, award?.automatic == false, award?.winner == side {
            pointBadge("+1").allowsHitTesting(false)
        } else if step != .nonPoint, award?.automatic != false, suggestion == side {
            pointBadge("?", fill: canvas, ink: accent).allowsHitTesting(false)
        } else {
            Color.clear.frame(width: 25, height: 18).allowsHitTesting(false)
        }
    }

    private func pointBadge(_ text: String, fill: Color = pointRed, ink: Color = .white, outline: Color = .clear) -> some View {
        Text(text).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(ink)
            .frame(width: 25, height: 18)
            .background(fill, in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(outline) }
    }

    private func scoreCorrection(_ rally: Rally, award: PointAward) -> some View {
        let other = award.winner.opposite
        let otherName = other == .left ? model.scoreboard.leftName : model.scoreboard.rightName
        return VStack(alignment: .leading, spacing: 7) {
            DoubleClickButton {
                editingRallyScore = nil
                if model.correctRallyWinner(award) { keepVisibleAfterScoreChange(rally) }
            } label: {
                Text("双击改判给" + otherName).padding(.horizontal, 6).frame(minHeight: 22)
                    .background(canvas, in: RoundedRectangle(cornerRadius: 4))
            }
            Button("撤销这个得分") {
                editingRallyScore = nil
                model.removeAward(award)
                keepVisibleAfterScoreChange(rally)
            }
            Menu {
                RallyNonPointOptions(mark: { noServe in
                    editingRallyScore = nil
                    model.setNonPoint(rally, ignored: true, noServe: noServe)
                })
            } label: {
                Text("改为不计分").foregroundStyle(accent)
            }
        }
        .foregroundStyle(accent)
        .controlSize(.small).padding(9)
    }

    private func keepVisibleAfterScoreChange(_ rally: Rally) {
        let board = model.scoreboard
        let server = rallyFilter.filtersByServer ? board.serviceTurns(in: model.rallies(in: model.reviewGame))[rally.id]?.player : nil
        if !rallyFilter.includes(rally, board: board, server: server) { selectedRallyFilter = .highlight(.all) }
    }

    @ViewBuilder
    private func speedOptions(_ rally: Rally) -> some View {
        ForEach(ClipSpeed.allCases, id: \.self) { speed in
            Button { model.setClipSpeed(speed, for: rally.id) } label: {
                let title = speed == .normal ? "原速 1×" : speed.label
                if speed == rally.speed { Label(title, systemImage: "checkmark") }
                else { Text(title) }
            }
        }
    }

    @ViewBuilder
    private func rallyMarkActions(_ rally: Rally) -> some View {
        Menu("本球倍速 · " + rally.speed.label) { speedOptions(rally) }
        Menu("回合标记") {
            Picker("星级", selection: Binding(get: { rally.starRating }, set: { model.setRallyRating($0, for: rally.id) })) {
                Text("不标星").tag(nil as Int?)
                ForEach(Rally.starRatings, id: \.self) { rating in
                    Text("\(rating) 星").tag(Optional(rating))
                }
            }
            Picker("颜色", selection: Binding(get: { rally.labelColor }, set: { model.setRallyLabelColor($0, for: rally.id) })) {
                Text("无颜色").tag(nil as RallyLabelColor?)
                ForEach(RallyLabelColor.allCases, id: \.self) { color in
                    Text(color.rawValue).tag(Optional(color))
                }
            }
        }
    }

    @ViewBuilder
    private func highlightReviewActions(_ rally: Rally) -> some View {
        Button("确认精彩球") { model.reviewHighlight(rally.id, as: true) }
            .disabled(rally.highlightReview == true)
        Button("取消精彩推荐") { model.reviewHighlight(rally.id, as: false) }
            .disabled(rally.highlightReview == false)
        if rally.highlightReview != nil {
            Button("恢复自动标注") { model.reviewHighlight(rally.id, as: nil) }
        }
    }

    private func startCutReview(_ game: GameMark) {
        let pending = model.pendingCuts(in: game)
        guard let first = pending.first(where: { $0.id == model.selectedID }) ?? pending.first else { return }
        quickQueue = []
        skippedCuts = []
        checkingCuts = game.id
        doubtfulCutsOnly = false
        selectedRallyFilter = .highlight(.all)
        selectedRallyIDs = []
        timelineSelection = nil
        resetCoverageReview()
        model.editorPane = .rallies
        model.preview(first)
    }

    private func decideCut(_ choice: CutChoice, _ clip: Rally) {
        let game = model.reviewGame
        guard checkingCuts == game.id, model.operation == nil, model.selection == clip,
              model.pendingCuts(in: game).contains(clip) else { return }
        selectedRallyIDs = []
        rallySelectionAnchor = nil
        switch choice {
        case .keep: model.confirmBoundaries(for: clip)
        case .discard:
            guard GameAudit.canDiscardCandidate(clip, board: model.scoreboard) else { return }
            model.deleteRallies([clip.id])
        case .combine:
            guard model.joinedNeighbor(for: clip) != nil else { return }
            requestRallyMerge()
            return
        case .opening:
            if model.startGameAtCut(clip) { model.preview(clip) }
            return
        case .toggleScope:
            doubtfulCutsOnly.toggle()
            skippedCuts = []
            let queue = model.cutQueue(in: game, doubtsOnly: doubtfulCutsOnly)
            if !queue.contains(clip), let next = queue.first { model.preview(next) }
            return
        case .separate:
            model.pausePlayback()
            model.separateJoinedCut(clip)
            doubtfulCutsOnly = false
            if let first = model.pendingCuts(in: game).first(where: { $0.start == clip.start }) { model.preview(first) }
            return
        case .skip: skippedCuts.insert(clip.id)
        case .edit:
            checkingCuts = nil
            model.pausePlayback()
            return
        }
        continueCutReview(game, after: clip.start)
    }

    private func continueCutReview(_ game: GameMark, after start: Double) {
        let pending = model.cutQueue(in: game, doubtsOnly: doubtfulCutsOnly).filter { !skippedCuts.contains($0.id) }
        if let next = pending.first(where: { $0.start > start }) ?? pending.first {
            model.preview(next)
        } else {
            checkingCuts = nil
            model.pausePlayback()
        }
    }

    // The timeline and the single-rally strip edit the same bounds.
    private var showsEditingTimeline: Bool { !inFocus && (!simpleReview || (listHidden ? wideTimeline : expandedTimeline)) }

    private var simpleReview: Bool {
        model.showingEditor && model.clipMode == .allRallies && model.editorPane == .rallies &&
        guided == nil && checkingCuts == nil && coverageReview == nil && !showingSequence &&
        detailID == nil && !model.visibleRallies.isEmpty
    }

    private func listTools(_ clip: Rally?) -> some View {
        HStack(spacing: 6) {
            if splitDraft != nil {
                Text("预览后在画面下方确认拆分").foregroundStyle(steel)
                Spacer()
            } else if betweenDraft?.junction != nil {
                Text("在画面下方调衔接，两球分别保留").foregroundStyle(steel)
                Spacer()
            } else if betweenDraft != nil {
                Text(betweenDraft?.merge == nil ? "在画面下方拖动起点和终点" : "预览后在画面下方确认合并").foregroundStyle(steel)
                Spacer()
            } else if let clip {
                if simpleReview && canUsePointPad {
                    let game = model.reviewGame
                    Menu(model.scoreboard.serviceRule(for: game).label) {
                        ServiceRuleOptions(model: model, game: game)
                    }
                    .help("本" + model.scoreboard.unit + "换发规则")
                } else if !narrowRallyList {
                    servicePaddle
                    Text("发球")
                    pointBadge("+1")
                    Text("得分")
                }
                Spacer(minLength: 0)
                if model.isPadCandidate(clip) {
                    NonPointMenu(model: model, clip: clip) { advancePad(after: clip) }
                }
                Button("完整编辑") { detailID = clip.id }
                    .fixedSize().help("查看剪点、发球、得失分原因和 GIF / MP4")
            } else {
                Text("选择回合开始复盘").font(.caption).foregroundStyle(steel)
                Spacer()
            }
            if needsQuickAdd && (model.selection != nil || !canUsePointPad) { addRallyButton }
        }
        .padding(8).font(.caption).controlSize(.small).disabled(model.operation != nil)
    }

    private func rallyNumber(_ clip: Rally) -> Int {
        (model.visibleRallies.firstIndex { $0.id == clip.id } ?? 0) + 1
    }

    private func scorePictureOnly(_ side: MatchSide, for clip: Rally) {
        if let draft = pictureDraft {
            guard draft.clipID == clip.id else { return }
            if draft.winner == side {
                savePicturePoint(draft, for: clip, reason: nil)
            } else {
                selectPictureWinner(side, for: clip)
            }
            return
        }
        guard simpleReview, canUsePointPad, model.pictureRally?.id == clip.id,
              model.quickScore(clip, winner: side, inferReason: false) else { return }
        advancePad(after: clip)
    }

    private func selectPictureWinner(_ side: MatchSide, for clip: Rally) {
        guard simpleReview, canUsePointPad, model.selection == clip,
              model.pictureRally?.id == clip.id, model.isPadCandidate(clip) else { return }
        model.pausePlayback()
        videoPad = nil
        closeReasonRail()
        pictureDraft = PicturePointDraft(clipID: clip.id, winner: side,
                                         player: model.scoreboard.markedPlayer ?? side.opposite)
    }

    private func savePicturePoint(_ draft: PicturePointDraft, for clip: Rally, reason: StrokeReview?,
                                  inferReason: Bool = true) {
        guard simpleReview, canUsePointPad, model.pictureRally?.id == clip.id,
              pictureTrimID == nil, draft.clipID == clip.id,
              (pictureDraft ?? hoverPoint) == draft,
              draft.player == (model.scoreboard.markedPlayer ?? draft.winner.opposite),
              model.quickScore(clip, winner: draft.winner, reason: reason, inferReason: inferReason && reason == nil) else { return }
        closeReasonRail()
        advancePad(after: clip)
    }

    private func beginGapInsertion(_ gap: AnalysisRange) {
        guard model.currentGap == gap, betweenDraft == nil, splitDraft == nil,
              let number = model.rallyNumber(before: gap) else { return }
        beginBetweenPreview(gap, after: number)
    }

    private func gapInsertionButton(_ gap: AnalysisRange) -> some View {
        Button { beginGapInsertion(gap) } label: {
            Label("从这里补球", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent).tint(accent).fixedSize()
        .disabled(!model.canInsertRally(in: gap))
        .help(gap.duration < Rally.minimumLength ? "空档太短，无法加入回合" : "从当前画面调整起点和终点，确认后继续播放剩余空档")
    }

    private func gapPreviewControls(_ gap: AnalysisRange) -> some View {
        let paused = model.pausedGap == gap
        let elapsed = min(gap.duration, max(0, model.position - gap.start))
        let number = model.rallyNumber(before: gap)
        let title = number.map { "第 \($0)–\($0 + 1) 球间" } ?? "空档"
        return HStack(spacing: 8) {
            Button { model.toggleGapPreview(gap) } label: {
                Label(model.gapAtEnd ? "重播" : paused ? "继续" : "暂停",
                      systemImage: paused ? "play.fill" : "pause.fill")
                    .frame(width: 56)
            }
            gapInsertionButton(gap)
            Button { model.confirmGapAndAdvance(gap) } label: {
                Label("没漏球，下一处", systemImage: "checkmark")
            }
            .buttonStyle(.borderedProminent).tint(gold).foregroundStyle(accent).fixedSize()
            .disabled(number == nil || model.operation != nil || !model.playbackReady)
            .help("确认这段没有漏球，按时间顺序播放本\(model.scoreboard.unit)下一处未核对的空档。⌘Z 可撤销确认")
            ViewThatFits(in: .horizontal) {
                Text("\(title)  \(elapsed, specifier: "%.2f") / \(gap.duration, specifier: "%.2f") 秒").fixedSize()
                Text("\(elapsed, specifier: "%.1f") / \(gap.duration, specifier: "%.1f") 秒").fixedSize()
                Text(title).lineLimit(1)
            }
            .font(.caption.monospacedDigit()).foregroundStyle(steel)
            Slider(value: Binding(get: { elapsed }, set: { offset in
                guard model.currentGap == gap else { return }
                model.seekInGap(gap, to: gap.start + offset)
            }), in: 0...gap.duration)
            .accessibilityLabel("空档进度")
            .help("左右拖动查找漏球，松开后停在当前画面")
            Button { model.pausePlayback() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("退出空档预览").help("退出空档预览")
        }
        .controlSize(.regular).frame(height: 34)
    }

    // Keep full-range scrubbing in the same place when crossing a gap.
    private var pictureGapControls: some View {
        let clips = navigationClips(rallyListContent().rows)
        let previous = clips.last { !$0.excludedAsDuplicate && $0.end <= model.position }
        let next = clips.first { !$0.excludedAsDuplicate && $0.start > model.position }
        return HStack(spacing: 8) {
            Button { if let previous { model.preview(previous) } } label: {
                Image(systemName: "backward.end.fill")
            }.disabled(previous == nil).accessibilityLabel("上一球")
            Button { model.togglePlayback() } label: {
                Label(model.isPlaying ? "暂停" : (model.autoplay == nil ? "看空档" : "播放"), systemImage: model.isPlaying ? "pause.fill" : "play.fill")
            }.buttonStyle(.borderedProminent)
            pictureAutoplay()
            Text("回合外").font(.callout.bold()).foregroundStyle(steel)
            Spacer(minLength: 0)
            if needsQuickAdd { addRallyButton }
            Button { if let next { model.preview(next) } } label: {
                Label(next.map { "看第 \(rallyNumber($0)) 球" } ?? "下一球", systemImage: "forward.end.fill")
            }.disabled(next == nil)
        }.controlSize(.regular).frame(height: 34)
    }

    private func rallyProgress(_ clip: Rally) -> some View {
        SingleRallyProgress(model: model, clip: clip, number: rallyNumber(clip),
            sourceClock: showsSourceClock || !model.usesSelectionClock,
            canSplit: model.canSplitSelection && pictureDraft == nil,
            trimmingID: $pictureTrimID, split: beginSplit)
            .id(clip.id)
    }

    private var reviewTransportClip: Rally? {
        guard let clip = model.selection, model.editorPane == .rallies, model.showingEditor,
              model.clipMode == .allRallies, model.playbackReady, model.operation == nil,
              timelineSelection == nil, selectedRallyIDs.count <= 1, exportPicks == nil,
              coverageReview == nil, !showingSequence,
              checkingCuts != nil || detailID == clip.id || guided?.current?.rallyID == clip.id else { return nil }
        return clip
    }

    private var hasPictureTransport: Bool {
        (simpleReview && canUsePointPad) || reviewTransportClip != nil
    }

    // Keep the active scope visible beside Play. Clicking the main segment
    // always turns off the current mode, including checked-only playback.
    private func pictureAutoplay(compact: Bool = false, onRail: Bool = false) -> some View {
        let mode = model.autoplay ?? .all
        let icon: String
        let title: String
        switch mode {
        case .all: (icon, title) = ("repeat", "连播")
        case .checked: (icon, title) = ("checklist", "连播勾选")
        case .highlights: (icon, title) = ("star.fill", "连播精彩")
        case .exceptional: (icon, title) = ("star.fill", "只播双星")
        }
        let active = model.autoplay != nil
        let ink = onRail ? (active ? gold : PictureRailLayout.secondary) : (active ? Color.white : accent)
        return HStack(spacing: 0) {
            Button { model.toggleAutoplay(mode) } label: {
                HStack(spacing: 3) {
                    Image(systemName: icon)
                    if compact && mode == .exceptional { Image(systemName: icon) }
                    if !compact { Text(title).lineLimit(1).minimumScaleFactor(0.85) }
                }
                .padding(.horizontal, compact ? 2 : 5)
                .frame(height: onRail ? 34 : 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(active ? "关闭连播，暂停和换球不会关闭连播" : "从当前位置连播全部回合")
            .disabled(!active && !model.canFoldRallyTimeline)
            Rectangle().fill(ink.opacity(0.25)).frame(width: 1, height: 12)
            Menu {
                ForEach(StudioModel.Autoplay.allCases, id: \.self) { target in
                    let count = model.autoplayCount(target)
                    let label = switch target {
                    case .all: "连播全部回合"
                    case .checked: "只连播成片勾选"
                    case .highlights: "★ 连播精彩球（含双星） · \(count) 球"
                    case .exceptional: "★★ 只播非常精彩 · \(count) 球"
                    }
                    Button {
                        if model.autoplay != target { model.toggleAutoplay(target) }
                    } label: {
                        if model.autoplay == target { Label(label, systemImage: "checkmark") }
                        else { Text(label) }
                    }
                    .disabled(count == 0)
                }
                if filteringRallies && !listedPreviewIDs.isEmpty {
                    Divider()
                    playListButton(listedPreviewIDs, title: "连播筛选结果 · \(listedPreviewIDs.count) 球")
                }
                let selected = (exportPicks ?? selectedRallyIDs).intersection(listedPreviewIDs)
                if !selected.isEmpty && (exportPicks != nil || selected.count > 1) {
                    playListButton(selected, title: "连播所选 · \(selected.count) 球")
                }
                if hasPictureTransport, let clip = model.selection {
                    Divider()
                    Button("看末拍") { model.previewFinish(clip) }
                        .disabled(pictureTrimID != nil)
                    if !active, model.foldedRallyClock == nil {
                        Button("从当前位置播放（含空档）") {
                            model.pausePlayback()
                            model.togglePlayback()
                        }
                    }
                }
            } label: { Image(systemName: "chevron.down").font(.caption2) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 21, height: onRail ? 34 : 28)
            .overlay {
                if onRail {
                    Image(systemName: "chevron.down").font(.caption2.bold())
                        .foregroundStyle(ink).frame(width: 20, height: 20).background(accent)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("选择播放范围").help("选择播放范围")
        }
        .font(.caption.weight(.medium)).fixedSize()
        .foregroundStyle(ink)
        .background(active && !onRail ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .disabled(!model.playbackReady || model.operation != nil)
    }

    private func rallyPlayButton(_ clip: Rally, rail: PictureRailLayout? = nil) -> some View {
        let here = model.pictureRally?.id == clip.id
        let playing = model.isPlaying
        let title = playing ? "暂停" : model.isRallyPreviewPaused ? "续播" :
            (here && model.atRallyEnd(clip) ? "再看" : (here && model.position > clip.start + 0.05 ? "继续" : "看本球"))
        return Button { model.toggleRallyPlayback(clip) } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .offset(x: playing ? 0 : 1)
                .frame(width: rail?.playSize ?? 42, height: rail?.playSize ?? 42)
                .foregroundStyle(rail == nil ? Color.white : accent)
                .background(rail == nil ? accent : gold, in: Circle()).contentShape(Circle())
        }
        .accessibilityLabel(title)
        .help(model.autoplay != nil || model.isPreviewingRallies ? "暂停或继续连播" : "暂停后从当前位置继续，播到本球末尾停下")
        .font(.callout.bold()).buttonStyle(.plain).fixedSize()
    }

    private func replayButton(_ clip: Rally, rail: PictureRailLayout? = nil) -> some View {
        Button { model.preview(clip) } label: {
            HStack(spacing: 4) {
                if rail != nil {
                    ZStack {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 18, weight: .semibold))
                        Image(systemName: "play.fill").font(.system(size: 7)).offset(x: 0.6, y: 1)
                    }
                } else {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 13, weight: .semibold))
                    Text("重播").font(.caption.weight(.medium))
                }
            }
            .frame(minWidth: rail?.navWidth ?? 26, minHeight: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(rail == nil ? accent : Color.white)
        .accessibilityLabel("重播本球")
        .help(model.autoplay == nil ? "从本球起点重新播放，到终点停下" : "从本球起点重播，然后按当前设置连播")
        .disabled(pictureTrimID != nil || !model.playbackReady || model.operation != nil)
    }

    @ViewBuilder private func boundaryButton(_ clip: Rally, compact: Bool = false) -> some View {
        let here = model.pictureRally?.id == clip.id
        let pending = model.reviewStep(for: clip) == .boundaries && !clip.excludedAsDuplicate
        let checking = checkingCuts == model.reviewGame.id
        if guided == nil && !model.scoreboard.isNonPoint(clip) && !clip.excludedAsDuplicate && (!compact || pending) {
            Button {
                guard pending, model.selection == clip, model.pictureRally?.id == clip.id else { return }
                if checking { decideCut(.keep, clip) }
                else { model.confirmBoundaries(for: clip) }
            } label: {
                Label(pending ? (checking ? "保留" : compact ? "只确认" : "确认回合") : "已确认",
                      systemImage: pending ? "checkmark" : "checkmark.circle.fill")
                    .frame(width: 76, height: 32)
                    .foregroundStyle(pending ? accent : steel)
                    .background(pending && !compact ? gold.opacity(0.38) : canvas, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .disabled(!pending || !here || model.isPreviewingRallies)
            .help(checking ? "保留并继续核对" : "只确认回合完整。直接判分也会同时确认回合。")
            .font(.callout.bold()).buttonStyle(.plain).fixedSize()
        }
    }

    private func rallyTransport(_ clip: Rally) -> some View {
        HStack(spacing: 5) {
            rallyPlayButton(clip)
            replayButton(clip)
            pictureAutoplay()
            if !showsEditingTimeline || checkingCuts != nil { boundaryButton(clip) }
        }
    }

    private func closeReasonRail() {
        reasonPinned = false
        reasonTriggerID = nil
        hoverPoint = nil
        reasonRailID = nil
        pictureDraft = nil
    }

    @ViewBuilder private func pictureReasons(_ clip: Rally, point: PointAward?) -> some View {
        let board = model.scoreboard
        if let point, !point.automatic, clip.isBoundaryConfirmed, reasonRailID == clip.id {
            let player = model.pointReasonPlayer(for: point)
            let draft = PicturePointDraft(clipID: clip.id, winner: point.winner, player: player)
            PictureReasonMenu(draft: draft, pinned: reasonPinned, overButton: reasonTriggerID == clip.id,
                winner: board.lineupName(point.winner, in: model.reviewGame),
                player: board.lineupName(player, in: model.reviewGame),
                ranked: model.reasonFrequency.ranked(won: draft.won),
                existing: point.strokeReviews?[player.rawValue], close: closeReasonRail) { entry in
                    guard model.pictureRally?.id == clip.id, model.selectedID == clip.id,
                          reasonRailID == clip.id else { return }
                    if model.editPointReason(entry, for: point, player: player) {
                        closeReasonRail()
                    } else {
                        model.errorMessage = "本球记录已变化，请重新核对原因。"
                    }
                }
        } else if model.isPadCandidate(clip) {
            if let draft = pictureDraft ?? hoverPoint, draft.clipID == clip.id,
               draft.player == (board.markedPlayer ?? draft.winner.opposite) {
                let browsing = reasonRailID == clip.id
                PictureReasonMenu(draft: draft, pinned: pictureDraft != nil || (browsing && reasonPinned),
                    overButton: browsing ? reasonTriggerID == clip.id : hoveredWinner == draft.winner,
                    winner: board.lineupName(draft.winner, in: model.reviewGame),
                    player: board.lineupName(draft.player, in: model.reviewGame),
                    ranked: model.reasonFrequency.ranked(won: draft.won),
                    existing: nil,
                    sides: browsing ? [ledgerFirst, ledgerFirst.opposite].map { ($0, board.lineupName($0, in: model.reviewGame)) } : [],
                    browse: { side in
                        guard reasonRailID == clip.id, model.selectedID == clip.id, pictureDraft == nil else { return }
                        hoverPoint = PicturePointDraft(clipID: clip.id, winner: side, player: board.markedPlayer ?? side.opposite)
                    }, scoreOnly: {
                        savePicturePoint(draft, for: clip, reason: nil, inferReason: false)
                    }, close: {
                        if (pictureDraft ?? hoverPoint) == draft { closeReasonRail() }
                    }) { entry in
                        savePicturePoint(draft, for: clip, reason: entry)
                    }.id(browsing ? nil : draft.winner)
            }
        }
    }

    private func usesTeamControls(_ clip: Rally) -> Bool {
        !clip.excludedAsDuplicate && !model.scoreboard.isNonPoint(clip) &&
            !model.scoreboard.isNoServeSegment(clip) &&
            (pictureTrimID == clip.id || model.pictureRally?.id == clip.id)
    }

    private func pictureTeam(_ side: MatchSide, clip: Rally, turn: Scoreboard.ServiceTurn?, compact: Bool) -> some View {
        PictureScoreButton(model: model, clip: clip, side: side, turn: turn, number: rallyNumber(clip),
            canScore: model.isPadCandidate(clip), winner: pictureDraft?.winner, compact: compact,
            score: { selectPictureWinner(side, for: clip) },
            preview: { inside in
                if inside {
                    if reasonRailID == clip.id {
                        guard !reasonPinned else { return }
                        closeReasonRail()
                    }
                    if hoverPoint?.winner != side { hoverPoint = nil }
                    hoveredWinner = side
                } else if hoveredWinner == side { hoveredWinner = nil }
            },
            showingPreview: hoverPoint?.winner == side,
            correct: { point in
                guard canUsePointPad, pictureTrimID == nil, pictureDraft == nil,
                      model.selectedID == point.id, model.pictureRally?.id == point.id,
                      point.winner.opposite == side, model.correctRallyWinner(point) else { return }
                closeReasonRail()
                keepVisibleAfterScoreChange(clip)
            })
            .disabled(pictureTrimID != nil)
    }

    private func pictureTransport(_ clip: Rally, rows: [Rally], index: Int, rail: PictureRailLayout? = nil) -> some View {
        let stars = navigatingStars
        let previous = stars ? model.highlightNeighbor(of: clip, previous: true) : (index > 0 ? rows[index - 1] : nil)
        let next = stars ? model.highlightNeighbor(of: clip, previous: false) : (index + 1 < rows.count ? rows[index + 1] : nil)
        return HStack(spacing: rail?.spacing ?? 4) {
            Button { if let previous { model.previewListItem(previous) } } label: {
                Image(systemName: "backward.end.fill").frame(width: rail?.navWidth ?? 26, height: 36).contentShape(Rectangle())
            }
            .disabled(previous == nil || pictureDraft != nil).accessibilityLabel(stars ? "上一个精彩球" : "上一球").help(stars ? "上一个精彩球 ↑" : "上一球 ↑")
            rallyPlayButton(clip, rail: rail)
            replayButton(clip, rail: rail)
            Button { if let next { model.previewListItem(next) } } label: {
                Image(systemName: "forward.end.fill").frame(width: rail?.navWidth ?? 26, height: 36).contentShape(Rectangle())
            }
            .disabled(next == nil || pictureDraft != nil).accessibilityLabel(stars ? "下一个精彩球" : "下一球").help(stars ? "下一个精彩球 ↓" : "下一球 ↓")
        }
        .buttonStyle(.plain).foregroundStyle(rail == nil ? accent : Color.white).fixedSize()
    }

    private func reasonToggle(_ clip: Rally, point: PointAward?, open: Bool) -> some View {
        let player = point.map { model.pointReasonPlayer(for: $0) }
        let entry = player.flatMap { point?.strokeReviews?[$0.rawValue] }
        let detail = entry?.mainScenario.map(ReviewStroke.sceneLabel) ?? entry?.stroke.pickerTitle
        let title = detail.map { (point?.winner == player ? "得 · " : "失 · ") + $0 } ?? "得失原因"
        let available = pictureTrimID == nil && (model.isPadCandidate(clip) || (point?.automatic == false && clip.isBoundaryConfirmed))
        func reveal() {
            guard available, videoPad == nil, model.selectedID == clip.id, model.pictureRally?.id == clip.id,
                  pictureDraft == nil, reasonRailID != clip.id else { return }
            hoveredWinner = nil
            reasonRailID = clip.id
            if model.isPadCandidate(clip) {
                // A preview is not an award. Browsing either side must never pause or score.
                let marked = model.scoreboard.markedPlayer
                let side = hoverPoint?.winner ?? marked ?? .left
                hoverPoint = PicturePointDraft(clipID: clip.id, winner: side, player: marked ?? side.opposite)
            } else { hoverPoint = nil }
        }
        return Button {
            if open && reasonPinned { closeReasonRail() }
            else {
                reveal()
                model.pausePlayback()
                reasonPinned = true
            }
        } label: {
            HStack(spacing: 3) {
                Text("原因")
                Image(systemName: "chevron.up").font(.caption2.bold())
            }
            .font(.callout.weight(.semibold)).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(open ? Color.white.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(open ? gold : PictureRailLayout.secondary)
        .accessibilityLabel(title).help(open && reasonPinned ? "收起原因" : "移入查看原因，点击固定")
        .disabled(!available)
        .onHover { inside in
            if inside && available {
                reasonTriggerID = clip.id
                reveal()
            } else if reasonTriggerID == clip.id { reasonTriggerID = nil }
        }
    }

    @ViewBuilder private func pictureDecision(_ clip: Rally, point: PointAward?, open: Bool, tight: Bool) -> some View {
        if let draft = pictureDraft, draft.clipID == clip.id, model.isPadCandidate(clip) {
            let name = model.scoreboard.lineupName(draft.winner, in: model.reviewGame)
            Button { savePicturePoint(draft, for: clip, reason: nil) } label: {
                Text(tight ? "确认" : "确认 +1").font(.callout.bold()).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(accent).background(gold, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(pictureTrimID != nil)
            .accessibilityLabel("确认给" + name + "记分")
            .help("确认" + name + "得分，或在上方选原因直接保存")
        } else {
            reasonToggle(clip, point: point, open: open)
        }
    }

    private func pictureRail(_ clip: Rally, turn: Scoreboard.ServiceTurn?, rows: [Rally], index: Int) -> some View {
        let point = model.scoreboard.award(for: clip)
        let open = reasonRailID == clip.id || pictureDraft?.clipID == clip.id
        return GeometryReader { geometry in
            let rail = PictureRailLayout(width: geometry.size.width)
            let first = ledgerFirst
            HStack(spacing: 0) {
                HStack(spacing: rail.spacing) {
                    ForEach([first, first.opposite], id: \.self) { side in
                        pictureTeam(side, clip: clip, turn: turn, compact: rail.compact)
                            .frame(width: rail.playerWidth)
                    }
                    pictureDecision(clip, point: point, open: open, tight: rail.compact)
                        .frame(width: rail.reasonWidth)
                }
                rail.separator
                pictureTransport(clip, rows: rows, index: index, rail: rail)
                rail.separator
                HStack(spacing: rail.spacing) {
                    pictureAutoplay(compact: rail.tight, onRail: true)
                        .frame(width: rail.tight ? 50 : 102)
                    PictureStars(model: model, clip: clip, compact: rail.compact)
                        .disabled(pictureTrimID != nil)
                }
            }
            .padding(.horizontal, rail.inset)
            .frame(width: geometry.size.width, height: PictureRailLayout.height)
            .background(accent, in: Capsule())
            .shadow(color: accent.opacity(0.12), radius: 3, y: 1)
        }
        .frame(maxWidth: 736)
        .frame(height: PictureRailLayout.height)
        .task(id: hoveredWinner) {
            guard let side = hoveredWinner, hoverPoint?.winner != side else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard hoveredWinner == side, pictureDraft == nil, reasonRailID == nil, pictureTrimID == nil,
                  videoPad == nil, model.selection == clip, model.pictureRally?.id == clip.id,
                  model.isPadCandidate(clip) else { return }
            hoverPoint = PicturePointDraft(clipID: clip.id, winner: side,
                                           player: model.scoreboard.markedPlayer ?? side.opposite)
        }
        .overlay(alignment: .bottomLeading) {
            if (open || hoverPoint?.clipID == clip.id), pictureTrimID == nil, videoPad == nil {
                pictureReasons(clip, point: point)
                    .id(clip.id)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: -PictureRailLayout.height)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onDisappear {
            hoveredWinner = nil
            if reasonRailID == clip.id || pictureDraft?.clipID == clip.id || hoverPoint?.clipID == clip.id {
                closeReasonRail()
            }
        }
    }

    @ViewBuilder private func pictureControls(_ clip: Rally) -> some View {
        let board = model.scoreboard
        let content = rallyListContent()
        let turns = content.scope.turns
        let rows = navigationClips(content.rows)
        if let index = rows.firstIndex(where: { $0.id == clip.id }) {
            // A live extension can preview footage outside the saved cut.
            let current = pictureTrimID == clip.id ? clip : model.pictureRally
            let combined = usesTeamControls(clip)
            if !showsEditingTimeline {
                HStack(spacing: 6) {
                    rallyProgress(clip)
                    if combined && model.reviewStep(for: clip) == .boundaries && model.isPadCandidate(clip) {
                        boundaryButton(clip, compact: true).disabled(pictureDraft != nil)
                    }
                }
            }
            if combined {
                pictureRail(clip, turn: turns[clip.id], rows: rows, index: index)
            } else {
                HStack(spacing: 6) {
                    pictureTransport(clip, rows: rows, index: index)
                    pictureAutoplay()
                    if current?.id != clip.id {
                        if let current, rows.contains(where: { $0.id == current.id }) {
                            Button("定位画面中的第 \(rallyNumber(current)) 球") {
                                model.select(current, at: model.position)
                            }.frame(maxWidth: .infinity)
                        } else {
                            Text("当前画面不在所选回合内").font(.caption).foregroundStyle(steel)
                                .lineLimit(1).frame(maxWidth: .infinity)
                        }
                    } else {
                        let award = board.award(for: clip)
                        let result = board.isNonPoint(clip) ? "不计分" :
                            award.map { board.lineupName($0.winner, in: model.reviewGame) + "得分" } ?? "查看记录"
                        Label(result, systemImage: "lock.fill").font(.callout.bold())
                            .lineLimit(1).foregroundStyle(accent).frame(maxWidth: .infinity, minHeight: 34)
                            .background(canvas, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        } else {
            HStack {
                rallyTransport(clip)
                Text("这球不在筛选结果中").foregroundStyle(steel)
                Button("显示全部回合") { columnFilters.removeAll(); selectedRallyFilter = .highlight(.all) }
            }
        }
    }

    private var canUsePointPad: Bool {
        splitDraft == nil && betweenDraft == nil && model.showingEditor && model.clipMode == .allRallies && model.editorPane == .rallies &&
        model.operation == nil && model.playbackReady && coverageReview == nil && !showingSequence &&
        checkingCuts == nil && exportPicks == nil && selectedRallyIDs.count <= 1 && timelineSelection == nil
    }

    private var inFocus: Bool { focusReview && canUsePointPad && guided != nil }

    private func toggleFocus() {
        if inFocus { focusReview = false; return }
        guard canUsePointPad else { return }
        focusReview = true
        if guided == nil { startGuided(model.reviewGame) }
    }

    private func finishPad(_ clip: Rally, side: MatchSide, reason: StrokeReview?) {
        guard canUsePointPad, model.selection == clip, !editingPins else { return }
        defer { followPad(after: clip) }
        if guided != nil { guidedPoint(clip, winner: side, reason: reason) }
        else if quickQueue.first == clip.id { submitQuick(clip, winner: side, reason: reason) }
        else if model.quickScore(clip, winner: side, reason: reason) { advancePad(after: clip) }
    }

    // Follow only the explicit score/skip transition. Scrubbing to a different
    // rally, review gaps and the end of a queue must dismiss the popover.
    private func followPad(after clip: Rally) {
        guard videoPad?.id == clip.id else { return }
        guard keepPadOpen, let next = model.selection, next.id != clip.id,
              canUsePointPad, model.scoreboard.gameID(at: clip.pointTime) == model.reviewGame.id else {
            videoPad = nil
            return
        }
        if let session = guided {
            switch session.current {
            case .score, .reason: guard session.current?.rallyID == next.id else { videoPad = nil; return }
            default: videoPad = nil; return
            }
        }
        videoPad = model.isPadCandidate(next) || guided?.current == .reason(next.id) ? next : nil
    }

    private func advancePad(after clip: Rally) {
        defer { followPad(after: clip) }
        editingPins = false
        if let session = guided { guide(session, skip: true); return }
        if quickQueue.first == clip.id { advanceQuick(); return }
        let turns = model.scoreboard.serviceTurns(in: model.visibleRallies)
        let pending = model.quickPoints(in: model.reviewGame).filter {
            $0.id != clip.id && matchesActiveColumns($0) && rallyFilter.includes($0, board: model.scoreboard, server: turns[$0.id]?.player)
        }
        if let next = pending.first(where: { $0.start > clip.start }) ?? pending.first {
            model.preview(next)
        } else { model.pausePlayback() }
    }

    private func pointPad(_ clip: Rally, floating: Bool = false) -> some View {
        QuickPointPanel(model: model, clip: clip,
            remaining: guided?.steps.count ?? (quickQueue.isEmpty ? model.quickPoints(in: model.reviewGame).count : quickQueue.count),
            score: { side, reason in
                if floating && simpleReview && reason == nil {
                    scorePictureOnly(side, for: clip)
                } else { finishPad(clip, side: side, reason: reason) }
            },
            skip: { advancePad(after: clip) },
            close: {
                videoPad = nil
                editingPins = false
                quickQueue = []
                leaveGuide()
                detailID = clip.id
            }, position: $padPosition, customizing: $editingPins, compact: $compactPad, pinned: $keepPadOpen,
            reasonsOnly: guided?.reasonsOnly == true, guided: guided != nil, floating: floating)
        .id(clip.id)
    }

    private func videoAction(at point: UnitPoint) -> Bool {
        guard canUsePointPad, !editingPins else { return false }
        let target: Rally?
        if let session = guided {
            switch session.current {
            case .score, .reason:
                guard let clip = model.selection, clip.id == session.current?.rallyID,
                      clip.start <= model.position, model.position <= clip.end else { return false }
                target = clip
            default: return false
            }
        } else { target = model.pictureRally }
        guard let clip = target else { return false }
        model.pausePlayback()
        if model.selectedID != clip.id { model.select(clip, at: model.position) }
        padAnchor = point
        videoPad = clip
        return true
    }

    @ViewBuilder private func videoPanel(_ clip: Rally) -> some View {
        if model.selection == clip, canUsePointPad,
           model.isPadCandidate(clip) || guided?.current == .reason(clip.id) {
            pointPad(clip, floating: true).frame(width: 345).padding(5)
                .background(StudioKeyboard { key, _ in
                    guard videoPad?.id == clip.id, model.selection == clip else { return false }
                    return pointPadKey(key, floating: true)
                })
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Label("已核对 · 保留原记录", systemImage: "lock.fill")
                if let award = model.scoreboard.award(for: clip) {
                    Text(model.scoreboard.lineupName(award.winner, in: model.reviewGame) + "得分 · " +
                         formatTime(model.navigationOffset(at: award.time)))
                }
                HStack {
                    Button("看整球") { videoPad = nil; model.preview(clip) }
                    Button("看末拍") { videoPad = nil; model.previewFinish(clip) }
                    Button("关闭") { videoPad = nil }
                }
            }.padding(14)
        }
    }

    private func pointPadKey(_ key: UInt16, floating: Bool = false) -> Bool {
        guard canUsePointPad, !editingPins, floating == (videoPad != nil) else { return false }
        if key == 5, let session = guided, session.current != nil {
            if let clip = model.selection, videoPad?.id == clip.id { advancePad(after: clip) }
            else { guide(session, skip: true) }
            return true
        }
        guard let clip = model.selection else { return false }
        if let session = guided {
            guard session.current?.rallyID == clip.id else { return false }
            switch session.current {
            case .score, .reason: break
            default: return false
            }
        } else if !floating && (detailID == clip.id || !matchesActiveColumns(clip) || !rallyFilter.includes(clip, board: model.scoreboard,
                    server: model.scoreboard.serviceTurns(in: model.visibleRallies)[clip.id]?.player)) { return false }
        let reasonsOnly = guided?.current == .reason(clip.id)
        guard reasonsOnly || model.isPadCandidate(clip) else { return false }
        switch key {
        case 15: model.previewFinish(clip); return true
        case 17: model.previewFinish(clip, rate: 0.5); return true
        case 16: model.preview(clip); return true
        default: break
        }
        guard !reasonsOnly else { return false }
        switch key {
        case 38, 40:
            let side: MatchSide = key == 38 ? .left : .right
            if pictureDraft != nil { selectPictureWinner(side, for: clip) }
            else { finishPad(clip, side: side, reason: nil) }
        case 5: advancePad(after: clip)
        case 36, 76:
            guard pictureDraft == nil else { return true }
            if let suggestion = model.padSuggestion(for: clip) {
                finishPad(clip, side: suggestion.winner, reason: suggestion.reason?.atPosition(padPosition))
            }
        default: return false
        }
        return true
    }

    private func startGuided(_ game: GameMark, reasons: Bool = false) {
        guard model.operation == nil, model.playbackReady, model.clipMode == .allRallies else { return }
        checkingCuts = nil
        detailID = nil
        editingPins = false
        quickQueue = []
        resetCoverageReview()
        revealNewRally()
        model.editorPane = .rallies
        model.showReviewGame(game.id)
        guide(GuidedReview(game: game.id, reasonsOnly: reasons))
    }

    private func guide(_ session: GuidedReview, skip: Bool = false) {
        let game = model.reviewGame
        guard session.game == game.id, model.operation == nil else { guided = nil; return }
        model.pausePlayback()
        let pending = model.guidedSteps(in: game, reasonsOnly: session.reasonsOnly)
        let next = session.updated(with: pending, skipping: skip)
        guided = next
        guard let step = next.current else { return }
        switch step {
        case .coverage(let finding):
            model.previewCoverage(finding, in: game, focused: true)
        case .score(let id, let whole):
            guard let clip = model.rallies.first(where: { $0.id == id }) else { return }
            if whole { model.preview(clip) } else { model.previewFinish(clip) }
        case .reason(let id):
            if let clip = model.rallies.first(where: { $0.id == id }) { model.previewFinish(clip) }
        }
    }

    private func guidedPoint(_ clip: Rally, winner: MatchSide, reason: StrokeReview?) {
        guard let session = guided, session.game == model.reviewGame.id, session.current?.rallyID == clip.id else { return }
        switch session.current {
        case .score:
            guard model.quickScore(clip, winner: winner, reason: reason) else { return }
        case .reason:
            guard let reason, model.supplyMissingReason(for: clip, winner: winner, reason: reason) else { return }
        default: return
        }
        guide(session)
    }

    private func leaveGuide() {
        model.pausePlayback()
        guided = nil
    }

    private func guidedPane(_ session: GuidedReview) -> some View {
        let game = model.reviewGame
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(session.reasonsOnly ? "只补原因" : "连续复盘", systemImage: "play.rectangle.fill").font(.headline)
                Text("第 \(model.selectedGameNumber(at: game.start)) \(model.scoreboard.unit)").foregroundStyle(steel)
                Spacer()
                Button("退出", action: leaveGuide)
            }
            Divider()
            if let step = session.current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        switch step {
                        case .coverage(let finding):
                            guidedFinding(finding, session: session)
                        case .score, .reason:
                            if let clip = model.selection, clip.id == step.rallyID {
                                pointPad(clip)
                            }
                        }
                    }
                }
                .id(step.id)
                Divider()
                HStack {
                    Text("剩余 \(session.steps.count) 项 · 稍后 \(session.skipped.count)").foregroundStyle(steel)
                    Spacer()
                    Button("撤销") { model.undoEdit(); guide(session) }.disabled(!model.canUndo)
                }.font(.caption)
            } else {
                Label(session.skipped.isEmpty ? "本轮已完成" : "还有 \(session.skipped.count) 项稍后复查",
                      systemImage: session.skipped.isEmpty ? "checkmark.circle.fill" : "clock")
                    .font(.headline).foregroundStyle(accent)
                if !session.skipped.isEmpty {
                    Button("回看跳过的项目") { startGuided(game, reasons: session.reasonsOnly) }
                }
                let missing = model.guidedSteps(in: game, reasonsOnly: true).count
                if !session.reasonsOnly, missing > 0 {
                    Button("补得失分原因 · \(missing) 球") { startGuided(game, reasons: true) }
                        .help("只补空缺的原因，保留比分和记分时间")
                }
                HStack {
                    Button("返回回合列表", action: leaveGuide).buttonStyle(.borderedProminent).tint(accent)
                    Button("撤销") { model.undoEdit(); guide(session) }.disabled(!model.canUndo)
                }
                Spacer()
            }
        }
        .controlSize(.small).padding(12).modifier(PanelStyle())
    }

    private func guidedFinding(_ finding: CoverageFinding, session: GuidedReview) -> some View {
        let game = model.reviewGame
        func apply(_ choice: CoverageRepair.Choice) {
            guard session.game == game.id, session.current == guided?.current else { return }
            let decision = CoverageRepair(finding: finding, game: game.id, position: model.position, choice: choice)
            if model.applyCoverageRepairs([decision]) == 1 { guide(session) }
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(finding.label).bold()
            Text(formatTime(model.navigationOffset(at: finding.range.start)) + " – " +
                 formatTime(model.navigationOffset(at: finding.range.end))).foregroundStyle(steel).monospacedDigit()
            HStack {
                Button("重播") { model.previewCoverage(finding, in: game) }
                Button("慢放 0.5×") { model.previewCoverage(finding, in: game, rate: 0.5) }
                Button("看前后") { model.previewCoverage(finding, in: game, context: true) }
            }
            HStack {
                Button { apply(.keep) } label: {
                    Label(model.coverageRepairLabel(finding, choice: .keep) ?? "保留", systemImage: "checkmark")
                }.buttonStyle(CoverageDecisionStyle(fill: accent, ink: .white))
                if let label = model.coverageRepairLabel(finding) {
                    Button { apply(.suggested) } label: {
                        Label(label, systemImage: finding.rally == nil ? "plus" : "scissors")
                    }.buttonStyle(CoverageDecisionStyle(fill: gold, ink: accent))
                }
            }
            HStack {
                Button("完整编辑", action: leaveGuide)
                Spacer()
                Button("稍后") { guide(session, skip: true) }
            }
        }.padding(8)
    }

    private func startQuickReview(_ game: GameMark) {
        guard let first = model.quickPoints(in: game).first else { return }
        checkingCuts = nil
        selectedRallyFilter = .highlight(.all)
        selectedRallyIDs = []
        timelineSelection = nil
        resetCoverageReview()
        model.editorPane = .rallies
        quickQueue = model.quickPoints(in: game).map(\.id)
        model.previewFinish(first)
    }

    private func submitQuick(_ clip: Rally, winner: MatchSide, reason: StrokeReview?) {
        guard quickQueue.first == clip.id, model.quickScore(clip, winner: winner, reason: reason) else { return }
        advanceQuick()
    }

    private func advanceQuick() {
        let pending = model.quickPoints(in: model.reviewGame)
        let ids = Set(pending.map(\.id))
        quickQueue = quickQueue.dropFirst().filter(ids.contains)
        if let next = pending.first(where: { $0.id == quickQueue.first }) {
            model.previewFinish(next)
        } else {
            model.pausePlayback()
        }
    }

    @ViewBuilder private func rallyEditor(_ rally: Rally) -> some View {
        if checkingCuts == model.reviewGame.id, model.clipMode == .allRallies,
           model.pendingCuts(in: model.reviewGame).contains(rally) {
            ScrollView {
                CutReviewPanel(model: model, clip: rally, doubtsOnly: doubtfulCutsOnly, skipped: skippedCuts) { decideCut($0, rally) }.id(rally.id)
            }
        } else {
            detailedRallyEditor(rally)
        }
    }

    private func detailedRallyEditor(_ rally: Rally) -> some View {
        let step = model.reviewStep(for: rally)
        return ScrollViewReader { reader in
            ScrollView { editor(rally, step: step).id(rally.id) }
                .onAppear {
                    if step == .lossStage { reader.scrollTo(RallyReviewStep.lossStage) }
                }
                .onChange(of: rally.id) {
                    if step == .lossStage { reader.scrollTo(RallyReviewStep.lossStage) }
                    else { reader.scrollTo(rally.id, anchor: .top) }
                }
                .onChange(of: step) { oldStep, newStep in
                    if newStep == .lossStage {
                        reader.scrollTo(RallyReviewStep.lossStage)
                    } else if newStep == .boundaries || newStep == .winner || oldStep == .lossStage {
                        reader.scrollTo(rally.id, anchor: .top)
                    }
                }
        }
    }

    private func editor(_ rally: Rally, step: RallyReviewStep) -> some View {
        let clips = navigationClips(rallyListContent().rows)
        let previous = RallyListRow.neighbor(in: clips, selected: rally.id, previous: true)
        let next = RallyListRow.neighbor(in: clips, selected: rally.id, previous: false)
        return VStack(alignment: .leading, spacing: 7) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    if let number = model.visibleRallies.firstIndex(where: { $0.id == rally.id }) {
                        Text("第\(number + 1)球").font(.headline).foregroundStyle(accent)
                            .fixedSize()
                    }
                    RallyStarRating(rating: rally.starRating) { model.setRallyRating($0, for: rally.id) }
                        .background(canvas, in: RoundedRectangle(cornerRadius: 5))
                    Spacer(minLength: 3)
                    Button("GIF / MP4") { model.cropClip(from: rally) }
                        .fixedSize()
                        .disabled(!model.canCropClip(rally))
                        .help("裁剪或加字，再导出 GIF 或 MP4（⌥⌘G）")
                        .accessibilityLabel("裁剪或加字并导出 GIF 或 MP4")
                    Menu {
                        rallyMarkActions(rally)
                        highlightReviewActions(rally)
                        Menu("不计分") {
                            nonPointOptions(rally, allowRestore: model.scoreboard.isNonPoint(rally))
                        }
                        Divider()
                        Button("补漏球") { model.insertMissingRally() }.disabled(model.gapForMissingRally == nil)
                        Button("合并下一段") { requestRallyMerge() }.disabled(!model.canMergeSelection)
                        Divider()
                        Button("删除本段", role: .destructive) { requestDeletion([rally.id]) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("片段操作")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                HStack(spacing: 6) {
                    Button { showingSequence = true } label: {
                        HStack(spacing: 8) {
                            Label("查看事件顺序图", systemImage: "arrow.left.arrow.right")
                            if rally.reconstruction?.trajectoryGaps?.isEmpty == false {
                                Text("中间球路待核对")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.link)
                    .help("查看这一球的检测、推断和剪点依据")
                    Menu { speedOptions(rally) } label: {
                        Label("本球 " + rally.speed.label, systemImage: "speedometer")
                            .font(.callout.bold()).foregroundStyle(accent)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(rally.speed == .normal ? canvas : gold, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("设置本球预览与导出的倍速，保留原片剪点和记分时间")
                    .accessibilityLabel("本球倍速 " + rally.speed.label)
                }
                HStack(spacing: 4) {
                    Button { if let previous { model.select(previous) } } label: {
                        Label("上一球", systemImage: "backward.end.fill")
                    }
                    .disabled(previous == nil)
                    if splitDraft != nil || betweenDraft != nil || !showsEditingTimeline {
                        Button { model.preview(rally) } label: {
                            Label("播放本球", systemImage: "play.fill")
                        }
                        .buttonStyle(RallyReviewButtonStyle(emphasized: true))
                        .disabled(!model.playbackReady)
                        .help("只播放本球入点到出点，看到出点就停。")
                    }
                    Button { if let next { model.select(next) } } label: {
                        Label("下一球", systemImage: "forward.end.fill")
                    }
                    .disabled(next == nil)
                }
                .buttonStyle(RallyReviewButtonStyle())
                if detailID == rally.id {
                    Button("返回简洁列表") { detailID = nil }
                }
                if step == .boundaries && needsQuickAdd { addRallyButton }
            }.controlSize(.small)
            if model.clipMode == .allRallies {
                Divider()
                if let suggestion = rally.reviewSuggestion, step == .winner {
                    reviewSuggestionControls(suggestion, for: rally)
                }
                reviewActions(rally, step: step)
            }
        }
        .padding(9)
    }

    @ViewBuilder private func reviewSuggestionControls(_ suggestion: RallyReviewSuggestion, for rally: Rally) -> some View {
        let award = model.scoreboard.award(for: rally)
        let preview = rally.finishPreview(awardTime: award?.time)
        HStack(spacing: 4) {
            if let exchange = suggestion.exchange, rally.highlightReview != false {
                Button {
                    model.playPreview(from: exchange.start, to: exchange.end)
                } label: {
                    Label("看多拍", systemImage: "star")
                }
                .help("回看这一球的多拍相持片段")
            }
            Button {
                model.previewFinish(rally)
            } label: {
                Label(preview.cue?.label ?? (suggestion.finish == nil ? "看末段" : "看得失分"), systemImage: "play")
            }
            .help(preview.cue != nil ? "仅定位疑似末拍，得分方和原因待核对" : suggestion.lastCrossing.map { "最后可见过网 · " + $0.rawValue } ?? "只回看这一球的末段")
        }
        .buttonStyle(RallyReviewButtonStyle())
        if award?.automatic != false {
            if model.hasConflictingWinnerSuggestion(for: rally) {
                Text("画面与原片比分不一致 · 待核对").font(.caption2).foregroundStyle(amberInk)
            } else if let player = model.visualWinnerSuggestion(for: rally) ?? suggestion.sourceWinner {
                let name = player == .left ? model.scoreboard.leftName : model.scoreboard.rightName
                let evidence = suggestion.winnerEnd == nil ? "原片比分建议" : "画面建议"
                Text(evidence + " · " + name + "得分").font(.caption2).foregroundStyle(steel)
            } else {
                Text("画面判分待核对").font(.caption2).foregroundStyle(steel)
            }
        }
    }

    private func initiativeMenu(_ rally: Rally) -> some View {
        let review = model.scoreboard.award(for: rally)?.initiative ?? InitiativeReview()
        return Menu {
            Section("谁先上手") {
                Picker("谁先上手", selection: Binding(
                    get: { review.firstAttack },
                    set: { value in
                        var next = review
                        next.firstAttack = value
                        model.setInitiative(next, for: rally)
                    }
                )) {
                    Text(model.scoreboard.leftName + "先上手").tag(Optional(InitiativeReview.FirstAttack.left))
                    Text(model.scoreboard.rightName + "先上手").tag(Optional(InitiativeReview.FirstAttack.right))
                    Text("双方都没上手").tag(Optional(InitiativeReview.FirstAttack.noAttack))
                    Text("待标").tag(nil as InitiativeReview.FirstAttack?)
                }.labelsHidden()
            }
            Section("发球方第三板") {
                Picker("发球方第三板", selection: Binding(
                    get: { review.thirdBall },
                    set: { value in
                        var next = review
                        next.thirdBall = value
                        if value != review.thirdBall { next.landing = nil }
                        model.setInitiative(next, for: rally)
                    }
                )) {
                    ForEach(InitiativeReview.ThirdBall.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(Optional(option))
                    }
                    Text("待标").tag(nil as InitiativeReview.ThirdBall?)
                }.labelsHidden()
            }
        } label: {
            Label(review.isEmpty ? "主动权" : "主动权已记", systemImage: "bolt")
        }
        .fixedSize()
        .help("记录谁先主动进攻，以及发球方第三板有没有机会")
    }

    @ViewBuilder private func reviewActions(_ rally: Rally, step: RallyReviewStep) -> some View {
        let noServe = model.scoreboard.isNoServeSegment(rally)
        VStack(alignment: .leading, spacing: 6) {
            if !noServe {
                let game = model.scoreboard.games.last { $0.start <= rally.pointTime } ?? model.reviewGame
                let turn = model.scoreboard.serviceTurns(in: model.rallies(in: game))[rally.id]
                HStack(spacing: 5) {
                    servicePaddle
                    RallyServerMenu(model: model, game: game, clip: rally, turn: turn)
                    if rally.isBoundaryConfirmed && !rally.excludedAsDuplicate {
                        Spacer(minLength: 2)
                        Button(rally.serveReceiveNote == nil ? "发接发记录" : "发接发已记") {
                            openServeReview(for: rally)
                        }
                        .fixedSize()
                        if model.scoreboard.award(for: rally)?.automatic == false { initiativeMenu(rally) }
                    }
                    if step == .boundaries || step == .winner {
                        Spacer(minLength: 4)
                        Menu("不计分") { nonPointOptions(rally) }.fixedSize()
                    }
                }
                .foregroundStyle(accent)
                .frame(minHeight: 21)
            }
            switch step {
            case .boundaries: EmptyView()
            case .winner:
                HStack(spacing: 5) {
                    RallyReviewCue(.winner)
                    if model.scoreboard.sourceUnclear?.contains(rally.id) == true {
                        Text("原片比分待核对").foregroundStyle(amberInk)
                    }
                }
                HStack(spacing: 4) {
                    let suggested = model.suggestedRallyWinner(rally)
                    ForEach([MatchSide.left, .right], id: \.self) { side in
                        let name = side == .left ? model.scoreboard.leftName : model.scoreboard.rightName
                        Button {
                            model.markWinner(side, for: rally)
                        } label: {
                            HStack(spacing: 3) {
                                Text(name).lineLimit(1)
                                if suggested == side { Image(systemName: "sparkle").accessibilityHidden(true) }
                                Spacer(minLength: 2)
                                pointBadge("+1")
                            }
                        }
                        .buttonStyle(RallyReviewButtonStyle(guidance: suggested == side))
                        .help(suggested == side ? "建议判给" + name + "，点选确认" : name + "得分")
                    }
                }
            case .nonPoint:
                HStack {
                    let title = model.scoreboard.isServiceLet(rally) ? "发球擦网重发 · 不计分" :
                        (noServe ? "无发球 · 不计分" : "此片段不计分")
                    Label(title,
                          systemImage: noServe ? "film" : "minus.circle")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Menu("更改") { nonPointOptions(rally, allowRestore: true) }
                        .fixedSize()
                }
            case .lossStage, .complete:
                if let award = model.scoreboard.award(for: rally) {
                    let player = model.pointReasonPlayer(for: award)
                    strokeEditor(rally, award: award, player: player, isReviewing: step == .lossStage)
                        .id(RallyReviewStep.lossStage)
                }
            }
            if step == .complete || step == .nonPoint, let next = model.nextRallyToReview {
                let changingGame = model.scoreboard.gameID(at: next.pointTime) != model.scoreboard.gameID(at: rally.pointTime)
                Button {
                    if rallyFilter.requiresConfirmedScore { selectedRallyFilter = .highlight(.all) }
                    model.select(next)
                } label: {
                    HStack {
                        Text(changingGame ? "核对下一局" : "核对下一球")
                        Spacer()
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    .padding(.horizontal, 3)
                }
                .buttonStyle(RallyReviewButtonStyle(guidance: true))
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func nonPointOptions(_ rally: Rally, allowRestore: Bool = false) -> some View {
        Group {
            Button("发球擦网重发") { model.markServiceLet(rally) }
            RallyNonPointOptions(mark: { model.setNonPoint(rally, ignored: true, noServe: $0) },
                                restore: allowRestore ? { model.setNonPoint(rally, ignored: false) } : nil)
        }
    }

    private func chosenStroke(for rally: Rally, award: PointAward, player: MatchSide) -> ReviewStroke? {
        award.strokeReviews?[player.rawValue]?.stroke ??
            (player == award.winner ? nil : rally.lossStage.map(ReviewStroke.from))
    }

    private func isTechniquePickerOpen(_ picker: TechniquePicker) -> Binding<Bool> {
        Binding(get: { techniquePicker == picker },
                set: { isOpen in if !isOpen, techniquePicker == picker { techniquePicker = nil } })
    }

    private func techniquePickerLabel(_ title: String, cue: RallyReviewCue.Step? = nil) -> some View {
        HStack {
            if let cue { RallyReviewCue(cue, inline: true) }
            else { Text(title) }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.caption2)
                .accessibilityHidden(true)
        }
    }

    private func reasonOptions(_ scenarios: [String], entry: StrokeReview?,
                               choose: @escaping (String, ReviewStroke.CourtPosition?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if scenarios.contains(where: ReviewStroke.supportsPosition) {
                Text("位置（可选）").font(.caption2).foregroundStyle(steel)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(scenarios, id: \.self) { scene in
                let title = ReviewStroke.sceneLabel(scene)
                let selected = entry?.mainScenario == scene
                HStack(spacing: 4) {
                    Button { choose(scene, nil) } label: {
                        Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(RallyReviewButtonStyle(emphasized: selected))
                    if ReviewStroke.supportsPosition(scene) {
                        Menu {
                            ForEach(ReviewStroke.CourtPosition.allCases, id: \.self) { position in
                                Button { choose(scene, position) } label: {
                                    if selected && entry?.recordedPosition == position {
                                        Label(position.rawValue, systemImage: "checkmark")
                                    } else { Text(position.rawValue) }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .foregroundStyle(accent).frame(width: 23, height: 23)
                                .background(canvas, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel(title + "的位置，可选")
                        .help("选择正手位或反手位")
                    }
                }
            }
        }
        .padding(8).frame(width: 224)
    }

    private func strokeEditor(_ rally: Rally, award: PointAward, player: MatchSide, isReviewing: Bool) -> some View {
        let won = award.winner == player
        let entry = award.strokeReviews?[player.rawValue]
        let name = player == .left ? model.scoreboard.leftName : model.scoreboard.rightName
        let stage = chosenStroke(for: rally, award: award, player: player)
        let reason = entry?.reasonLabel
        let needsReason = isReviewing && entry?.complete(won: won) != true
        let suggestion = isReviewing ? model.pointReasonSuggestion(for: rally) : nil
        let common: [StrokeReview]
        if !needsReason {
            common = []
        } else if let stage {
            common = model.commonPointReasons(for: stage, won: won).map { StrokeReview(stroke: stage, scenario: $0) }
        } else {
            common = model.commonPointReasonPairs(award: award)
        }
        let strokes = ReviewStroke.stages(won: won)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isReviewing, stage == nil { RallyReviewCue(.stroke) }
                Text(name + (won ? "得分点" : "失分点"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                if needsReason, suggestion?.time == nil {
                    Spacer(minLength: 3)
                    Button {
                        model.playPreview(from: max(rally.start, rally.pointTime - 1.8), to: min(rally.end, rally.pointTime + 0.55))
                    } label: { Label("看末段", systemImage: "play.circle") }
                    .buttonStyle(.borderless)
                    .disabled(!model.playbackReady)
                }
            }
            if let stage {
                let scenarios = stage.selectableScenarios(won: won)
                HStack(spacing: 5) {
                    Button {
                        techniquePicker = .stroke(rally.id)
                    } label: {
                        techniquePickerLabel(stage.pickerTitle)
                    }
                    .buttonStyle(RallyReviewButtonStyle())
                    .frame(width: 112)
                    .help("更改拍次")
                    .popover(isPresented: isTechniquePickerOpen(.stroke(rally.id))) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(strokes, id: \.self) { choice in
                                Button {
                                    techniquePicker = nil
                                    model.reviewStroke(choice, for: rally)
                                } label: {
                                    Text(choice.pickerTitle).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(RallyReviewButtonStyle(emphasized: stage == choice))
                            }
                        }
                        .padding(8).frame(width: 170)
                    }
                    if !scenarios.isEmpty {
                        Button {
                            techniquePicker = .reason(rally.id)
                        } label: {
                            techniquePickerLabel(reason ?? "选原因", cue: needsReason ? .reason : nil)
                        }
                        .buttonStyle(RallyReviewButtonStyle(maximumLines: 2, guidance: needsReason))
                        .popover(isPresented: isTechniquePickerOpen(.reason(rally.id))) {
                            reasonOptions(scenarios, entry: entry) { scene, position in
                                techniquePicker = nil
                                if entry?.mainScenario != scene || entry?.recordedPosition != position {
                                    model.reviewStroke(stage, scenario: scene, position: position, for: rally)
                                }
                            }
                        }
                    } else if entry == nil {
                        Button { model.reviewStroke(stage, for: rally) } label: {
                            RallyReviewCue(.confirmReason, inline: true)
                        }
                        .buttonStyle(RallyReviewButtonStyle(guidance: true))
                    }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(strokes, id: \.self) { choice in
                        Button(choice.pickerTitle) {
                            model.reviewStroke(choice, for: rally)
                        }
                    }
                }
                .buttonStyle(RallyReviewButtonStyle())
            }
            if let suggestion, suggestion.entry.complete(won: won) || stage == nil {
                HStack(spacing: 4) {
                    let text = suggestion.entry.reasonLabel ?? suggestion.entry.stroke.pickerTitle
                    Button {
                        model.acceptPointReason(suggestion, for: rally)
                    } label: {
                        Label("建议 · " + text, systemImage: "sparkle")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("采用建议，" + text)
                    .help(suggestion.evidence)
                    if let time = suggestion.time {
                        Button {
                            model.playPreview(from: max(rally.start, time - 1.45), to: min(rally.end, time + 0.55))
                        } label: {
                            Image(systemName: "play.circle").accessibilityLabel("回看判断依据")
                        }
                        .buttonStyle(.borderless)
                        .help("回看结束前后的球路")
                        .disabled(!model.playbackReady)
                    }
                }
                .font(.caption)
                .controlSize(.mini)
            }
            if !common.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { commonReasonButtons(common, showsStroke: stage == nil, rally: rally) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 3) { commonReasonButtons(common, showsStroke: stage == nil, rally: rally) }
                }
            }
        }
    }

    private func commonReasonButtons(_ common: [StrokeReview], showsStroke: Bool, rally: Rally) -> some View {
        Group {
            Text("常用").font(.caption2.weight(.semibold)).foregroundStyle(steel)
            ForEach(Array(common.enumerated()), id: \.offset) { _, choice in
                let title = [showsStroke ? choice.stroke.pickerTitle : nil, choice.reasonLabel]
                    .compactMap { $0 }.joined(separator: " · ")
                Button {
                    model.reviewStroke(choice.stroke, scenario: choice.scenario, for: rally)
                } label: {
                    Text(title).fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.bordered)
                .font(.caption)
                .controlSize(.mini)
                .help("本项目已用过的标注")
            }
        }
    }

    private func openServeReview(for rally: Rally) {
        model.pausePlayback()
        serveReviewRequest = ServeReviewRequest(id: rally.id)
    }

    private func openServeStudy(selected: Set<UUID>? = nil) {
        guard let id = model.currentProjectHistoryID else { return }
        let clips = model.serveStudyClips()
        var settings = model.serveStudy
        if let selected { settings.selected = clips.filter { selected.contains($0.id) }.map(\.id) }
        model.pausePlayback()
        serveStudyRequest = ServeStudyRequest(id: id, clips: clips, settings: settings)
    }

    private func openMontage() {
        guard let id = model.currentProjectHistoryID else { return }
        model.pausePlayback()
        montageRequest = MontageRequest(id: id, candidates: model.montageCandidates(), items: model.techniqueMontage)
    }

    private func openHighlightLibrary() {
        model.pausePlayback()
        showingHighlightLibrary = true
    }

    private func showsLoadingCard(_ operation: String) -> Bool {
        operation.hasPrefix(MatchVideoReview.title) || operation.hasPrefix("导出") || operation == StudioModel.timelineEventOperation || operation == "逐回合导出" || operation == "分析击球声" || operation == "分析画面与声音" || operation == "补查开局" || operation == "追踪回合末尾的球" || operation == "分析已确认回合" || operation == StudioModel.highlightSearchOperation || operation == StudioModel.highlightIndexOperation
    }

    private func highlightScanScope(for operation: String) -> String? {
        switch operation {
        case StudioModel.highlightSearchOperation:
            return model.analysisRanges.isEmpty ? "全片 · \(formatTime(model.duration))" : "已选片段 · \(formatTime(model.analysisDuration))"
        case StudioModel.highlightIndexOperation:
            return model.frameSelectionLabel + " · " + formatTime(model.analysisDuration)
        default:
            return nil
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let operation = model.operation {
                Text(operation).font(.callout)
                if model.page == .importVideo && operation.hasPrefix("导出") {
                    ProgressView(value: model.progress).controlSize(.small).frame(width: 100)
                } else if !showsLoadingCard(operation) {
                    ProgressView().controlSize(.small)
                }
                Button("取消") { model.cancel() }.controlSize(.small)
            } else {
                if !model.status.isEmpty {
                    Text(model.status).lineLimit(1).foregroundStyle(.secondary)
                }
                if let output = model.exportedFile {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([output])
                    }
                    .controlSize(.small)
                }
            }
            Spacer()
            if model.page == .selectRanges || model.page == .cropFrame || model.page == .markGames {
                Text(model.analysisRanges.isEmpty
                     ? "全片 · \(formatTime(model.duration))"
                     : "已选 \(model.analysisRanges.count) 个片段 · \(formatTime(model.analysisDuration))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if model.showingEditor {
                Text("已选 \(model.includedCount) 段 · 成片约 \(formatTime(model.includedDuration))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .padding(.horizontal, 19)
        .frame(height: 37)
    }
}

private struct ReviewGameStepper: View {
    let games: [GameMark]
    let currentID: Double
    let unit: String
    let compact: Bool
    var adjust: (() -> Void)? = nil
    var canAdjust = false
    let select: (Double) -> Void

    var body: some View {
        if games.count > 1 || adjust != nil, let index = games.firstIndex(where: { $0.id == currentID }) {
            HStack(spacing: 0) {
                if games.count > 1 { step(from: index, forward: false) }
                let title = Text("第\(index + 1)\(unit)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: games.count > 9 ? 40 : 33)
                if let adjust {
                    Menu {
                        Button("调" + unit + "起点…", action: adjust).disabled(!canAdjust)
                        Divider()
                        ForEach(Array(games.enumerated()), id: \.element.id) { j, game in
                            Button { select(game.id) } label: {
                                if j == index { Label("第\(j + 1)\(unit)", systemImage: "checkmark") }
                                else { Text("第\(j + 1)\(unit)") }
                            }
                        }
                    } label: {
                        HStack(spacing: 2) { title; Image(systemName: "chevron.down").font(.caption2) }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .padding(.horizontal, 3).help("切换或调整本" + unit + "起点")
                } else { title.foregroundStyle(steel) }
                if games.count > 1 { step(from: index, forward: true) }
            }
            .buttonStyle(.plain)
            .background(canvas, in: RoundedRectangle(cornerRadius: 6))
            .fixedSize()
        }
    }

    private func step(from index: Int, forward: Bool) -> some View {
        let target = index + (forward ? 1 : -1)
        let available = games.indices.contains(target)
        let title = (forward ? "下一" : "上一") + unit
        return Button {
            if available { select(games[target].id) }
        } label: {
            HStack(spacing: 3) {
                if !forward { Image(systemName: "chevron.left") }
                if !compact { Text(title) }
                if forward { Image(systemName: "chevron.right") }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(accent.opacity(available ? 1 : 0.32))
            .padding(.horizontal, compact ? 8 : 7)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .disabled(!available)
        .accessibilityLabel(title)
        .help(available ? title + " · 第\(target + 1)\(unit)" : title)
    }
}

private struct StudioKeyboard: NSViewRepresentable {
    let handle: (UInt16, NSEvent.ModifierFlags) -> Bool

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }

    final class KeyView: NSView {
        var handle: ((UInt16, NSEvent.ModifierFlags) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !(window.firstResponder is NSText), !(window.firstResponder is NSTextField) else { return event }
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let arrow = event.keyCode == 123 || event.keyCode == 124
                if event.keyCode == 125 || event.keyCode == 126 {
                    guard modifiers.isEmpty, !(window.firstResponder is NSSlider),
                          !(window.firstResponder is NSStepper), !(window.firstResponder is NSPopUpButton) else { return event }
                } else if let shortcut = TrimShortcut(event.keyCode, modifiers: modifiers) {
                    if event.isARepeat && !shortcut.repeats { return event }
                } else if arrow {
                    guard modifiers.isEmpty || modifiers == .shift else { return event }
                } else {
                    guard modifiers.isEmpty, [0, 1, 5, 7, 8, 15, 16, 17, 18, 19, 31, 34, 36, 38, 40, 49, 51, 53, 76, 117].contains(event.keyCode) else { return event }
                    if event.isARepeat { return nil }
                }
                return self.handle?(event.keyCode, modifiers) == true ? nil : event
            }
        }
    }
}

private enum HighlightFilter: String, CaseIterable, Identifiable {
    case suggested = "精彩球候选"
    case all = "全部回合"
    case confirmed = "我确认的精彩球"
    case exceptional = "非常精彩"
    case starred = "已标星"
    case fiveStars = "五星回合"
    case colorMarked = "已标色"
    case serve = "发球得分"
    case receive = "接发得分"
    case thirdBall = "第三板得分"
    case gamePoint = "局点"
    case exchange = "多拍相持"
    case other = "其他精彩候选"

    var id: Self { self }

    func includes(_ rally: Rally, board: Scoreboard) -> Bool {
        switch self {
        case .all: return true
        case .exceptional: return rally.highlightStars == 2 && !rally.excludedAsDuplicate
        case .starred: return rally.starRating != nil
        case .fiveStars: return rally.starRating == 5
        case .colorMarked: return rally.labelColor != nil
        case .suggested: return Self.kind(of: rally, board: board) != nil
        case .serve, .receive, .thirdBall, .exchange, .gamePoint:
            guard rally.highlightReview != false, !rally.excludedAsDuplicate, !board.isNonPoint(rally) else { return false }
            return Self.matchesType(self, rally: rally, board: board)
        default: return Self.kind(of: rally, board: board) == self
        }
    }

    static func kind(of rally: Rally, board: Scoreboard) -> Self? {
        guard !rally.excludedAsDuplicate else { return nil }
        if let review = rally.highlightReview { return review ? .confirmed : nil }
        guard !board.isNonPoint(rally) else { return nil }
        if let type = pointType(board.award(for: rally)) { return type }
        if matchesType(.gamePoint, rally: rally, board: board) { return .gamePoint }
        if matchesType(.exchange, rally: rally, board: board) { return .exchange }
        return rally.hasVisualHighlightEvidence ? .other : nil
    }

    private static func matchesType(_ type: Self, rally: Rally, board: Scoreboard) -> Bool {
        let award = board.award(for: rally)
        switch type {
        case .gamePoint:
            guard award?.automatic == false else { return false }
            let before = board.score(at: rally.start)
            return max(before.left, before.right) >= 10 && before.left != before.right
        case .exchange:
            return rally.reviewSuggestion?.exchange != nil ||
                (rally.hasVisualHighlightEvidence && rally.impulseCount >= 6) ||
                (award?.automatic == false && award?.winningPlay == .rally)
        default:
            return pointType(award) == type
        }
    }

    private static func pointType(_ award: PointAward?) -> Self? {
        guard let award, !award.automatic else { return nil }
        switch award.winningPlay {
        case .serve: return .serve
        case .receive: return .receive
        case .thirdBall: return .thirdBall
        default: break
        }
        guard let entry = award.strokeReviews?[award.winner.rawValue], entry.complete(won: true) else { return nil }
        switch entry.stroke {
        case .serve: return .serve
        case .receive: return .receive
        case .third: return .thirdBall
        default: return nil
        }
    }
}

// These selections belong to the current view, never to the saved edit.
private enum LedgerField: Hashable {
    case number, server, player(MatchSide), score, stage, hand, reason, highlight, inclusion
}

private func ledgerValueOrder(_ a: String, _ b: String) -> Bool {
    a.localizedStandardCompare(b) == .orderedAscending
}

private struct LedgerFilterButton: View {
    let title: String
    let selected: Set<String>
    let options: () -> [String]
    let select: (Set<String>) -> Void
    @State private var open = false
    @State private var hovered = false

    private var fill: Color {
        if !selected.isEmpty { return accent }
        return hovered || open ? accent.opacity(0.10) : Color.clear
    }

    var body: some View {
        let summary = selected.isEmpty ? "全部" : selected.sorted(by: ledgerValueOrder).joined(separator: "、")
        Button { open.toggle() } label: {
            Text(title).lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
                .foregroundStyle(selected.isEmpty ? steel : Color.white)
                .frame(maxWidth: .infinity, minHeight: 19)
                .background(fill, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help("筛选" + title + "（可多选） · " + summary)
        .accessibilityLabel("筛选" + title).accessibilityValue(summary)
        .popover(isPresented: $open, arrowEdge: .bottom) { choices }
    }

    private var choices: some View {
        let values = options()
        let counts = Dictionary(grouping: values, by: { $0 }).mapValues { $0.count }
        // Keep a zero-count selection removable when another column narrows the list.
        let keys = selected.union(counts.keys).sorted { a, b in
            let x = counts[a, default: 0], y = counts[b, default: 0]
            if x != y && title.contains("原因") { return x > y }
            return ledgerValueOrder(a, b)
        }
        return VStack(spacing: 4) {
            HStack {
                Text(selected.isEmpty ? "可多选" : "已选 \(selected.count) 项").foregroundStyle(steel)
                Spacer()
                Button("全部") { select([]) }.disabled(selected.isEmpty)
                Button("完成") { open = false }
                    .buttonStyle(.borderedProminent).tint(accent)
            }
            .font(.caption).controlSize(.small).padding(.horizontal, 5)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(keys, id: \.self) { key in
                        choice(key, count: counts[key, default: 0])
                    }
                }
            }
            .frame(height: CGFloat(min(keys.count, 11)) * 27)
        }
        .font(.callout).padding(7).frame(width: 238)
    }

    private func choice(_ name: String, count: Int) -> some View {
        let checked = selected.contains(name)
        return Button {
            select(checked ? selected.subtracting([name]) : selected.union([name]))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked ? studioBlue : steel.opacity(0.6))
                Text(name).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).frame(height: 26)
            .background(checked ? studioBlue.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

private func ledgerReason(point: PointAward, player: MatchSide, showsStroke: Bool, legacyStage: LossStage?) -> String? {
    guard let review = point.strokeReviews?[player.rawValue] else {
        if player == point.winner { return point.winningPlay?.rawValue }
        return showsStroke ? nil : legacyStage?.rawValue
    }
    if let scene = review.mainScenario, scene != "只记拍次" { return ReviewStroke.sceneLabel(scene) }
    switch review.stroke {
    case .opponentError, .opponentServe, .unclear: return review.stroke.pickerTitle
    default: return nil
    }
}

private enum RallyListFilter: Equatable {
    case highlight(HighlightFilter)
    case technique(RallyTechniqueFilter)
    case playerHighlight(MatchSide, HighlightFilter)
    case opponentServing
    case servedBy(MatchSide)

    var filtersByServer: Bool {
        switch self {
        case .opponentServing, .servedBy: true
        default: false
        }
    }

    var requiresConfirmedScore: Bool {
        switch self {
        case .technique, .playerHighlight: true
        case .highlight, .opponentServing, .servedBy: false
        }
    }

    func title(board: Scoreboard) -> String {
        switch self {
        case .highlight(let filter): filter.rawValue
        case .technique(let filter): filter.title
        case .playerHighlight(let player, let filter):
            (player == .left ? board.leftName : board.rightName) + " · " + filter.rawValue
        case .opponentServing: "只看对手发球"
        case .servedBy(let player): (player == .left ? board.leftName : board.rightName) + "发球"
        }
    }

    func includes(_ rally: Rally, board: Scoreboard, server: MatchSide? = nil) -> Bool {
        switch self {
        case .highlight(let filter): filter.includes(rally, board: board)
        case .technique(let filter): filter.includes(rally, board: board)
        case .playerHighlight(let player, let filter):
            rally.isBoundaryConfirmed && !rally.excludedAsDuplicate && !board.isNonPoint(rally) &&
                board.award(for: rally).map { !$0.automatic && $0.winner == player } == true &&
                filter.includes(rally, board: board)
        case .opponentServing:
            board.markedPlayer.map { server == $0.opposite } ?? false
        case .servedBy(let player):
            server == player
        }
    }
}

private struct RallyFilters: Equatable {
    private(set) var options: [RallyListFilter] = []

    static func highlight(_ type: HighlightFilter) -> Self {
        Self(options: type == .all ? [] : [.highlight(type)])
    }

    var filtersByServer: Bool { options.contains(where: \.filtersByServer) }
    var requiresConfirmedScore: Bool { options.contains(where: \.requiresConfirmedScore) }

    func title(board: Scoreboard) -> String {
        if options.count > 1 { return "筛选 · \(options.count) 项" }
        return options.first?.title(board: board) ?? HighlightFilter.all.rawValue
    }

    func toggling(_ option: RallyListFilter) -> Self {
        if option == .highlight(.all) { return Self() }
        var next = self
        if let index = options.firstIndex(of: option) {
            next.options.remove(at: index)
        } else {
            // A whole category and its individual reasons should not mask each other.
            next.options.removeAll { existing in
                switch (existing, option) {
                case let (.technique(a), .technique(b)):
                    return a.won == b.won && (a.stroke == nil || b.stroke == nil ||
                        (a.stroke == b.stroke && (a.scenario == nil || b.scenario == nil)))
                case (.highlight(.suggested), _), (_, .highlight(.suggested)):
                    return true
                default: return false
                }
            }
            next.options.append(option)
        }
        return next
    }

    // Match any selected value within a group, but require every active group.
    func includes(_ rally: Rally, board: Scoreboard, server: MatchSide?) -> Bool {
        var serverMatch: Bool?
        var techniqueMatch: Bool?
        var highlightMatch: Bool?
        for option in options {
            switch option {
            case .opponentServing, .servedBy:
                serverMatch = serverMatch == true || option.includes(rally, board: board, server: server)
            case .technique:
                techniqueMatch = techniqueMatch == true || option.includes(rally, board: board, server: server)
            case .highlight, .playerHighlight:
                highlightMatch = highlightMatch == true || option.includes(rally, board: board, server: server)
            }
        }
        return serverMatch != false && techniqueMatch != false && highlightMatch != false
    }
}

private struct RallyFilterOptions: View {
    @Binding var selection: RallyFilters
    let board: Scoreboard
    var resetColumns: () -> Void = {}

    var body: some View {
        option(.highlight(.all), title: HighlightFilter.all.rawValue)
        option(.highlight(.confirmed), title: HighlightFilter.confirmed.rawValue)
        if let player = board.markedPlayer {
            option(.opponentServing, title: RallyListFilter.opponentServing.title(board: board))
            playerHighlights(player)
        } else {
            Menu("只看对手发球") {
                ForEach([MatchSide.left, .right], id: \.self) { side in
                    let filter = RallyListFilter.servedBy(side)
                    option(filter, title: filter.title(board: board))
                }
            }
            Menu("选手精彩得分") {
                playerHighlights(.left)
                playerHighlights(.right)
            }
        }
        techniqueMenu(won: true)
        techniqueMenu(won: false)
        Menu("精彩球与标记") {
            ForEach(HighlightFilter.allCases.filter { $0 != .all && $0 != .confirmed }) { type in
                option(.highlight(type), title: type.rawValue)
            }
        }
    }

    private func playerHighlights(_ player: MatchSide) -> some View {
        let name = player == .left ? board.leftName : board.rightName
        let types: [HighlightFilter] = [.suggested, .exchange, .serve, .receive, .thirdBall, .gamePoint, .confirmed, .exceptional, .starred, .fiveStars]
        return Menu(name + "的精彩得分") {
            ForEach(types) { type in
                option(.playerHighlight(player, type), title: type.rawValue)
            }
        }
    }

    private func techniqueMenu(won: Bool) -> some View {
        Menu(won ? "得分点" : "失分点") {
            let result = RallyTechniqueFilter(won: won)
            option(.technique(result), title: result.title)
            ForEach(ReviewStroke.stages(won: won), id: \.self) { stroke in
                let stage = RallyTechniqueFilter(won: won, stroke: stroke)
                let scenes = stroke.scenarios(won: won)
                if scenes.isEmpty {
                    option(.technique(stage), title: stroke.rawValue)
                } else {
                    Menu(stroke.rawValue) {
                        option(.technique(stage), title: "本拍全部")
                        ForEach(scenes, id: \.self) { scene in
                            option(.technique(RallyTechniqueFilter(won: won, stroke: stroke, scenario: scene)),
                                   title: ReviewStroke.sceneLabel(scene))
                        }
                    }
                }
            }
        }
    }

    private func option(_ filter: RallyListFilter, title: String) -> some View {
        let all = filter == .highlight(.all)
        let checked = all ? selection.options.isEmpty : selection.options.contains(filter)
        return Button {
            if all { resetColumns() }
            selection = selection.toggling(filter)
        } label: {
            Label(title, systemImage: checked ? "checkmark.square.fill" : "square")
        }
    }
}

private struct RangeTimeFields: View {
    @ObservedObject var model: StudioModel
    let range: AnalysisRange?
    let applied: () -> Void
    @State private var start: String
    @State private var end: String

    init(model: StudioModel, range: AnalysisRange?, applied: @escaping () -> Void) {
        self.model = model
        self.range = range
        self.applied = applied
        _start = State(initialValue: range.map { formatTime($0.start, precise: true) } ?? "")
        _end = State(initialValue: range.map { formatTime($0.end, precise: true) } ?? "")
    }

    private var proposed: AnalysisRange? {
        let exactStart = range.flatMap { start == formatTime($0.start, precise: true) ? String($0.start) : nil } ?? start
        let exactEnd = range.flatMap { end == formatTime($0.end, precise: true) ? String($0.end) : nil } ?? end
        return model.preciseRange(start: exactStart, end: exactEnd, replacing: range)
    }

    private func apply() {
        guard let proposed, proposed != range else { return }
        model.pausePlayback()
        model.trimRange(proposed, replacing: range)
        model.seek(to: proposed.start)
        applied()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                field("起点", value: $start)
                field("终点", value: $end)
                Button(range == nil ? "加入" : "应用") { apply() }
                    .buttonStyle(.borderedProminent)
                    .disabled(proposed == nil || proposed == range)
                    .fixedSize()
            }
            if proposed == nil && !start.isEmpty && !end.isEmpty {
                Text("请检查起止时间，并避开已选片段。").font(.caption).foregroundStyle(stepInk)
            }
        }
        .onSubmit { apply() }
    }

    private func field(_ name: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(steel)
            TextField("00:00.00", text: value).textFieldStyle(.roundedBorder)
                .font(.callout.monospacedDigit()).accessibilityLabel("原片" + name)
                .help("可输入时:分:秒、分:秒或总秒数")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Session-only picks. The scoreboard, star ratings and 成片 flags stay untouched.
private struct HighlightPicks {
    var games: Set<Double>?
    var scope: HighlightScope = .all
    var ids: Set<UUID> = []

    mutating func toggleGame(_ id: Double) {
        if games == nil { games = [id] }
        else if games?.remove(id) == nil { games?.insert(id) }
    }
}

private struct GameHighlightsPane: View {
    @ObservedObject var model: StudioModel
    @Binding var picks: HighlightPicks
    let export: () -> Void
    @AppStorage("shareVideoScoreboard") private var scoreboard = true

    private struct SectionData: Identifiable {
        let id: Double
        let number: Int
        let rows: [RallyListRow]
    }

    private var sections: [SectionData] {
        let grouped = Dictionary(grouping: model.rallies) { model.scoreboard.gameID(at: $0.pointTime) }
        return model.selectedGames.enumerated().map { index, game in
            let rows = RallyListRow.numbered(grouped[game.id] ?? []).filter {
                model.isHighlight($0.rally, in: picks.scope)
            }
            return SectionData(id: game.id, number: index + 1, rows: rows)
        }
    }

    private func gameButton(_ section: SectionData) -> some View {
        let unit = model.scoreboard.unit
        let active = picks.games?.contains(section.id) == true
        let hint = "第\(section.number)\(unit) · \(section.rows.count) 个精彩球"
        return Button { picks.toggleGame(section.id) } label: {
            HStack(spacing: 4) {
                Text("\(section.number)\(unit)").fontWeight(.semibold)
                Text("\(section.rows.count)").font(.caption2).foregroundStyle(active ? gold : steel)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(active ? Color.white : accent)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(active ? accent : canvas, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hint)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(hint)
    }

    private func games(_ sections: [SectionData]) -> some View {
        let unit = model.scoreboard.unit
        let description = picks.games.map { "已选 \($0.count) \(unit)" } ?? "可多选 · 数字为精彩球数"
        let columns = [GridItem(.adaptive(minimum: 52), spacing: 5)]
        let rowCount = min(3, max(1, (sections.count + 3) / 4))
        return VStack(alignment: .leading, spacing: 8) {
            Picker("精彩程度", selection: $picks.scope) {
                Text("★ 全部精彩球").tag(HighlightScope.all)
                Text("★★ 非常精彩").tag(HighlightScope.exceptional)
            }.labelsHidden().pickerStyle(.segmented)
            HStack {
                Button("整场") { picks.games = nil }
                    .buttonStyle(.plain).foregroundStyle(picks.games == nil ? accent : studioBlue)
                    .fontWeight(picks.games == nil ? .bold : .regular)
                Spacer()
                Text(description).foregroundStyle(steel)
            }.font(.callout)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 5) {
                    ForEach(sections) { section in gameButton(section) }
                }
            }.frame(height: CGFloat(rowCount * 33 - 5))
        }
    }

    private func clipRow(_ row: RallyListRow, available: Bool) -> some View {
        let clip = row.rally
        let picked = picks.ids.contains(clip.id)
        let current = model.selectedID == clip.id
        return HStack(spacing: 6) {
            Button {
                if picked { picks.ids.remove(clip.id) } else { picks.ids.insert(clip.id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: picked ? "checkmark.square.fill" : "square")
                        .font(.body).foregroundStyle(picked ? studioBlue : steel)
                    Text("第\(row.number)球").fontWeight(.medium)
                    Text(clip.highlightStars == 2 ? "★★" : "★").foregroundStyle(amberInk)
                    Spacer(minLength: 0)
                    Text(available ? formatTime(model.navigationOffset(at: clip.start)) : "待核对剪点")
                        .font(.caption.monospacedDigit()).foregroundStyle(steel)
                }
                .frame(minHeight: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!available)
            .accessibilityAddTraits(picked ? .isSelected : [])
            Button {
                model.toggleRallyPreview(ids: [clip.id])
            } label: {
                Image(systemName: "play.fill").frame(width: 25, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).help("只看这一球").disabled(!available || !model.playbackReady)
        }
        .padding(.horizontal, 7)
        .background(current ? studioBlue.opacity(0.12) : picked ? canvas : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
    }

    private func results(_ visible: [SectionData], available: Set<UUID>) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if visible.isEmpty {
                        Text(picks.games?.isEmpty == true ? "请选择比赛局次" : "所选范围没有符合星级的回合")
                            .font(.callout).foregroundStyle(steel).padding(.vertical, 20)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(visible) { section in
                        Text("第 \(section.number) \(model.scoreboard.unit)  ·  \(section.rows.count) 球")
                            .font(.caption.weight(.semibold)).foregroundStyle(steel)
                            .padding(.top, 5).padding(.leading, 7)
                        ForEach(section.rows) { row in
                            clipRow(row, available: available.contains(row.rally.id)).id(row.rally.id)
                        }
                    }
                }
            }
            .onChange(of: model.selectedID) { _, id in
                if let id, model.listPreviewIDs.contains(id) { reader.scrollTo(id) }
            }
        }
    }

    private func actions(_ ids: Set<UUID>, available: Set<UUID>) -> some View {
        let queue = ids.isEmpty ? available : ids
        let running = !queue.isEmpty && model.listPreviewIDs == queue
        let label = running ? (model.isRallyPreviewPaused ? "继续" : "暂停") : (ids.isEmpty ? "连播全部" : "连播所选")
        return VStack(spacing: 9) {
            HStack {
                if model.scoreboard.sourceRegion == nil {
                    Toggle("记分牌", isOn: $scoreboard)
                }
                Spacer()
                Text("已选 \(ids.count) 球").monospacedDigit().fontWeight(.semibold)
            }
            HStack {
                Button { model.toggleListPreview(queue) } label: {
                    Label(label, systemImage: running && !model.isRallyPreviewPaused ? "pause.fill" : "play.fill")
                }.disabled(queue.isEmpty || !model.playbackReady)
                Spacer(minLength: 2)
                Button(action: export) {
                    Label("导出所选", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent).tint(accent).disabled(ids.isEmpty)
                .help("按录像顺序合成一个 MP4，不改变成片勾选")
            }
        }
    }

    var body: some View {
        let all = sections
        let visible = all.filter { !$0.rows.isEmpty && (picks.games?.contains($0.id) ?? true) }
        let clips = visible.flatMap { $0.rows.map(\.rally) }
        let available = Set(clips.filter(model.canExportRally).map(\.id))
        let selected = picks.ids.intersection(available)
        return VStack(alignment: .leading, spacing: 9) {
            games(all)
            Divider()
            HStack(spacing: 6) {
                Text("\(available.count) 球可选").monospacedDigit()
                Spacer(minLength: 2)
                Button("全选") { picks.ids = available }
                    .disabled(available.isEmpty || selected == available)
                    .keyboardShortcut("a", modifiers: .command)
                Button("清空") { picks.ids = [] }.disabled(selected.isEmpty)
            }
            if clips.count > available.count {
                Text("\(clips.count - available.count) 球需先核对剪点，暂不导出").font(.caption).foregroundStyle(steel)
            }
            results(visible, available: available)
            Divider()
            actions(selected, available: available)
        }
        .controlSize(.small).font(.callout).foregroundStyle(accent)
        .padding(10).modifier(PanelStyle())
        .disabled(model.operation != nil)
        .onChange(of: available, initial: true) { picks.ids.formIntersection(available) }
        .onChange(of: selected.isEmpty ? available : selected) {
            if !model.listPreviewIDs.isEmpty { model.pausePlayback() }
        }
    }
}

private struct ShareExportPane: View {
    private enum Scope: String, CaseIterable {
        case current = "当前片段"
        case game = "本局"
        case checked = "已勾选"
        case all = "整场回合"
        case highlights = "★ 全部精彩球"
        case exceptional = "★★ 非常精彩"

        var stars: HighlightScope? {
            switch self {
            case .highlights: return .all
            case .exceptional: return .exceptional
            default: return nil
            }
        }
    }

    @ObservedObject var model: StudioModel
    let export: (ExportMode, Set<UUID>?) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("shareVideoScoreboard") private var scoreboard = true
    @AppStorage("shareStudioLogo") private var studioLogo = true
    @AppStorage("shareVideoAnalysis") private var analysis = true
    @State private var scope = Scope.checked
    @State private var highlightAnalysis = false

    private var ids: Set<UUID>? {
        switch scope {
        case .game, .highlights, .exceptional: return nil
        case .current: return Set([model.selection?.id].compactMap { $0 })
        case .checked: return nil
        case .all: return Set(model.rallies.map(\.id))
        }
    }

    var body: some View {
        let game = scope == .game ? model.reviewGame.id : nil
        let stars = scope.stars.map { model.highlightExport($0) }
        let clips = stars?.clips ?? game.map(model.gameExportClips) ?? model.exportClips(ids: ids)
        let includeAnalysis = stars == nil ? $analysis : $highlightAnalysis
        let footage = model.exportDuration(for: clips)
        let tail = includeAnalysis.wrappedValue && !clips.isEmpty ? model.analysisTailDuration(game: game) : 0
        let estimatedSize = max(1_000_000, Int64((footage + tail) * ShareVideo.bytesPerSecond))
        let size = model.shareResolution
        return VStack(alignment: .leading, spacing: 16) {
            Label("导出视频", systemImage: "square.and.arrow.up")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                Text("片段范围").font(.callout.weight(.semibold))
                Picker("片段范围", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { option in
                        Text(option == .game ? "第\(model.selectedGameNumber(at: model.reviewGame.id))\(model.scoreboard.unit)" : option.rawValue).tag(option)
                    }
                }.labelsHidden().pickerStyle(.segmented)
                if let stars, stars.skipped > 0 {
                    Text("\(stars.skipped) 球需先核对剪点，暂不导出。").font(.caption).foregroundStyle(stepInk)
                }
                if let stars, stars.clips.isEmpty && stars.skipped == 0 {
                    Text(scope == .exceptional ? "还没有标为 ★★ 的回合。" : "还没有标为 ★ 或 ★★ 的回合。")
                        .font(.caption).foregroundStyle(stepInk)
                } else if clips.isEmpty && stars == nil {
                    Text("这个范围没有可导出的片段。").font(.caption).foregroundStyle(stepInk)
                } else if !clips.isEmpty {
                    Text("\(clips.count) 段 · 画面 \(formatTime(footage))").font(.caption.monospacedDigit()).foregroundStyle(steel)
                }
            }
            HStack(spacing: 18) {
                if model.scoreboard.sourceRegion == nil {
                    Toggle("记分牌", isOn: $scoreboard)
                } else {
                    Label("保留原片比分", systemImage: "rectangle.inset.filled")
                }
                Toggle(game == nil ? "整场分析片尾" : "本" + model.scoreboard.unit + "分析片尾", isOn: includeAnalysis)
                Toggle("88studio", isOn: $studioLogo)
            }.font(.callout)
            VStack(alignment: .leading, spacing: 5) {
                Text(size.width > 0 ? "\(Int(size.width)) × \(Int(size.height)) · HEVC MP4" : "HEVC MP4")
                    .font(.callout.monospacedDigit().weight(.semibold))
                if !clips.isEmpty {
                    let sizeLabel = ByteCountFormatter.string(fromByteCount: estimatedSize, countStyle: .file)
                    Text("总长 \(formatTime(footage + tail))" + (tail > 0 ? "（含片尾 \(formatTime(tail))）" : "") +
                         " · 目标约 \(sizeLabel) 以内")
                        .font(.caption).foregroundStyle(steel)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(gold.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
            HStack {
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("导出 MP4…") {
                    let board = scoreboard && model.scoreboard.sourceRegion == nil
                    if let stars = scope.stars {
                        export(.highlights(stars, scoreboard: board, analysis: highlightAnalysis), nil)
                    } else {
                        export(.share(scoreboard: board, analysis: analysis, game: game), ids)
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(clips.isEmpty)
            }
        }
        .padding(20).frame(width: 560)
        .foregroundStyle(accent).tint(accent)
        .onAppear {
            if model.autoplay == .exceptional && model.autoplayCount(.exceptional) > 0 {
                scope = .exceptional
            } else if (model.autoplay == .highlights || model.includedCount == 0) && model.hasPlayableHighlights {
                scope = .highlights
            }
        }
    }
}

private struct ExportClipsPicker: View {
    @ObservedObject var model: StudioModel
    let initialFilter: RallyFilters
    let export: (ExportMode, Set<UUID>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<UUID> = []
    @State private var filter: RallyFilters = .highlight(.all)

    @State private var anchor: UUID?

    private var gameSections: [(game: GameMark, clips: [Rally], rows: [(offset: Int, element: Rally)])] {
        let board = model.scoreboard
        return model.selectedGames.map { game in
            let clips = model.rallies(in: game).filter { !$0.excludedAsDuplicate }
            let turns = filter.filtersByServer ? board.serviceTurns(in: clips) : [:]
            let rows = clips.enumerated().filter { filter.includes($0.element, board: board, server: turns[$0.element.id]?.player) }
            return (game, clips, rows)
        }
    }

    private func toggle(_ id: UUID, visibleExportIDs ids: [UUID]) {
        if NSEvent.modifierFlags.contains(.shift), let anchor,
           let first = ids.firstIndex(of: anchor), let last = ids.firstIndex(of: id) {
            selection.formUnion(ids[min(first, last)...max(first, last)])
        } else {
            if selection.remove(id) == nil { selection.insert(id) }
            anchor = id
        }
    }

    var body: some View {
        let sections = gameSections
        let visibleExportIDs = sections.flatMap { $0.rows.map(\.element).filter(model.canExportRally).map(\.id) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("挑选要导出的片段").font(.title3.weight(.semibold))
            HStack {
                Text("已选 \(selection.count) 段").monospacedDigit()
                Spacer()
                Button("全选当前列表") { selection.formUnion(visibleExportIDs) }
                    .keyboardShortcut("a", modifiers: .command).disabled(visibleExportIDs.isEmpty)
                Button("沿用成片勾选") {
                    selection = Set(model.exportClips(ids: nil).map(\.id)).intersection(visibleExportIDs)
                }
                Button("清空") { selection = []; anchor = nil }.disabled(selection.isEmpty)
            }
            Menu {
                RallyFilterOptions(selection: $filter, board: model.scoreboard)
            } label: {
                Label(filter.title(board: model.scoreboard), systemImage: "line.3.horizontal.decrease.circle")
            }
            .onChange(of: filter) { anchor = nil }
            Text("点击勾选多段 · Shift 连选 · ⌘A 全选当前列表")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(Array(sections.enumerated()), id: \.element.game.id) { index, section in
                    Section("第 \(index + 1) \(model.scoreboard.unit)") {
                        if section.rows.isEmpty {
                            Text(section.clips.isEmpty ? "本局还没有片段" : "本局没有符合筛选条件的片段")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(section.rows, id: \.element.id) { number, clip in
                            Button { toggle(clip.id, visibleExportIDs: visibleExportIDs) } label: {
                                HStack {
                                    Image(systemName: selection.contains(clip.id) ? "checkmark.square.fill" : "square")
                                    Text("第 \(number + 1) 段")
                                    RallyMarkBadge(rally: clip)
                                    if let type = HighlightFilter.kind(of: clip, board: model.scoreboard) {
                                        Label(type.rawValue, systemImage: "star.fill").font(.caption).foregroundStyle(amberInk)
                                    }
                                    Text(formatTime(model.navigationOffset(at:clip.start)) + " – " + formatTime(model.navigationOffset(at:clip.end)))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                    if case .technique(let technique) = filter.options.first,
                                       let entry = model.scoreboard.recordedTechnique(for: clip, won: technique.won) {
                                        Text(entry.reasonLabel ?? entry.stroke.rawValue)
                                            .font(.caption).foregroundStyle(accent).lineLimit(1)
                                    } else if model.scoreboard.isNoServeSegment(clip) {
                                        Text("无发球").font(.caption).foregroundStyle(.secondary)
                                    } else if model.scoreboard.award(for: clip)?.automatic == false {
                                        Text("已判分").font(.caption).foregroundStyle(accent)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(clip.markDescription)
                            .accessibilityAddTraits(selection.contains(clip.id) ? .isSelected : [])
                            .disabled(!model.canExportRally(clip))
                        }
                    }
                }
            }
            HStack {
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("分别导出…") { export(.separate, selection) }.disabled(selection.count < 2)
                Button(selection.count > 1 ? "合成一个 MP4…" : "导出 MP4…") { export(.combined, selection) }
                    .buttonStyle(.borderedProminent).disabled(selection.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 540, height: 450)
        .onAppear {
            filter = initialFilter
            selection.removeAll()
            anchor = nil
        }
    }
}

private struct ProjectNameButton: View {
    let title: String
    let filename: String
    let rename: () -> Void

    private var project: some View {
        HStack(spacing: 5) {
            Text(title).font(.headline).lineLimit(2).truncationMode(.middle)
            Image(systemName: "pencil").foregroundStyle(accent).fixedSize()
        }
    }

    private var source: some View {
        Text("原片  \(filename)").font(.caption).foregroundStyle(steel)
            .lineLimit(1).truncationMode(.middle)
    }

    var body: some View {
        Button(action: rename) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { project; source }.fixedSize()
                VStack(alignment: .leading, spacing: 2) { project; source }
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("重命名项目 \(title)，原片 \(filename)")
        .help("\(title)\n原片  \(filename)\n点击修改项目名称")
    }
}

private struct ProjectRenameSheet: View {
    let title: String
    let filename: String
    let rename: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var message: String?
    @FocusState private var focused: Bool

    init(title: String, filename: String, rename: @escaping (String) throws -> Void) {
        self.title = title
        self.filename = filename
        self.rename = rename
        _name = State(initialValue: title)
    }

    var body: some View {
        let newName = name.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名项目").font(.headline)
            HStack(spacing: 10) {
                Text("原片  \(filename)").font(.callout).foregroundStyle(steel)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button("用原片名") {
                    name = (filename as NSString).deletingPathExtension
                    focused = true
                }
                .controlSize(.small).fixedSize()
                .help("将原视频文件名填入项目名称，保留原视频文件不变")
            }
            // The native rounded border forces this field back to one line on macOS.
            TextField("项目名称", text: $name, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(2...6)
                .fixedSize(horizontal: false, vertical: true)
                .focused($focused)
                .padding(9)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(focused ? Color.accentColor : line, lineWidth: focused ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
                .onSubmit { save(newName) }
                .onChange(of: name) { message = nil }
            if let message { Text(message).font(.caption).foregroundStyle(stepInk) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存名称") { save(newName) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(newName.isEmpty || newName == title)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear { focused = true }
    }

    private func save(_ newName: String) {
        guard !newName.isEmpty, newName != title else { return }
        do {
            try rename(newName)
            dismiss()
        } catch { message = error.localizedDescription }
    }
}

private struct PlayerProfilesPanel: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var left = PlayerProfile()
    @State private var right = PlayerProfile()

    @State private var match = MatchDetails()
    @State private var showsPlayers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("比赛与选手资料").font(.title3.weight(.semibold))
            Picker("资料栏目", selection: $showsPlayers) {
                Text("本场比赛").tag(false)
                Text("选手资料").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            if showsPlayers {
                HStack(alignment: .top) {
                    profile(model.scoreboard.leftName, fields: $left)
                    profile(model.scoreboard.rightName, fields: $right)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow { Text("赛事平台"); TextField("平台名称", text: $match.platform) }
                    GridRow { Text("比赛链接"); TextField("赛事或报名页网址（选填）", text: $match.eventURL) }
                    GridRow { Text("参赛组别"); TextField("例如 U1799", text: $match.division) }
                    GridRow {
                        Text("比赛阶段")
                        Picker("比赛阶段", selection: $match.stage) {
                            Text("未填写").tag(nil as TournamentStage?)
                            ForEach(TournamentStage.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }.labelsHidden()
                    }
                }
                Divider()
                Text("本场报名积分").font(.headline)
                HStack(spacing: 20) {
                    LabeledContent(model.scoreboard.leftName) {
                        TextField("积分", text: $match.leftEntryRating)
                    }
                    LabeledContent(model.scoreboard.rightName) {
                        TextField("积分", text: $match.rightEntryRating)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存资料") {
                    model.setPlayerProfiles(left: left, right: right, match: match)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 550)
        .onAppear {
            match = model.scoreboard.matchDetails ?? MatchDetails()
            left = model.scoreboard.leftProfile ?? PlayerProfile()
            right = model.scoreboard.rightProfile ?? PlayerProfile()
        }
    }

    private func profile(_ name: String, fields: Binding<PlayerProfile>) -> some View {
        GroupBox(name) {
            VStack(spacing: 7) {
                TextField("打法（如横板两面弧圈）", text: fields.style).accessibilityLabel(name + "打法")
                TextField("正手胶皮", text: fields.forehand).accessibilityLabel(name + "正手胶皮")
                TextField("反手胶皮", text: fields.backhand).accessibilityLabel(name + "反手胶皮")
                TextField("积分（可注明平台）", text: fields.rating).accessibilityLabel(name + "积分")
            }
            .padding(5)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct StudioStepIndicator: View {
    let current: StudioPage
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 7) {
                Text("\(current.rawValue)/\(StudioPage.allCases.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(stepInk)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(stepFill, in: RoundedRectangle(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(stepOutline).allowsHitTesting(false) }
                Text(title(for: current)).font(.headline)
                Image(systemName: "chevron.down")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看全部步骤")
        .accessibilityLabel("第 \(current.rawValue) 步，\(title(for: current))，查看全部步骤")
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(StudioPage.allCases, id: \.self) { step in
                    HStack(spacing: 10) {
                        Text("\(step.rawValue)").font(.caption.monospacedDigit()).frame(width: 18)
                        Text(title(for: step))
                        Spacer()
                        if step == current { Image(systemName: "circle.fill").font(.system(size: 6)) }
                    }
                    .foregroundStyle(step == current ? stepInk : Color.secondary)
                    .fontWeight(step == current ? .semibold : .regular)
                }
            }
            .padding(16)
            .frame(width: 178)
        }
    }

    private func title(for step: StudioPage) -> String {
        switch step {
        case .importVideo: "选择视频"
        case .selectRanges: "选择片段"
        case .cropFrame: "裁剪视野"
        case .markGames: "标记分局"
        case .editor: "剪辑与核对"
        }
    }
}

private struct RallyTableFrame: View {
    let phase: Double

    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x:size.width/182, y:size.height/84)
            func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x:x,y:y) }
            func stroke(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: CGFloat) {
                var path = Path()
                path.move(to:a); path.addLine(to:b)
                ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:width,lineCap:.round))
            }
            let field = CGRect(x:0,y:0,width:182,height:84)
            ctx.fill(Path(roundedRect:field,cornerRadius:14),with:.color(accent))
            let surface = Color(red:0.15,green:0.34,blue:0.51)
            let rim = Color(red:0.65,green:0.77,blue:0.85)
            for x in [27.0,155.0] { stroke(point(x,65),point(x,75),surface,4) }
            var table = Path()
            table.addLines([point(29,43),point(153,43),point(168,66),point(14,66)])
            table.closeSubpath()
            ctx.fill(table,with:.color(surface))
            ctx.stroke(table,with:.color(rim),lineWidth:1.2)
            stroke(point(21.5,54.5),point(160.5,54.5),rim.opacity(0.65),0.7)

            var net = Path()
            net.addLines([point(91,33),point(91,43),point(94,66),point(94,56)])
            net.closeSubpath()
            ctx.fill(net,with:.color(accent))
            stroke(point(91,33),point(94,56),.white,1.3)
            stroke(point(94,56),point(94,67),rim,1.4)

            let x = -8 + 198 * phase
            let height: Double
            if phase < 0.25 {
                height = 32 * (1 - pow(phase / 0.25, 2))
            } else if phase < 0.75 {
                let u = (phase - 0.25) / 0.5
                height = 96 * u * (1 - u)
            } else {
                let elapsed = phase - 0.75
                height = elapsed * (145 - 384 * elapsed)
            }
            let radius = 4.6, y = 54.5-height-radius
            if (21.5...160.5).contains(x) {
                let width = 2*radius/(1+height/30)
                ctx.fill(Path(ellipseIn:CGRect(x:x-width/2,y:53,width:width,height:3)),
                         with:.color(accent.opacity(0.72-height/80)))
            }
            ctx.fill(Path(ellipseIn:CGRect(x:x-radius,y:y-radius,width:2*radius,height:2*radius)),with:.color(gold))
        }
    }
}

private struct RallyLoadingView: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let subtitle: String?
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
                let phase = reduceMotion ? 0.18 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                RallyTableFrame(phase:phase).clipShape(RoundedRectangle(cornerRadius:14))
            }
            .frame(width: 182, height: 84)
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            ProgressView(value: progress).frame(width: 182)
            Text("\(Int(progress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button { openWindow(id: "studio") } label: {
                Label("新窗口打开其他项目", systemImage: "macwindow.badge.plus")
                    .font(.callout.weight(.semibold))
                    .frame(width: 182, height: 32)
                    .foregroundStyle(accent)
                    .background(gold, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在新窗口选择另一个项目（⌘N）")
            Text("保留此窗口，任务会继续运行")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.29), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct RallyStarRating: View {
    let rating: Int?
    let setRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Rally.starRatings, id: \.self) { value in
                let filled = value <= (rating ?? 0)
                Button { setRating(value) } label: {
                    Image(systemName: filled ? "star.fill" : "star")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(filled ? amberInk : steel)
                        .frame(width: 25, height: 26)
                        .contentShape(Rectangle())
                }
                .help("设为 \(value) 星")
                .accessibilityLabel("\(value) 星")
                .accessibilityAddTraits(value == rating ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

private struct RallyMarkControls: View {
    let rally: Rally
    let setRating: (Int?) -> Void
    let setColor: (RallyLabelColor?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 1) {
                Text("星级").frame(width: 35, alignment: .leading)
                RallyStarRating(rating: rally.starRating) { setRating($0) }
                clearButton("清除星级", active: rally.starRating != nil) { setRating(nil) }
            }
            HStack(spacing: 1) {
                Text("颜色").frame(width: 35, alignment: .leading)
                ForEach(RallyLabelColor.allCases, id: \.self) { color in
                    let selected = color == rally.labelColor
                    Button { setColor(color) } label: {
                        Circle().fill(color.swatch)
                            .overlay { Circle().strokeBorder(accent.opacity(0.2)) }
                            .overlay {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8, weight: .bold)).foregroundStyle(accent)
                                }
                            }
                            .frame(width: 15, height: 15)
                            .frame(width: 25, height: 26)
                            .contentShape(Rectangle())
                    }
                    .help(color.rawValue)
                    .accessibilityLabel(color.rawValue)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                clearButton("清除颜色", active: rally.labelColor != nil) { setColor(nil) }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
    }

    private func clearButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 25, height: 26)
                .contentShape(Rectangle())
        }
        .disabled(!active)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct RallyMarkBadge: View {
    let rally: Rally
    var showsColor = true

    var body: some View {
        HStack(spacing: 3) {
            if rally.speed != .normal {
                Text(rally.speed.label).font(.system(size: 10, weight: .bold))
                    .foregroundStyle(accent).fixedSize()
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(gold, in: Capsule())
            }
            if let rating = rally.starRating {
                HStack(spacing: 2) {
                    Text("\(rating)").monospacedDigit()
                    Image(systemName: "star.fill").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 4).padding(.vertical, 2)
                .background(gold, in: Capsule())
            }
            if showsColor, let color = rally.labelColor {
                Circle().fill(color.swatch)
                    .overlay { Circle().strokeBorder(accent.opacity(0.2)) }
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RallyReviewButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var emphasized = false
    var maximumLines = 1
    var guidance = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        configuration.label
            .font(.caption.weight(guidance ? .semibold : .medium))
            .lineLimit(maximumLines)
            .foregroundStyle(guidance ? stepInk : emphasized ? Color.white : accent)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 25)
            .background(guidance ? stepFill : emphasized ? accent : canvas, in: shape)
            .overlay { shape.strokeBorder(guidance ? stepOutline : emphasized ? Color.clear : line) }
            .opacity(!isEnabled ? 0.48 : (configuration.isPressed ? 0.76 : 1))
            .contentShape(shape)
    }
}

private struct RallyReviewCue: View {
    enum Step {
        case boundaries, winner, stroke, reason, confirmReason

        var number: Int {
            switch self {
            case .boundaries: 1
            case .winner: 2
            case .stroke: 3
            case .reason, .confirmReason: 4
            }
        }

        var title: String {
            switch self {
            case .boundaries: "待确认"
            case .winner: "判分"
            case .stroke: "选拍次"
            case .reason: "选原因"
            case .confirmReason: "确认原因"
            }
        }
    }

    let step: Step
    let inline: Bool

    init(_ step: Step, inline: Bool = false) {
        self.step = step
        self.inline = inline
    }

    var body: some View {
        HStack(spacing: 3) {
            Text(String(step.number)).monospacedDigit().frame(width: 12, height: 13)
                .foregroundStyle(.white)
                .background(stepInk, in: RoundedRectangle(cornerRadius: 3))
                .accessibilityHidden(true)
            Text(step.title)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(stepInk)
        .padding(.horizontal, inline ? 0 : 4)
        .frame(minHeight: 21)
        .background(inline ? Color.clear : stepFill, in: RoundedRectangle(cornerRadius: 4))
        .overlay {
            if !inline { RoundedRectangle(cornerRadius: 4).strokeBorder(stepOutline).allowsHitTesting(false) }
        }
        .contentShape(Rectangle())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(step.number) 步，\(step.title)")
    }
}

private struct ServeReceivePlayback: View {
    let sample: ServeLibrarySample
    @State private var player = AVPlayer()
    @State private var ready = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                PlayerSurface(player: player, scoreboard: nil, score: .init(), showControls: false)
                if let failure {
                    Text(failure).font(.callout).padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(canvas)
                }
            }
            .frame(minHeight: 210)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 5) {
                Button("看发接发") { play(until: min(sample.end, sample.start + 6)) }
                    .buttonStyle(RallyReviewButtonStyle(emphasized: true))
                Button("看整球") { play(until: sample.end) }.buttonStyle(RallyReviewButtonStyle())
                Button("暂停") { player.pause() }.buttonStyle(RallyReviewButtonStyle())
            }
            .disabled(!ready)
        }
        .task(id: sample.id) {
            ready = false
            failure = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
            do {
                let info = try await VideoInfo.load(sample.source)
                try Task.checkCancellation()
                let item = AVPlayerItem(url: sample.source)
                if sample.turns != 0 || sample.leveling.degrees != 0 {
                    item.videoComposition = info.geometry.rotated(sample.turns).leveled(sample.leveling).geometry
                        .composition(trackID: info.trackID, crop: .full, duration: info.duration)
                }
                player.replaceCurrentItem(with: item)
                let start = CMTime(seconds: sample.start, preferredTimescale: 600)
                let positioned = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                ready = positioned
                if !positioned { failure = "无法定位到这段录像。" }
            } catch is CancellationError {
            } catch {
                failure = "找不到原录像或无法播放。"
            }
        }
        .onDisappear { player.pause() }
    }

    private func play(until end: Double) {
        guard let item = player.currentItem else { return }
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
        let start = CMTime(seconds: sample.start, preferredTimescale: 600)
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }
}

private struct ServeReceiveForm: View {
    let sample: ServeLibrarySample
    let left: String
    let right: String
    let save: (ServeReceiveNote) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var note = ServeReceiveNote()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("发接发记录").font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 14) {
                ServeReceivePlayback(sample: sample)
                    .frame(width: 444, height: 288)
                Form {
                    Section("发球") {
                        Picker("发球人", selection: $note.server) {
                            Text("沿用回合发球方").tag(nil as MatchSide?)
                            Text(left).tag(Optional(MatchSide.left))
                            Text(right).tag(Optional(MatchSide.right))
                        }
                        choices("旋转", selection: $note.spin)
                        choices("长短", selection: $note.length)
                        choices("落点", selection: $note.placement)
                    }
                    Section("接发球") {
                        choices("接法", selection: $note.response)
                        choices("复盘疑点", selection: $note.check)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 292, height: 306)
            }
            HStack {
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存记录") { finish(note) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .onAppear { note = sample.note ?? ServeReceiveNote() }
    }

    private func choices<T: CaseIterable & RawRepresentable & Hashable>(_ title: String, selection: Binding<T?>) -> some View
        where T.RawValue == String {
        Picker(title, selection: selection) {
            Text("未标注").tag(nil as T?)
            ForEach(Array(T.allCases), id: \.self) { option in
                Text(option.rawValue).tag(Optional(option))
            }
        }
    }

    private func finish(_ value: ServeReceiveNote) {
        dismiss()
        save(value)
    }
}

private struct HighlightLibraryPane: View {
    let model: StudioModel
    let export: ([HighlightLibraryClip]) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var playback = ServeStudyPlayback()
    @State private var entries: [HighlightLibraryClip] = []
    @State private var selected: Set<HighlightLibraryClip.ID> = []
    @State private var previewID: HighlightLibraryClip.ID?
    @State private var search = ""
    @State private var loading = true

    private var visible: [HighlightLibraryClip] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter {
            query.isEmpty || $0.project.localizedStandardContains(query) ||
                $0.clip.source.lastPathComponent.localizedStandardContains(query)
        }
    }

    var body: some View {
        let visible = visible
        let preview = visible.first { $0.id == previewID }
        let selection = entries.filter { selected.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("精彩球库", systemImage: "star.rectangle").font(.title2.bold())
                Spacer()
                Text("按录像时间 · 早到晚").font(.caption).foregroundStyle(steel)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if loading {
                ProgressView("正在读取精彩球…").frame(maxWidth: .infinity, minHeight: 330)
            } else if entries.isEmpty {
                ContentUnavailableView("还没有精彩球", systemImage: "star.rectangle",
                                       description: Text("在任意项目中确认精彩球或给片段标星，原录像可用时会出现在这里。"))
                    .frame(minHeight: 330)
            } else {
                TextField("搜索项目或录像", text: $search).textFieldStyle(.roundedBorder)
                HStack(alignment: .top, spacing: 12) {
                    if visible.isEmpty {
                        ContentUnavailableView("没有匹配的片段", systemImage: "magnifyingglass")
                            .frame(width: 320, height: 312)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 5) {
                                ForEach(visible) { entry in row(entry) }
                            }
                        }.frame(width: 320, height: 312)
                    }
                    previewPane(preview)
                }
                Divider()
                HStack {
                    Text("已选 \(selection.count) 段 · " + formatTime(selection.reduce(0) { $0 + $1.clip.outputDuration }))
                        .font(.caption.monospacedDigit()).foregroundStyle(steel)
                    if !selection.isEmpty { Button("清空勾选") { selected.removeAll() }.controlSize(.small) }
                    Spacer()
                    Button { export(selection) } label: {
                        Label("导出集锦…", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.borderedProminent).disabled(selection.isEmpty)
                }
            }
        }
        .padding(18).frame(width: 760)
        .foregroundStyle(accent).tint(accent)
        .task {
            entries = await model.highlightLibrary()
            previewID = entries.first?.id
            loading = false
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            if let previewID, ids.contains(previewID) { return }
            previewID = ids.first
        }
        .task(id: previewID) { await playback.prepare(preview.map { [$0.clip] } ?? []) }
        .onDisappear { playback.pause() }
    }

    private func row(_ entry: HighlightLibraryClip) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: { checked in
                if checked { selected.insert(entry.id) } else { selected.remove(entry.id) }
            })) {
                Text("勾选 " + entry.project + " " + formatTime(entry.clip.range.start))
            }.labelsHidden().toggleStyle(.checkbox)
            Button { previewID = entry.id } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.project).font(.callout.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        if let date = entry.recordedAt { Text(date, style: .date) }
                        Text(formatTime(entry.clip.range.start)).monospacedDigit()
                        Text(entry.mark)
                    }.font(.caption2).foregroundStyle(steel).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityAddTraits(previewID == entry.id ? .isSelected : [])
        }
        .padding(8)
        .background(previewID == entry.id ? gold.opacity(0.44) : canvas, in: RoundedRectangle(cornerRadius: 7))
    }

    private func previewPane(_ entry: HighlightLibraryClip?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.black
                if let entry, let player = playback.players[entry.clip.id] {
                    PlayerSurface(player: player, scoreboard: nil, score: .init(), showControls: false)
                } else if let failure = playback.failure {
                    Text(failure).foregroundStyle(.white).padding()
                }
            }.frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 8))
            if let entry {
                Text(entry.project).font(.callout.bold()).lineLimit(1)
                HStack {
                    Button {
                        if playback.isPlaying { playback.pause() }
                        else { playback.play(speed: Float(entry.clip.clipSpeed.rawValue)) }
                    } label: {
                        Label(playback.isPlaying ? "暂停" : "播放片段", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent)
                    Slider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
                           in: 0...max(0.001, entry.clip.range.duration))
                        .accessibilityLabel("片段播放位置")
                    Text(formatTime(entry.clip.range.duration)).font(.caption.monospacedDigit())
                }.disabled(playback.players[entry.clip.id] == nil)
            }
        }.frame(maxWidth: .infinity)
    }
}

private struct ServeLibraryPane: View {
    let samples: [ServeLibrarySample]
    let groups: [ServeReviewGroup]
    @Environment(\.dismiss) private var dismiss
    @State private var server: String?
    @State private var spin: ServeReceiveNote.Spin?
    @State private var popupOnly = false
    @State private var selected: UUID?
    @State private var group: UUID?

    var body: some View {
        let groupIDs = groups.first { $0.id == group }.map { Set($0.rallies) }
        let visible = samples.filter {
            (groupIDs?.contains($0.id) ?? true) &&
                (server == nil || $0.server == server) && (spin == nil || $0.note?.spin == spin) &&
                (!popupOnly || $0.popupLoss)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("发球库").font(.title3.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 10) {
                if !groups.isEmpty {
                    Picker("复盘组", selection: $group) {
                        Text("全部").tag(nil as UUID?)
                        ForEach(groups) { item in
                            Text(item.title).tag(Optional(item.id))
                        }
                    }.frame(maxWidth: 240)
                }
                Picker("发球人", selection: $server) {
                    Text("全部").tag(nil as String?)
                    ForEach(Array(Set(samples.map(\.server))).sorted(), id: \.self) { name in
                        Text(name).tag(Optional(name))
                    }
                }.fixedSize()
                Picker("旋转", selection: $spin) {
                    Text("全部").tag(nil as ServeReceiveNote.Spin?)
                    ForEach(ServeReceiveNote.Spin.allCases, id: \.self) { choice in
                        Text(choice.rawValue).tag(Optional(choice))
                    }
                }.fixedSize()
                Toggle("接发冒高", isOn: $popupOnly)
                Spacer()
                Text("\(visible.count) 段").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                List(visible, selection: $selected) { sample in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sample.server + " → " + sample.receiver).font(.callout.weight(.semibold))
                        let details = sample.note?.serveDescription ?? ""
                        Text(details.isEmpty ? sample.project : details + " · " + sample.project)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }.tag(sample.id)
                }
                .frame(width: 254)
                if let sample = visible.first(where: { $0.id == selected }) {
                    VStack(alignment: .leading, spacing: 6) {
                        ServeReceivePlayback(sample: sample).id(sample.id)
                        Text(sample.project + " · 原片 " + formatTime(sample.start) + " · " + sample.serverSource)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if sample.popupLoss || sample.note?.response != nil || sample.note?.check != nil {
                            Text([sample.popupLoss ? "接发冒高被抢攻" : nil,
                                  sample.note?.response?.rawValue, sample.note?.check?.rawValue]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.callout.weight(.medium)).foregroundStyle(accent)
                        }
                    }
                } else {
                    ContentUnavailableView(samples.isEmpty ? "还没有可用的发球样本" : "没有符合筛选条件的样本",
                                           systemImage: "tray",
                                           description: samples.isEmpty ? Text("确认回合后，可以在「发接发记录」里标注。") : nil)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 330)
        }
        .padding(16)
        .frame(width: 786)
        .onChange(of: visible.map(\.id), initial: true) { _, ids in
            if let selected, ids.contains(selected) { return }
            selected = ids.first
        }
    }
}

private struct ServeStudyPane: View {
    let title: String
    let board: Scoreboard
    let clips: [ServeStudyClip]
    let save: (ServeStudySettings) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var settings: ServeStudySettings
    @State private var server: MatchSide?
    @State private var editing: ServeStudyClip?
    @StateObject private var playback = ServeStudyPlayback()

    init(title: String, board: Scoreboard, clips: [ServeStudyClip], settings: ServeStudySettings,
         save: @escaping (ServeStudySettings) -> Void) {
        self.title = title
        self.board = board
        self.clips = clips
        self.save = save
        let ids = Set(clips.map(\.id))
        var initial = settings
        initial.selected = Array(settings.selected.filter(ids.contains).prefix(ServeStudySettings.maxClips))
        if !ServeStudySettings.speeds.contains(initial.speed) { initial.speed = 1 }
        _settings = State(initialValue: initial)
    }

    private var selected: [ServeStudyClip] {
        clips.filter { settings.selected.contains($0.id) }
    }

    var body: some View {
        let selected = selected
        let drafts = selected.map { $0.draft(settings.windows[$0.id]) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发接发对比").font(.title2.bold()).foregroundStyle(accent)
                    Text(title).font(.caption).foregroundStyle(steel).lineLimit(1)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 14) {
                sampleList
                if selected.isEmpty {
                    ContentUnavailableView("选择要对比的回合", systemImage: "rectangle.on.rectangle",
                                           description: Text("最多选 \(ServeStudySettings.maxClips) 个，可一起播放。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        transport
                        if let failure = playback.failure { Text(failure).font(.caption).foregroundStyle(stepInk) }
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                                     count: selected.count == 1 ? 1 : 2), spacing: 9) {
                                ForEach(selected) { clip in playerCard(clip, height: selected.count > 2 ? 153 : 275) }
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 850, height: 570)
        .task(id: drafts) { await playback.prepare(drafts) }
        .sheet(item: $editing) { clip in
            ClipRangeCropSheet(clip: clip.draft(settings.windows[clip.id]), limits: clip.span, purpose: .serveStudy) { draft in
                settings.windows[clip.id] = ServeStudyWindow(range: draft.range, crop: draft.crop)
            }
        }
        .onChange(of: settings, initial: true) { _, study in save(study) }
        .onDisappear { playback.pause() }
    }

    private var sampleList: some View {
        let visible = clips.filter { server == nil || $0.sample.serverSide == server }
        return VStack(alignment: .leading, spacing: 7) {
            Picker("发球人", selection: $server) {
                Text("全部").tag(nil as MatchSide?)
                Text(board.leftName).tag(Optional(MatchSide.left))
                Text(board.rightName).tag(Optional(MatchSide.right))
            }
            HStack {
                Text("已选 \(settings.selected.count)/\(ServeStudySettings.maxClips)")
                    .font(.caption.monospacedDigit()).foregroundStyle(steel)
                Spacer()
                Button("清空") { settings.selected = [] }.disabled(settings.selected.isEmpty)
            }
            .controlSize(.small)
            if visible.isEmpty {
                Text("没有符合条件的回合").font(.caption).foregroundStyle(steel)
            } else {
                List(visible) { clip in
                    let chosen = settings.selected.contains(clip.id)
                    Button {
                        if settings.selected.contains(clip.id) { settings.selected.removeAll { $0 == clip.id } }
                        else if settings.selected.count < ServeStudySettings.maxClips { settings.selected.append(clip.id) }
                    } label: {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: chosen ? "checkmark.square.fill" : "square").foregroundStyle(accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(clipTitle(clip)).font(.caption.weight(.semibold))
                                Text(serverTitle(clip) + " · " + formatTime(clip.navigationStart))
                                    .font(.caption2).foregroundStyle(steel).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .disabled(!chosen && settings.selected.count >= ServeStudySettings.maxClips)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 207, alignment: .topLeading)
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button {
                if playback.isPlaying { playback.pause() }
                else { playback.play(speed: settings.speed) }
            } label: {
                Label(playback.isPlaying ? "暂停" : "同步播放", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            Picker("倍速", selection: $settings.speed) {
                ForEach(ServeStudySettings.speeds, id: \.self) { speed in
                    Text("\(speed, specifier: "%g")×").tag(speed)
                }
            }
            .fixedSize()
            .onChange(of: settings.speed) {
                if playback.isPlaying { playback.play(speed: settings.speed) }
            }
            Slider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
                   in: 0...max(0.001, playback.duration))
                .accessibilityLabel("同步播放位置")
            Text(formatTime(playback.position) + " / " + formatTime(playback.duration))
                .font(.caption2.monospacedDigit()).foregroundStyle(steel).fixedSize()
        }
        .controlSize(.small)
        .disabled(playback.players.isEmpty)
    }

    private func playerCard(_ clip: ServeStudyClip, height: CGFloat) -> some View {
        let draft = clip.draft(settings.windows[clip.id])
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(clipTitle(clip)).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    playback.pause()
                    editing = clip
                } label: {
                    Label("范围", systemImage: "crop")
                }
                .controlSize(.small)
                .help("调整这段对比的时间和画面")
            }
            ZStack {
                Color.black
                if let player = playback.players[clip.id] {
                    PlayerSurface(player: player, scoreboard: nil, score: MatchScore(), showControls: false)
                } else if playback.failure == nil {
                    ProgressView().controlSize(.small).tint(.white)
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 3) {
                Text(serverTitle(clip)).lineLimit(1)
                if clip.sample.serverSide != nil { Text("→ " + clip.sample.receiver + "接发").lineLimit(1) }
                Spacer(minLength: 1)
                Text("\(draft.range.duration, specifier: "%.1f") 秒").monospacedDigit().fixedSize()
            }
            .font(.caption2).foregroundStyle(steel)
            .help(clip.sample.serverSource)
            if let note = clip.sample.note {
                let details = [note.serveDescription, note.response?.rawValue ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details).font(.caption2).foregroundStyle(accent).lineLimit(1).help(details)
                }
            }
        }
        .padding(6)
        .background(canvas, in: RoundedRectangle(cornerRadius: 7))
    }

    private func clipTitle(_ clip: ServeStudyClip) -> String { "第\(clip.game)局 · 第\(clip.number)球" }
    private func serverTitle(_ clip: ServeStudyClip) -> String {
        clip.sample.serverSide == nil ? "发球方待定" : clip.sample.server + "发球"
    }
}

@MainActor
private final class MontagePlayback: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var time = 0.0
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var failure: String?
    private var current: ClipCropDraft?
    private var offset = 0.0
    private var previewEdge: (id: UUID, changedStart: Bool)?
    private var trimPreview = false
    private var seekID = 0
    private var seeking = false
    private var rate: Float { Float(current?.clipSpeed.rawValue ?? 1) }

    func stop() {
        playing = false
        player.pause()
    }

    func close() {
        stop()
        seekID += 1
        player.replaceCurrentItem(with: nil)
        current = nil
        previewEdge = nil
    }

    func startNext() { playing = true }

    func restart() {
        guard let current, !loading, failure == nil else { return }
        trimPreview = false
        seek(current.range.start, play: true)
    }

    func toggle() {
        guard let clip = current, !loading, failure == nil else { return }
        trimPreview = false
        if playing { stop(); return }
        previewEdge = nil
        if time < clip.range.start || time >= clip.range.end - 0.03 {
            seek(clip.range.start, play: true)
        } else {
            playing = true
            player.currentItem?.forwardPlaybackEndTime = stamp(clip.range.end)
            player.rate = rate
        }
    }

    func scrub(_ target: Double) {
        guard !loading else { return }
        seek(target, play: false)
    }

    func reviewTrim(_ clip: ClipCropDraft, changedStart: Bool) {
        previewEdge = (clip.id, changedStart)
    }

    private func stamp(_ source: Double) -> CMTime {
        CMTime(seconds: source - offset, preferredTimescale: 60_000)
    }

    private func seek(_ source: Double, play: Bool) {
        guard let clip = current else { return }
        player.pause()
        playing = play
        time = source
        seeking = true
        seekID += 1
        let token = seekID
        player.currentItem?.forwardPlaybackEndTime = play ? stamp(clip.range.end) : .invalid
        player.seek(to: stamp(source), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] ready in
            Task { @MainActor in
                guard let self, token == self.seekID else { return }
                self.seeking = false
                if ready && self.playing { self.player.rate = self.rate }
            }
        }
    }

    // The sheet owns this player. No seek or trim is sent to the review workspace.
    func show(_ clip: ClipCropDraft, finished: @escaping () -> Void) async {
        let edge = previewEdge?.id == clip.id ? previewEdge?.changedStart : nil
        previewEdge = nil
        trimPreview = edge != nil
        let resume = playing || trimPreview
        let start = edge == false ? max(clip.range.start, clip.range.end - 2) : clip.range.start
        seekID += 1
        seeking = false
        player.pause()
        current = clip
        playing = resume
        loading = true
        failure = nil
        time = start
        var proxy: URL?
        defer { if let proxy { try? FileManager.default.removeItem(at: proxy) } }
        do {
            let info = try await VideoInfo.load(clip.source)
            try Task.checkCancellation()
            for retry in [false, true] {
                let item: AVPlayerItem
                if retry {
                    loading = true
                    let bounds = clip.exportLimits ?? clip.range
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                    proxy = url
                    var board = Scoreboard()
                    board.enabled = false
                    board.rotationQuarterTurns = clip.turns
                    board.levelingDegrees = clip.leveling.degrees
                    let part = Rally(start: bounds.start, end: bounds.end, score: 0, impulseCount: 0)
                    try await ClipExporter.export([part], source: clip.source, to: url, scoreboard: board,
                                                  crop: clip.crop, retryingDecode: true) { _ in }
                    try Task.checkCancellation()
                    offset = bounds.start
                    item = AVPlayerItem(url: url)
                } else {
                    offset = 0
                    item = AVPlayerItem(url: clip.source)
                    item.videoComposition = info.geometry.rotated(clip.turns).leveled(clip.leveling).geometry
                        .composition(trackID: info.trackID, crop: clip.crop, duration: info.duration)
                }
                player.replaceCurrentItem(with: item)
                item.forwardPlaybackEndTime = stamp(clip.range.end)
                let ready = await player.seek(to: stamp(start), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                guard ready, item.status != .failed else { continue }
                loading = false
                if playing { player.rate = rate }
                while item.status != .failed {
                    try await Task.sleep(for: .milliseconds(50))
                    guard !seeking, playing else { continue }
                    let now = player.currentTime().seconds + offset
                    guard now.isFinite else { continue }
                    time = now
                    if now >= clip.range.end - 0.002 || (player.rate == 0 && now >= clip.range.end - 0.08) {
                        time = clip.range.end
                        player.pause()
                        playing = false
                        if !trimPreview { finished() }
                        trimPreview = false
                        continue
                    }
                    if player.timeControlStatus == .paused && item.status == .readyToPlay { break }
                }
            }
            throw MediaError.cannotTrackVideo
        } catch {
            guard !Task.isCancelled else { return }
            stop()
            loading = false
            failure = "此段无法预览，请核对原片或切换回合"
        }
    }
}

// Keep thumbnail decoding bounded even when scrolling through a long project.
// The sheet represents a single source with a fixed orientation.
@MainActor
private final class MontageFrames {
    private let cache = NSCache<NSNumber, CGImage>()
    private var reading = 0

    init() { cache.countLimit = 240 }

    func frame(_ clip: ClipCropDraft, at time: Double) async -> CGImage? {
        let key = NSNumber(value: Int((time * 600).rounded()))
        if let hit = cache.object(forKey: key) { return hit }
        while reading >= 2 && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(45))
        }
        guard !Task.isCancelled else { return nil }
        if let hit = cache.object(forKey: key) { return hit }
        reading += 1
        defer { reading -= 1 }
        let image = try? await SourceScoreReader.preview(clip.source, turns: clip.turns, at: time,
                                                        maximumSize: CGSize(width: 256, height: 180), leveling: clip.leveling)
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

private struct MontageStill: View {
    let clip: ClipCropDraft
    let frames: MontageFrames
    let time: Double
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                accent.opacity(0.88)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    Image(systemName: "film").foregroundStyle(.white.opacity(0.6))
                }
            }.clipped()
        }
        .accessibilityHidden(true)
        .task(id: time) {
            image = nil
            let frame = await frames.frame(clip, at: time)
            guard !Task.isCancelled, let frame else { return }
            let rect = clip.crop.rect
            let box = CGRect(x: rect.minX * CGFloat(frame.width), y: rect.minY * CGFloat(frame.height),
                             width: rect.width * CGFloat(frame.width), height: rect.height * CGFloat(frame.height))
            image = frame.cropping(to: box.integral) ?? frame
        }
    }
}

private struct MontageStrip: View {
    let clip: ClipCropDraft
    let frames: MontageFrames
    let range: AnalysisRange
    let count: Int

    var body: some View {
        HStack(spacing: 1) {
            ForEach(0..<count, id: \.self) { index in
                let fraction = (Double(index) + 0.5) / Double(count)
                MontageStill(clip: clip, frames: frames, time: range.start + fraction * range.duration)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct MontageViewer: View {
    @ObservedObject var playback: MontagePlayback
    let clip: ClipCropDraft
    let board: Scoreboard
    let rallies: [Rally]
    let position: Int
    let count: Int
    let precise: Bool
    let move: (Int) -> Void
    let finished: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                PlayerSurface(player: playback.player, scoreboard: board.enabled ? board : nil,
                              score: board.displayScore(at: playback.time), sourceTime: playback.time,
                              rallies: rallies, showControls: false)
                    .allowsHitTesting(false)
                if playback.loading { ProgressView().controlSize(.small).colorScheme(.dark) }
                if let error = playback.failure {
                    Text(error).foregroundStyle(.white).padding(8).background(.black.opacity(0.8))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle()).onTapGesture { playback.toggle() }
            let elapsed = max(0, min(clip.range.duration, playback.time - clip.range.start))
            HStack(spacing: 18) {
                Button { move(-1) } label: { Image(systemName: "backward.end.fill") }
                    .disabled(position == 0).help("上一段 ↑")
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34))
                }
                .disabled(playback.loading || playback.failure != nil)
                .help(precise ? "播放或暂停本段 · 空格" : "从当前位置连播或暂停 · 空格")
                Button { move(1) } label: { Image(systemName: "forward.end.fill") }
                    .disabled(position + 1 == count).help("下一段 ↓")
            }
            .font(.title3).buttonStyle(.plain)
            .frame(maxWidth: .infinity).frame(height: 49)
            .overlay(alignment: .leading) {
                Text("第 \(position + 1) / \(count) 段").fontWeight(.semibold)
            }
            .overlay(alignment: .trailing) {
                Text(String(format: "%.1f / %.1f 秒   %@", elapsed / clip.clipSpeed.rawValue,
                            clip.outputDuration, clip.clipSpeed.label))
            }
            .monospacedDigit()
        }
        .foregroundStyle(precise ? Color.white : accent)
        .task(id: clip) { await playback.show(clip, finished: finished) }
    }
}

private struct MontageFilmCell: View {
    let clip: ClipCropDraft
    let title: String
    let frames: MontageFrames
    let selected: Bool
    let zoom: Double
    let playback: MontagePlayback
    let select: () -> Void
    let edit: () -> Void

    var body: some View {
        let width = min(650, max(134, clip.outputDuration * zoom))
        VStack(spacing: 0) {
            MontageStrip(clip: clip, frames: frames, range: clip.range, count: max(2, Int(width / 78)))
                .frame(height: 50)
            HStack(spacing: 3) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Text(String(format: "%.1f 秒", clip.outputDuration))
            }.font(.caption.weight(.semibold)).padding(.horizontal, 8).frame(height: 24)
        }
        .frame(width: width)
        .background(selected ? gold : Color(red: 0.85, green: 0.89, blue: 0.94))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 7).strokeBorder(gold, lineWidth: 3)
                MontageNeedle(playback: playback, clip: clip)
            }
        }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { value in
            switch value {
            case .first: edit()
            case .second(let tap):
                if selected {
                    playback.scrub(clip.range.start + min(1, max(0, tap.location.x / width)) * clip.range.duration)
                } else { select() }
            }
        })
        .help("点选片段 · 再点画面定位 · 双击精剪")
        .accessibilityElement(children: .combine)
        .accessibilityAction { select() }
    }
}

private struct MontageNeedle: View {
    @ObservedObject var playback: MontagePlayback
    let clip: ClipCropDraft
    var body: some View {
        GeometryReader { geo in
            let ratio = min(1, max(0, (playback.time - clip.range.start) / clip.range.duration))
            Rectangle().fill(studioBlue).frame(width: 3, height: 53)
                .overlay(alignment: .top) { Circle().fill(studioBlue).frame(width: 10, height: 10) }
                .position(x: geo.size.width * ratio, y: 24)
        }.allowsHitTesting(false)
    }
}

private struct MontageTrim: View {
    @ObservedObject var playback: MontagePlayback
    let clip: ClipCropDraft
    let frames: MontageFrames
    let precise: Bool
    let commit: (AnalysisRange) -> Void

    var body: some View {
        let bounds = clip.exportLimits ?? clip.range
        TrimTimeline(range: clip.range, visible: bounds, position: playback.time, nearby: [],
                     canEdit: !playback.loading, minimumLength: AnalysisRange.minimumLength,
                     trackHeight: precise ? 69 : 44, film: clip, frames: frames,
                     seek: { playback.scrub(min(bounds.end - 0.001, max(bounds.start, $0))) }) { range in
            guard range != clip.range else { return }
            playback.reviewTrim(clip, changedStart: range.start != clip.range.start)
            commit(range)
        }
        .id(clip.id)
    }
}

private struct MontageSplitButton: View {
    @ObservedObject var playback: MontagePlayback
    let clip: ClipCropDraft
    let split: (Double) -> Void
    var body: some View {
        Button { split(playback.time) } label: { Label("拆分", systemImage: "scissors") }
            .disabled(playback.loading || playback.time - clip.range.start < AnalysisRange.minimumLength ||
                      clip.range.end - playback.time < AnalysisRange.minimumLength)
            .help("在播放线处拆成两段，只改剪辑池")
    }
}

private struct TechniqueMontagePane: View {
    private enum Mode { case order, add, trim, speed }
    private struct Snapshot {
        let items: [TechniqueMontageItem]
        let selection: UUID?
    }
    let candidates: [TechniqueMontageCandidate]
    let board: Scoreboard
    let rallies: [Rally]
    let save: ([TechniqueMontageItem]) -> Void
    let export: ([TechniqueMontageItem]) -> Void
    private let byID: [UUID: TechniqueMontageCandidate]
    private let size: CGSize
    @Environment(\.dismiss) private var dismiss
    @State private var items: [TechniqueMontageItem]
    @State private var won: Bool?
    @State private var stroke: ReviewStroke?
    @State private var reason: String?
    @State private var selected: UUID?
    @State private var playback = MontagePlayback()
    @State private var frames = MontageFrames()
    @State private var mode: Mode
    @State private var zoom = 36.0
    @State private var stopAfter: UUID?
    @State private var undoStack: [Snapshot] = []
    @State private var redoStack: [Snapshot] = []

    init(candidates: [TechniqueMontageCandidate], items: [TechniqueMontageItem],
         board: Scoreboard, rallies: [Rally], save: @escaping ([TechniqueMontageItem]) -> Void, export: @escaping ([TechniqueMontageItem]) -> Void) {
        self.board = board
        self.rallies = rallies
        self.candidates = candidates
        self.byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        self.save = save
        self.export = export
        _items = State(initialValue: items)
        _selected = State(initialValue: items.first?.id)
        _mode = State(initialValue: items.isEmpty ? .add : .order)
        let available = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1280, height: 820)
        size = CGSize(width: max(920, min(1360, available.width - 72)), height: max(560, min(840, available.height - 98)))
    }

    private var index: Int? { items.firstIndex { $0.id == selected } }
    private var precise: Bool { mode == .trim }
    private var matches: [TechniqueMontageCandidate] {
        candidates.filter { (won == nil || $0.won == won) && (stroke == nil || $0.technique?.stroke == stroke) }
    }
    private func draft(_ item: TechniqueMontageItem) -> ClipCropDraft? {
        byID[item.originalID]?.draft(for: item)
    }
    private var total: Double { items.reduce(0.0) { $0 + (draft($1)?.outputDuration ?? 0) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                if let i = index, let clip = draft(items[i]) {
                    MontageViewer(playback: playback, clip: clip, board: board, rallies: rallies,
                                  position: i, count: items.count, precise: precise, move: step,
                                  finished: { advance(after: clip.id) })
                        .padding(.horizontal, 16).padding(.top, 12)
                } else {
                    ContentUnavailableView(items.isEmpty ? "从右侧添加回合" : "请选择可用片段", systemImage: "film")
                        .onAppear { playback.close() }
                }
                if !precise {
                    Divider()
                    inspector
                        .padding(.horizontal, 12)
                        .frame(width: min(405, max(335, size.width * 0.32)), alignment: .topLeading)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            if let i = index, let clip = draft(items[i]), let candidate = byID[items[i].originalID] {
                dock(i, clip, candidate)
            } else if !items.isEmpty {
                Button("移出不可用片段") { if let i = index { remove(i) } }.padding()
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(precise ? Color.white : accent)
        .background(precise ? Color(red: 0.048, green: 0.083, blue: 0.14) : Color.white)
        .environment(\.colorScheme, precise ? .dark : .light)
        .background(StudioKeyboard { key, modifiers in
            guard modifiers.isEmpty, !items.isEmpty else { return false }
            switch key {
            case 125: step(1)
            case 126: step(-1)
            case 49: playback.toggle()
            default: return false
            }
            return true
        })
        .onChange(of: items) { save(items) }
        .onDisappear { playback.close() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Label("剪辑池", systemImage: "film.stack.fill").font(.title2.bold())
            Text("\(items.count) 段  ·  \(formatTime((total * 10).rounded() / 10))")
                .monospacedDigit().foregroundStyle(.secondary)
            Divider().frame(height: 18)
            Button { restore(undo: true) } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(undoStack.isEmpty).help("撤销剪辑池修改")
            Button { restore(undo: false) } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(redoStack.isEmpty).help("重做")
            Spacer()
            if size.width > 1090 { Text("↑ ↓ 切段 · 空格播放 · 只改成片").font(.callout).foregroundStyle(.secondary) }
            Button { mode = mode == .add && !items.isEmpty ? .order : .add } label: {
                Label(mode == .add && !items.isEmpty ? "成片顺序" : "添加回合",
                      systemImage: mode == .add && !items.isEmpty ? "list.bullet" : "plus")
            }
            Button {
                playback.close()
                export(items)
            } label: {
                Label("导出成片", systemImage: "square.and.arrow.up")
                    .foregroundStyle(precise ? accent : Color.white)
                    .padding(.horizontal, 14).frame(height: 33)
                    .background(precise ? gold : accent, in: RoundedRectangle(cornerRadius: 8))
            }.disabled(items.isEmpty || items.contains { byID[$0.originalID] == nil })
            Button { dismiss() } label: { Image(systemName: "xmark").padding(5) }
                .keyboardShortcut(.cancelAction).help("关闭剪辑池")
        }
        .buttonStyle(.plain).fontWeight(.semibold)
        .frame(height: 56).padding(.horizontal, 18)
    }

    @ViewBuilder private var inspector: some View {
        if mode == .add {
            candidateList.padding(.vertical, 12)
        } else if mode == .speed, let i = index, let clip = draft(items[i]) {
            speedPanel(i, clip)
        } else {
            montageList
        }
    }

    private func speedPanel(_ i: Int, _ clip: ClipCropDraft) -> some View {
        let item = items[i]
        let paired = i > 0 && items[i-1].originalID == item.originalID
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("片段速度").font(.headline)
                Spacer()
                Button { mode = .order } label: { Label("返回列表", systemImage: "list.bullet") }
            }
            Divider()
            HStack {
                Text(title(item)).fontWeight(.semibold)
                Spacer()
                Text(item.sourceID == nil ? "仅此片段" : "仅此副本").foregroundStyle(steel)
            }
            HStack(spacing: 3) {
                ForEach(ClipSpeed.allCases, id: \.self) { speed in
                    Button {
                        guard clip.clipSpeed != speed else { return }
                        var changed = item
                        changed.speed = speed
                        replace(changed)
                    } label: {
                        Text(speed.label).font(.callout.weight(.semibold)).minimumScaleFactor(0.85).lineLimit(1)
                            .frame(maxWidth: .infinity).frame(height: 37)
                            .foregroundStyle(clip.clipSpeed == speed ? Color.white : accent)
                            .background(clip.clipSpeed == speed ? accent : canvas, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            HStack {
                duration("选段时长", clip.range.duration)
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(steel)
                Spacer()
                duration("成片时长", clip.outputDuration)
            }.padding(14).background(canvas, in: RoundedRectangle(cornerRadius: 10))
            Button { preview(from: paired ? i - 1 : i, through: i) } label: {
                Label(paired ? "前段 + 副本连看" : "预览本段", systemImage: "play.fill")
                    .frame(maxWidth: .infinity).frame(height: 38)
                    .foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .buttonStyle(.plain).padding(.top, 16)
    }

    private func duration(_ label: String, _ seconds: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).foregroundStyle(steel)
            Text(String(format: "%.1f 秒", seconds)).font(.title2.bold().monospacedDigit())
        }
    }

    private func dock(_ i: Int, _ clip: ClipCropDraft, _ candidate: TechniqueMontageCandidate) -> some View {
        let item = items[i]
        return VStack(spacing: 7) {
            HStack(spacing: 17) {
                if precise {
                    Text(title(item)).bold()
                    Text(String(format: "保留 %.2f 秒", clip.range.duration)).monospacedDigit().foregroundStyle(gold)
                    Spacer()
                    Button("还原剪点") { reset(item) }.disabled(item.range == nil)
                    Button { preview(from: i, through: i) } label: { Label("预览本段", systemImage: "play.fill") }
                    Button("完成精剪") { mode = .order }
                        .padding(.horizontal, 12).frame(height: 32).background(gold, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(accent)
                } else {
                    Button { duplicate(i, replay: false) } label: { Label("复制片段", systemImage: "plus.square.on.square") }
                    Button { duplicate(i, replay: true) } label: {
                        Label("一键慢放回看", systemImage: "gobackward")
                            .padding(.horizontal, 12).frame(height: 32).background(gold, in: RoundedRectangle(cornerRadius: 8))
                    }.help("在本段后插入末尾 3 秒的半速副本，短片取整段")
                    Button { mode = .trim } label: { Label("精剪", systemImage: "slider.horizontal.3") }
                    MontageSplitButton(playback: playback, clip: clip) { split(i, at: $0) }
                    Button { mode = mode == .speed ? .order : .speed } label: {
                        Label(clip.clipSpeed == .normal ? "变速" : clip.clipSpeed.label, systemImage: "speedometer")
                            .foregroundStyle(mode == .speed ? studioBlue : accent)
                    }
                    Button { remove(i) } label: { Image(systemName: "trash") }.help("从剪辑池移出")
                    Spacer()
                    if size.width > 1080 { Text("双击胶片精剪").font(.caption).foregroundStyle(steel) }
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: $zoom, in: 18...78).frame(width: 94).controlSize(.small)
                    Image(systemName: "plus.magnifyingglass")
                }
            }
            .buttonStyle(.plain).fontWeight(.semibold).frame(height: 38)
            if !precise { filmstrip }
            MontageTrim(playback: playback, clip: clip, frames: frames, precise: precise) { range in
                var changed = item
                changed.range = range == candidate.draft.range ? nil : range
                replace(changed)
            }
        }
        .padding(.horizontal, 17).padding(.vertical, 9)
        .background(precise ? accent : canvas)
    }

    private var filmstrip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(items) { item in
                        if let clip = draft(item) {
                            MontageFilmCell(clip: clip, title: item.sourceID != nil ? "副本 · " + clip.clipSpeed.label : title(item),
                                            frames: frames, selected: selected == item.id, zoom: zoom, playback: playback,
                                            select: { select(item.id) }, edit: { select(item.id); mode = .trim })
                                .id(item.id)
                        }
                    }
                }
                .padding(.vertical, 4)
            }.frame(height: 84)
            .onAppear { if let selected { reader.scrollTo(selected, anchor: .center) } }
            .onChange(of: selected) { if let selected { reader.scrollTo(selected, anchor: .center) } }
            .onChange(of: zoom) { if let selected { reader.scrollTo(selected, anchor: .center) } }
            .onChange(of: items) { if let selected { reader.scrollTo(selected) } }
        }
    }

    private var candidateList: some View {
        let reasons = Set(matches.compactMap { $0.technique?.mainScenario }).sorted()
        let visible = matches.filter { reason == nil || $0.technique?.mainScenario == reason }
        let included = Set(items.map(\.originalID))
        let available = visible.filter { !included.contains($0.id) }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("得失分", selection: $won) {
                Text("全部").tag(nil as Bool?)
                Text("得分").tag(Optional(true))
                Text("失分").tag(Optional(false))
            }
            .labelsHidden().pickerStyle(.segmented)
            .onChange(of: won) { stroke = nil; reason = nil }
            HStack(spacing: 5) {
                Picker("拍次", selection: $stroke) {
                    Text("全部").tag(nil as ReviewStroke?)
                    ForEach(ReviewStroke.stages(won: won ?? true), id: \.self) { stage in
                        Text(stage.pickerTitle).tag(Optional(stage))
                    }
                }
                .onChange(of: stroke) { reason = nil }
                Picker("原因", selection: $reason) {
                    Text("全部").tag(nil as String?)
                    ForEach(reasons, id: \.self) { scene in
                        Text(ReviewStroke.sceneLabel(scene)).tag(Optional(scene))
                    }
                }
            }
            .controlSize(.small)
            HStack {
                Text("\(visible.count) 段").font(.caption).foregroundStyle(steel)
                Spacer()
                Button("加入筛选结果") { add(available.map(\.id)) }
                    .disabled(available.isEmpty)
            }
            .controlSize(.small)
            if visible.isEmpty {
                ContentUnavailableView(candidates.isEmpty ? "还没有可用回合" : "没有符合条件的回合",
                                       systemImage: "film", description: candidates.isEmpty ? Text("请先确认回合剪点。") : nil)
            } else {
                List(visible) { candidate in
                    HStack {
                        candidateLabel(candidate)
                        Spacer(minLength: 2)
                        Button { add([candidate.id]) } label: {
                            Image(systemName: included.contains(candidate.id) ? "checkmark" : "plus.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(included.contains(candidate.id))
                        .accessibilityLabel(included.contains(candidate.id) ? "已加入" : "加入成片")
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func candidateLabel(_ candidate: TechniqueMontageCandidate) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let result = candidate.won.map { $0 ? "得分" : "失分" } ?? "未记分"
            let reason = candidate.technique.flatMap { $0.reasonLabel ?? $0.stroke.pickerTitle }
            Text([result, reason].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.weight(.semibold)).lineLimit(1)
            Text("第\(candidate.game)局 · 第\(candidate.number)球")
                .font(.caption2).foregroundStyle(steel).lineLimit(1)
        }
    }

    private var montageList: some View {
        VStack(spacing: 5) {
            HStack(spacing: 12) {
                Label("成片顺序", systemImage: "list.bullet").font(.headline)
                Spacer()
                Text("拖动排序").foregroundStyle(steel).font(.caption)
                Button { moveSelected(-1) } label: { Image(systemName: "arrow.up") }
                    .disabled(index == nil || index == 0).help("上移选中片段")
                Button { moveSelected(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(index == nil || index == items.count - 1).help("下移选中片段")
            }.buttonStyle(.plain).frame(height: 42)
            ScrollViewReader { reader in
                List(selection: Binding<UUID?>(get: { selected }, set: { id in
                    if let id, id != selected { select(id) }
                })) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        if let clip = draft(item) {
                            row(item, clip, i).tag(item.id).id(item.id)
                        } else {
                            HStack {
                                Text("第 \(i + 1) 段不可用")
                                Spacer()
                                Button("移出") { remove(i) }.buttonStyle(.borderless)
                            }.tag(item.id)
                        }
                    }
                    .onMove { offsets, destination in
                        var updated = items
                        updated.move(fromOffsets: offsets, toOffset: destination)
                        apply(updated, selection: selected)
                    }
                }
                .listStyle(.plain)
                .onAppear { if let selected { reader.scrollTo(selected) } }
                .onChange(of: selected) { if let selected { reader.scrollTo(selected) } }
                .onChange(of: items) { if let selected { reader.scrollTo(selected) } }
            }
        }
    }

    private func title(_ item: TechniqueMontageItem) -> String {
        guard let source = byID[item.originalID] else { return "不可用" }
        return "第 \(source.game) 局 · \(source.number) 球"
    }

    private func row(_ item: TechniqueMontageItem, _ clip: ClipCropDraft, _ i: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(i + 1)").frame(minWidth: 20).monospacedDigit()
            MontageStill(clip: clip, frames: frames, time: clip.range.start + clip.range.duration * 0.45)
                .frame(width: 68, height: 40).clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(title(item)).fontWeight(.semibold)
                    if item.sourceID != nil {
                        Text("副本").font(.caption2.bold()).foregroundStyle(accent)
                            .padding(.horizontal, 4).padding(.vertical, 2).background(gold, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text("\(formatTime(clip.range.start)) – \(formatTime(clip.range.end))")
                    .font(.caption.monospacedDigit()).opacity(0.78)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%.1f 秒", clip.outputDuration))
                if clip.clipSpeed != .normal { Text(clip.clipSpeed.label).bold() }
            }.font(.caption.monospacedDigit())
            Image(systemName: "line.3.horizontal").font(.caption).opacity(0.6)
        }
        .padding(.vertical, 4).lineLimit(1).minimumScaleFactor(0.8)
        .contextMenu {
            Button("复制片段") { duplicate(i, replay: false) }
            Button("一键慢放回看") { duplicate(i, replay: true) }
            Button("精剪") { select(item.id); mode = .trim }
            Button("还原剪点") { reset(item) }.disabled(item.range == nil)
            Button("移出剪辑池") { remove(i) }
        }
    }

    private var snapshot: Snapshot { Snapshot(items: items, selection: selected) }

    private func apply(_ updated: [TechniqueMontageItem], selection: UUID?) {
        guard updated != items else { return }
        undoStack.append(snapshot)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        stopAfter = nil
        items = updated
        selected = selection
        if updated.isEmpty { mode = .add }
    }

    private func restore(undo: Bool) {
        guard let old = undo ? undoStack.popLast() : redoStack.popLast() else { return }
        if undo { redoStack.append(snapshot) } else { undoStack.append(snapshot) }
        playback.stop()
        stopAfter = nil
        items = old.items
        selected = old.selection
        if items.isEmpty { mode = .add }
        else if mode == .add { mode = .order }
    }

    private func replace(_ item: TechniqueMontageItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        var result = items
        result[i] = item
        apply(result, selection: item.id)
    }

    private func reset(_ item: TechniqueMontageItem) {
        var changed = item
        changed.range = nil
        replace(changed)
    }

    private func duplicate(_ i: Int, replay: Bool) {
        guard items.indices.contains(i), let source = byID[items[i].originalID] else { return }
        let copy = source.duplicate(items[i], replay: replay)
        var updated = items
        updated.insert(copy, at: i + 1)
        playback.stop()
        apply(updated, selection: copy.id)
        mode = replay ? .speed : .order
        if replay {
            stopAfter = copy.id
            playback.startNext()
        }
    }

    private func split(_ i: Int, at time: Double) {
        guard let source = byID[items[i].originalID], let pair = source.split(items[i], at: time) else { return }
        playback.stop()
        var result = items
        result.replaceSubrange(i...i, with: [pair.0, pair.1])
        apply(result, selection: pair.1.id)
    }

    private func remove(_ i: Int) {
        guard items.indices.contains(i) else { return }
        var result = items
        let removed = result.remove(at: i)
        let next = result.isEmpty ? nil : result[min(i, result.count - 1)].id
        apply(result, selection: removed.id == selected ? next : selected)
    }

    private func moveSelected(_ direction: Int) {
        guard let i = index, items.indices.contains(i + direction) else { return }
        var result = items
        result.swapAt(i, i + direction)
        apply(result, selection: selected)
    }

    private func add(_ ids: [UUID]) {
        var included = Set(items.map(\.originalID))
        let additions = ids.filter { included.insert($0).inserted }
        guard let first = additions.first else { return }
        apply(items + additions.map { TechniqueMontageItem(id: $0) }, selection: first)
    }

    private func select(_ id: UUID) {
        selected = id
        stopAfter = nil
        if mode == .add { mode = .order }
    }

    private func step(_ direction: Int) {
        guard let i = index, items.indices.contains(i + direction) else { return }
        select(items[i + direction].id)
    }

    private func preview(from first: Int, through last: Int) {
        stopAfter = items[last].id
        if selected == items[first].id { playback.restart() }
        else {
            playback.startNext()
            selected = items[first].id
        }
    }

    private func advance(after id: UUID) {
        guard selected == id, let i = index else { return }
        guard stopAfter != id, !precise, i + 1 < items.count else {
            stopAfter = nil
            return
        }
        playback.startNext()
        selected = items[i + 1].id
    }
}

private struct RallyNonPointOptions: View {
    let mark: (Bool) -> Void
    var restore: (() -> Void)?

    var body: some View {
        Button("无发球（如击掌）") { mark(true) }
        Button("有发球，不计分") { mark(false) }
        if let restore {
            Divider()
            Button("恢复计分", action: restore)
        }
    }
}

private enum CutChoice { case keep, discard, combine, opening, skip, edit, toggleScope, separate }

private struct CutReviewPanel: View {
    @ObservedObject var model: StudioModel
    let clip: Rally
    var doubtsOnly = false
    var skipped: Set<UUID> = []
    let choose: (CutChoice) -> Void

    var body: some View {
        let game = model.reviewGame
        let prior = model.openingCandidates(before: clip).count
        let next = model.joinedNeighbor(for: clip)
        let pending = model.cutQueue(in: game, doubtsOnly: doubtsOnly).count { !skipped.contains($0.id) }
        let start = model.navigationOffset(at: clip.start)
        let end = model.navigationOffset(at: clip.end)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(doubtsOnly ? "查看全部" : "只看疑点") { choose(.toggleScope) }
                    .disabled(!doubtsOnly && model.cutQueue(in: game, doubtsOnly: true).isEmpty)
                    .help("跳过球路清楚的片段，不自动确认或改分")
                Text("\(formatTime(start, precise: true)) – \(formatTime(end, precise: true))")
                    .monospacedDigit().foregroundStyle(steel)
                Spacer()
                Text((doubtsOnly ? "疑点 " : "待核 ") + String(pending)).foregroundStyle(steel)
            }
            Label(model.cutEvidence(for: clip), systemImage: "waveform.path.ecg")
                .font(.caption).foregroundStyle(steel)
            HStack {
                Button("重播") { model.preview(clip) }
                Button("慢放") { model.playPreview(from: clip.start, to: clip.end, rate: 0.5) }
                Button("看前后") {
                    guard let span = model.selectedSpans(for: game).first(where: { $0.start <= clip.start && clip.end <= $0.end }) else { return }
                    model.playPreview(from: max(span.start, clip.start - 1.5), to: min(span.end, clip.end + 1.5))
                }
                Spacer()
                Button("微调") { choose(.edit) }
                Button("稍后") { choose(.skip) }
            }
            HStack {
                Button { choose(.keep) } label: { Label("保留回合", systemImage: "checkmark.circle.fill") }
                    .help("保留本球并继续（C）")
                    .buttonStyle(CoverageDecisionStyle(fill: accent, ink: .white))
                Button { choose(.discard) } label: { Label("排除误剪", systemImage: "xmark.circle") }
                    .help("排除这个片段并继续（X）")
                    .buttonStyle(CoverageDecisionStyle(fill: stepFill, ink: stepInk))
                    .disabled(!GameAudit.canDiscardCandidate(clip, board: model.scoreboard))
            }
            if let seam = clip.reconstruction?.joinedAt, clip.start < seam, seam < clip.end {
                HStack {
                    Button("看交界") {
                        model.playPreview(from: max(clip.start, seam - 1.5), to: min(clip.end, seam + 1.5), rate: 0.5)
                    }
                    Button("拆回两球") { choose(.separate) }
                        .disabled(!GameAudit.canDiscardCandidate(clip, board: model.scoreboard))
                }
            } else if let next {
                HStack {
                    Button("连看两段") { model.playPreview(from: clip.start, to: next.end) }
                    Button("合为一球") { choose(.combine) }
                    Text("两段紧挨，检查是否切断").font(.caption2).foregroundStyle(steel)
                }
            }
            if prior > 0 {
                Button("从这球开局 · 排除前 \(prior) 段") { choose(.opening) }
                    .buttonStyle(RallyReviewButtonStyle())
            }
            Text("只核对剪点，确认后自动播放下一段").font(.caption2).foregroundStyle(steel)
        }
        .controlSize(.small).padding(9)
    }
}

private struct JunctionThumbnail: View {
    let model: StudioModel
    let time: Double
    @State private var frame: CGImage?

    var body: some View {
        ZStack {
            if let frame {
                Image(decorative: frame, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(steel)
            }
        }
        .frame(width: 58, height: 34).background(canvas).clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: time) {
            frame = nil
            guard let source = model.source else { return }
            let image = try? await SourceScoreReader.preview(source, turns: model.scoreboard.turns, at: time,
                maximumSize: CGSize(width: 144, height: 144), leveling: model.scoreboard.leveling)
            if !Task.isCancelled { frame = image }
        }
    }
}

private let junctionSnapKey = "junction.snapToEvents"

// Only the handle accepts input. The timeline behind it stays inert, including
// when the pointer is released over another handle or the user merely clicks.
private struct JunctionHandle: ViewModifier {
    let model: StudioModel
    let origin: Double
    let limits: ClosedRange<Double>
    let scale: Double
    let scrub: (JunctionMotion?) -> Void
    let commit: (Double) -> Void
    @AppStorage(junctionSnapKey) private var snapping = true
    @State private var motion: JunctionMotion?
    @GestureState private var dragging = false

    private var initial: JunctionMotion { JunctionMotion(origin: origin, limits: limits, scale: scale) }

    private func finish(_ value: Double?) {
        motion = nil
        scrub(nil)
        guard let value, abs(value - origin) > 0.000001 else { return }
        commit(value)
    }

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { value in
                    guard motion != nil || abs(value.translation.width) >= 3 else { return }
                    var next = motion ?? initial
                    next.drag(x: value.translation.width, down: value.translation.height, snap: snapping,
                              events: snapping ? model.timelineEvents ?? [] : [])
                    motion = next
                    scrub(next)
                }
                .onEnded { _ in finish(motion?.time) })
            .onChange(of: dragging) { _, active in
                if !active && motion != nil { finish(nil) }
            }
            .background {
                EdgeWheel(horizontal: true) { frames, done in
                    guard !dragging else { return }
                    let value = initial.stepped(frames, by: model.frameStep)
                    if done { finish(frames == 0 ? nil : value) }
                    else if frames == 0 { scrub(nil) }
                    else { scrub(JunctionMotion(origin: value, limits: limits, scale: scale)) }
                }
            }
            .help("左右拖动，向下拉可精调并暂时跳过吸附。双指左右滑动逐帧微调，松手预览。")
    }
}

private struct JunctionNudge: View {
    let label: String
    let time: Double
    let original: Double
    let limits: ClosedRange<Double>
    let step: Double
    let visible: Bool
    let commit: (Double) -> Void

    var body: some View {
        HStack(spacing: 2) {
            nudge(-1)
            Button { commit(original) } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 19, height: 20)
                    .contentShape(Rectangle())
            }
            .disabled(!limits.contains(original) || original == time)
            .accessibilityLabel("还原" + label)
            .help("还原" + label + "到原位置")
            nudge(1)
        }
        .font(.caption.bold()).foregroundStyle(accent).buttonStyle(.plain)
        .opacity(visible ? 1 : 0).allowsHitTesting(visible).fixedSize()
    }

    private func nudge(_ direction: Double) -> some View {
        let value = min(limits.upperBound, max(limits.lowerBound, time + direction * step))
        let title = label + (direction < 0 ? "提前一帧" : "推后一帧")
        return Button { commit(value) } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 19, height: 20).contentShape(Rectangle())
        }
        .disabled(value == time).accessibilityLabel(title).help(title)
    }
}

private struct JunctionLoupe: View {
    let model: StudioModel
    let motion: JunctionMotion
    var endEdge = false
    var sourceClock = false
    var timeLabel: String?
    @State private var pictures: [CGImage] = []
    @State private var loaded: Double?

    private var caption: String {
        if let event = motion.event { return "吸附 · " + event.rawValue }
        if motion.divisor > 1 { return String(format: "精调 1/%.1f", motion.divisor) }
        return "前帧 · 当前 · 后帧"
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    ZStack {
                        Color.black
                        if loaded == motion.time, pictures.indices.contains(i) {
                            Image(decorative: pictures[i], scale: 1).resizable().scaledToFit()
                        } else {
                            Image(systemName: "film").foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .frame(width: i == 1 ? 124 : 80, height: i == 1 ? 70 : 45)
                    .overlay { if i == 1 { Rectangle().strokeBorder(gold, lineWidth: 2) } }
                }
            }
            HStack {
                Text(caption).foregroundStyle(gold)
                Spacer()
                Text(timeLabel ?? formatTime(sourceClock ? motion.time : model.navigationOffset(at: motion.time), precise: true))
            }.font(.caption.monospacedDigit()).foregroundStyle(.white)
        }
        .frame(width: 292).padding(7).background(accent, in: RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 4).allowsHitTesting(false).accessibilityHidden(true)
        .task(id: motion.time) {
            guard let url = model.source else { return }
            do {
                try await Task.sleep(for: .milliseconds(55))
                let center = motion.time - (endEdge ? 1.0 / 60_000 : 0)
                let frames = try await SourceScoreReader.adjacentFrames(url, turns: model.scoreboard.turns,
                    leveling: model.scoreboard.leveling, center: center, step: model.frameStep, duration: model.duration)
                try Task.checkCancellation()
                pictures = frames
                loaded = motion.time
            } catch {
                // The player remains the live preview when a source frame is unavailable.
            }
        }
    }
}

private struct EventSnapToggle: View {
    @AppStorage(junctionSnapKey) private var snapping = true

    var body: some View {
        Toggle("吸附", isOn: $snapping).toggleStyle(.button).controlSize(.small).fixedSize()
            .help("吸附到击球、落台、出界等事件。单球、调衔接、补球、拆分和合并共用此设置")
    }
}

private struct DraftEdgeHandle: View {
    let model: StudioModel
    let title: String
    let label: String
    let stamp: String
    let width: CGFloat
    let active: Bool
    let edge: Double
    let limits: ClosedRange<Double>
    let scale: Double
    let endEdge: Bool
    let scrub: (JunctionMotion?) -> Void
    let commit: (Double) -> Void

    var body: some View {
        Text(title).font(.caption.bold())
            .foregroundStyle(active ? accent : gold)
            .frame(width: width, height: 26)
            .background(active ? gold : accent, in: RoundedRectangle(cornerRadius: 5))
            .frame(height: 34)
            .modifier(JunctionHandle(model: model, origin: edge, limits: limits, scale: scale,
                scrub: { motion in
                    scrub(motion)
                    if let motion { model.seek(to: endEdge ? motion.time - 1 / 60_000 : motion.time) }
                }, commit: commit))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(stamp)
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                let motion = JunctionMotion(origin: edge, limits: limits, scale: scale)
                let value = motion.stepped(step, by: model.frameStep)
                if value != edge { commit(value) }
            }
    }
}

private struct DraftOriginMark: View {
    let x: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 1).fill(steel.opacity(0.75))
            .frame(width: 2, height: 34).offset(x: x - 1)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Keep the track fixed to the whole gap. The draft never edits either neighboring rally.
private struct PairTrimRail: View {
    @ObservedObject var model: StudioModel
    let draft: StudioModel.TwoRallyPreview
    var split: ((Bool) -> Void)? = nil
    var remove: ((UUID) -> Void)? = nil
    let commit: (StudioModel.TwoRallyPreview, Bool) -> Void
    private struct Drag {
        let first: Bool
        let preview: StudioModel.TwoRallyPreview
    }
    @GestureState private var drag: Drag?
    @State private var adjustment: (first: Bool, motion: JunctionMotion)?
    @State private var hovering = false
    private let handleWidth: CGFloat = 62

    var body: some View {
        let preview = adjustment.map { draft.moving(first: $0.first, to: $0.motion.time) } ?? drag?.preview ?? draft
        let height: CGFloat = 34
        let clip = preview.clip
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                if let remove { deleteButton(clip, first: true, remove: remove) }
                if let split { splitButton(first: true, split: split) }
                Text("前球终点 \(stamp(preview.firstEnd))")
                nudge(first: true)
                Spacer(minLength: 0)
                EventSnapToggle()
                Text(preview.skipped > 0 ? String(format: "跳过 %.2f 秒", preview.skipped) :
                        (draft.splitNeighbourID == nil ? "向两侧拖动，去掉空档" : "拖动轨道定拆点 · 分开两端去空档"))
                    .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(preview.skipped > 0 ? amberInk : steel)
                Spacer(minLength: 0)
                nudge(first: false)
                Text("后球起点 \(stamp(preview.secondStart))")
                if let split { splitButton(first: false, split: split) }
                if let remove, let next = draft.following { deleteButton(next, first: false, remove: remove) }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(accent)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 2 * handleWidth)
                let scale = width / (preview.end - clip.start)
                let left = preview.first.duration * scale
                let right = (preview.secondStart - clip.start) * scale
                let cursor = min(width, max(0, (model.position - clip.start) * scale))
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(0.25)).frame(height: 6)
                    Rectangle().fill(gold.opacity(0.45)).frame(width: max(0, right - left), height: 22)
                        .offset(x: handleWidth + left)
                    Rectangle().fill(accent).frame(width: 2, height: 26).offset(x: handleWidth + cursor - 1)
                    ForEach(preview.splitPoints) { point in
                        Image(systemName: "diamond.fill").font(.caption2).foregroundStyle(amberInk)
                            .background(.white, in: Circle()).allowsHitTesting(false)
                            .position(x: handleWidth + (point.time - clip.start) * scale, y: height / 2)
                            .accessibilityLabel(preview.following == nil ? "拆分记分点" : "原记分点")
                    }
                    if draft.splitNeighbourID != nil {
                        cutTrack(width: width, scale: scale)
                    }
                    // Keep both handles readable even when the marker is at the cut.
                    handle(first: true, scale: scale).offset(x: left)
                    handle(first: false, scale: scale).offset(x: handleWidth + right)
                }
                .frame(width: proxy.size.width, height: height, alignment: .leading)
                .overlay(alignment: .leading) {
                    ForEach([true, false], id: \.self) { first in
                        let old = draft.originalEdge(first: first)
                        if old != (first ? preview.firstEnd : preview.secondStart) {
                            DraftOriginMark(x: handleWidth + (old - clip.start) * scale)
                        }
                    }
                }
            }
            .frame(minWidth: 200, minHeight: height, maxHeight: height)
        }
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            if let adjustment {
                JunctionLoupe(model: model, motion: adjustment.motion, endEdge: adjustment.first,
                              timeLabel: stamp(adjustment.motion.time)).offset(y: -60)
            }
        }
    }

    private func deleteButton(_ clip: Rally, first: Bool, remove: @escaping (UUID) -> Void) -> some View {
        let title = first ? "删前球" : "删后球"
        return Button(role: .destructive) { remove(clip.id) } label: {
            Label(title, systemImage: "trash").foregroundStyle(Color.red)
        }
        .controlSize(.small).fixedSize()
        .help(model.canDeleteImmediately(clip) ? "删除误剪，继续预览相邻回合，可撤销" : "这球有记分或编辑记录，确认后才会删除")
    }

    private func splitButton(first: Bool, split: @escaping (Bool) -> Void) -> some View {
        let clip = first ? draft.clip : draft.following
        return Button { split(first) } label: {
            Label(first ? "拆前球" : "拆后球", systemImage: "scissors")
        }
        .controlSize(.small).fixedSize()
        .disabled((clip?.duration ?? 0) < 2 * Rally.minimumLength)
        .help("从播放点或回合中间开始，拖动拆点，预览后确认")
    }

    private func cutTrack(width: CGFloat, scale: Double) -> some View {
        func placed(_ value: DragGesture.Value) -> StudioModel.TwoRallyPreview {
            draft.placingCut(at: draft.clip.start + value.location.x / scale)
        }
        return Color.clear.frame(width: width, height: 28).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { value, state, _ in state = Drag(first: true, preview: placed(value)) }
                .onChanged { value in model.seek(to: placed(value).firstEnd) }
                .onEnded { value in commit(placed(value), true) })
            .offset(x: handleWidth)
            .help("点击或拖动定位拆分处，再分别拖动前球终点和后球起点")
    }

    private func stamp(_ time: Double) -> String {
        formatTime(draft.following == nil ? time - draft.clip.start : model.navigationOffset(at: time), precise: true)
    }

    private func nudge(first: Bool) -> some View {
        JunctionNudge(label: first ? "前球终点" : "后球起点", time: first ? draft.firstEnd : draft.secondStart,
                      original: draft.originalEdge(first: first), limits: draft.edgeRange(first: first),
                      step: model.frameStep, visible: hovering && adjustment == nil && drag == nil) {
            commit(draft.moving(first: first, to: $0), first)
        }
    }

    private func handle(first: Bool, scale: Double) -> some View {
        let edge = first ? draft.firstEnd : draft.secondStart
        return DraftEdgeHandle(model: model, title: first ? "‹ 前球终" : "后球起 ›",
            label: first ? "前球终点" : "后球起点", stamp: stamp(edge), width: handleWidth,
            active: (adjustment?.first ?? drag?.first) == first, edge: edge, limits: draft.edgeRange(first: first),
            scale: scale, endEdge: first, scrub: { motion in
                adjustment = motion.map { (first, $0) }
            }, commit: { commit(draft.moving(first: first, to: $0), first) })
    }
}

private struct DraftTrimRail: View {
    @ObservedObject var model: StudioModel
    let track: AnalysisRange
    let bounds: AnalysisRange
    let merge: StudioModel.MergePreview?
    let scoring: StudioModel.MergeScoring
    let gapTime: Double?
    let sourceClock: Bool
    let commit: (AnalysisRange, Bool) -> Void
    @State private var adjustment: (start: Bool, motion: JunctionMotion)?
    @State private var hovering = false
    private let handleWidth: CGFloat = 40
    private var original: AnalysisRange { merge?.span ?? track }

    private func label(start: Bool) -> String {
        (merge == nil ? "补球" : "合并") + (start ? "起点" : "终点")
    }

    private func edgeRange(start: Bool) -> ClosedRange<Double> {
        merge?.edgeRange(start: start, track: track, score: scoring)
            ?? RallyTrimLimits(original: bounds, available: track, scoreTime: gapTime).edgeRange(start: start)
    }

    private func moving(start: Bool, to time: Double) -> AnalysisRange {
        let limits = edgeRange(start: start)
        let edge = min(limits.upperBound, max(limits.lowerBound, time))
        return start ? AnalysisRange(start: edge, end: bounds.end) : AnalysisRange(start: bounds.start, end: edge)
    }

    var body: some View {
        let range = adjustment.map { moving(start: $0.start, to: $0.motion.time) } ?? bounds
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text("起点 \(stamp(range.start))")
                nudge(start: true)
                Spacer(minLength: 0)
                EventSnapToggle()
                Spacer(minLength: 0)
                nudge(start: false)
                Text("终点 \(stamp(range.end))")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(accent)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 2 * handleWidth)
                let scale = width / track.duration
                let left = (range.start - track.start) * scale
                let right = (range.end - track.start) * scale
                let cursor = min(width, max(0, (model.position - track.start) * scale))
                ZStack(alignment: .leading) {
                    Capsule().fill(line).frame(height: 5)
                    Rectangle().fill(gold.opacity(0.32)).frame(width: right - left, height: 24)
                        .offset(x: handleWidth + left)
                    Rectangle().fill(accent).frame(width: 2, height: 26)
                        .offset(x: handleWidth + cursor - 1)
                    Color.clear.frame(width: width, height: 34).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            let time = track.start + value.location.x / scale
                            model.seek(to: min(track.end - 1 / 60_000, max(track.start, time)))
                        })
                        .offset(x: handleWidth)
                    if let gapTime {
                        Image(systemName: "diamond.fill").font(.caption).foregroundStyle(accent)
                            .position(x: handleWidth + (gapTime - track.start) * scale, y: 17)
                            .allowsHitTesting(false)
                    }
                    handle(start: true, scale: scale).offset(x: left)
                    handle(start: false, scale: scale).offset(x: handleWidth + right)
                    if range.start != original.start {
                        DraftOriginMark(x: handleWidth + (original.start - track.start) * scale)
                    }
                    if range.end != original.end {
                        DraftOriginMark(x: handleWidth + (original.end - track.start) * scale)
                    }
                }
                .frame(width: proxy.size.width, height: 34, alignment: .leading)
            }
            .frame(minWidth: 160).frame(height: 34)
        }
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            if let adjustment {
                JunctionLoupe(model: model, motion: adjustment.motion, endEdge: !adjustment.start,
                              sourceClock: sourceClock).offset(y: -60)
            }
        }
    }

    private func stamp(_ time: Double) -> String {
        formatTime(sourceClock ? time : model.navigationOffset(at: time), precise: true)
    }

    private func nudge(start: Bool) -> some View {
        JunctionNudge(label: label(start: start), time: start ? bounds.start : bounds.end,
                      original: start ? original.start : original.end, limits: edgeRange(start: start),
                      step: model.frameStep, visible: hovering && adjustment == nil) {
            finish($0, start: start)
        }
    }

    private func handle(start: Bool, scale: Double) -> some View {
        let edge = start ? bounds.start : bounds.end
        return DraftEdgeHandle(model: model, title: start ? "‹ 起点" : "终点 ›",
            label: label(start: start), stamp: stamp(edge), width: handleWidth,
            active: adjustment?.start == start, edge: edge, limits: edgeRange(start: start),
            scale: scale, endEdge: !start, scrub: { motion in
                adjustment = motion.map { (start, $0) }
            }, commit: { finish($0, start: start) })
    }

    private func finish(_ time: Double, start: Bool) {
        let range = moving(start: start, to: time)
        if range != bounds { commit(range, start) }
    }
}

private struct ServicePaddle: View {
    var outline: Color = amberInk
    var fill: Color = gold

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(34))
            let handle = Path(roundedRect: CGRect(x: -1.5, y: 2, width: 3, height: 6), cornerRadius: 1)
            let head = Path(ellipseIn: CGRect(x: -5.3, y: -7.5, width: 10.6, height: 12))
            context.stroke(handle, with: .color(outline), lineWidth: 1.4)
            context.stroke(head, with: .color(outline), lineWidth: 1.4)
            context.fill(handle, with: .color(fill))
            context.fill(head, with: .color(fill))
        }.frame(width: 18, height: 18)
    }
}

private struct RallyServerMenu: View {
    @ObservedObject var model: StudioModel
    let game: GameMark
    let clip: Rally
    let turn: Scoreboard.ServiceTurn?
    var paddleOnly = false
    var first: MatchSide?

    @ViewBuilder var choices: some View {
        let board = model.scoreboard
        let rule = board.serviceRule(for: game)
        let sides: [MatchSide] = [.left, .right]
        if board.opener(for: game) == nil && rule != .manual {
            Section("本" + board.unit + "首发") {
                ForEach(sides, id: \.self) { side in
                    Button(board.lineupName(side, in: game) + "先发") { model.setOpeningServer(side, for: game) }
                }
            }
        }
        Section(rule == .manual ? "只改本球" : "从本球起 · " + rule.label) {
            ForEach(sides, id: \.self) { side in
                Button(board.lineupName(side, in: game) + (rule == .manual ? "发球" : "从本球起发球")) {
                    model.setServer(side, for: clip)
                }
            }
            if rule.rawValue > 1 {
                Menu("本球是本轮最后一发") {
                    ForEach(sides, id: \.self) { side in
                        Button(board.lineupName(side, in: game) + "发球，下一球换人") {
                            model.setServer(side, for: clip, offset: rule.rawValue - 1)
                        }
                    }
                }
            }
        }
        if turn?.supersedesEarlierEdit != true, clip.serverOverride != nil || clip.serveReceiveNote?.server != nil {
            Button("取消这次更正") { model.setServer(nil, for: clip) }
        }
        Divider()
        Menu("换发规则") { ServiceRuleOptions(model: model, game: game) }
        Button("从画面识别本局发球方") { model.identifyServers() }
            .disabled(model.scoringTable == nil || model.operation != nil)
    }

    var body: some View {
        let board = model.scoreboard
        let rule = board.serviceRule(for: game)
        if paddleOnly, let turn {
            let next = turn.player.opposite
            let name = board.lineupName(next, in: game)
            DoubleClickButton {
                guard model.reviewGame.id == game.id,
                      model.scoreboard.serviceTurns(in: model.rallies(in: game))[clip.id]?.player == turn.player else { return }
                model.setServer(next, for: clip)
            } label: {
                Group {
                    if let first, first != turn.player {
                        ServicePaddle(outline: accent, fill: Color(red: 0.32, green: 0.67, blue: 1))
                    } else { ServicePaddle() }
                }.frame(width: 18, height: 22)
            }
            .id(clip.id)
            .contextMenu { choices }
            .accessibilityLabel("换成" + name + "发球")
            .help("双击换成" + name + "发球 · " + (rule == .manual ? "只改本球" : rule.label) + " · 右键更多选项")
        } else {
            Menu { choices } label: {
                if paddleOnly { Text(" ") }
                else {
                    Text(turn.map { board.lineupName($0.player, in: game) + "发球" } ??
                         (rule == .manual ? "本球发球方" : "选本局首发")).lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(paddleOnly ? .hidden : .automatic)
            .frame(width: paddleOnly ? 18 : nil, height: paddleOnly ? 22 : nil)
            .overlay {
                if paddleOnly {
                    Image(systemName: "questionmark.circle").font(.caption).opacity(0.65).allowsHitTesting(false)
                }
            }
            .help("选择发球方和换发规则")
        }
    }
}

// Use the system double-click interval. No timer or shared first-click state:
// changing rows, sides or controls must never complete a previous click.
private struct DoubleClickButton<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Content

    var body: some View {
        label()
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

private struct CorrectionHint: View {
    let selected: Bool
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text("+1").font(.caption.bold())
            .foregroundStyle(selected ? gold : accent)
            .opacity(hovering || contrast == .increased ? 1 : 0)
            .frame(width: 25, height: 18)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

private enum RallyLedgerLayout {
    static let toolHeight: CGFloat = 20
}

// Only a thin separator participates in layout. Extend hit testing into the
// floating controls without moving the next row, including at the scroll edge.
private struct FloatingRallyTools<Tools: View>: ViewModifier {
    let enabled: Bool
    let item: RallyListRow.ID
    @Binding var hovered: RallyListRow.ID?
    @Binding var shortcuts: RallyListRow.ID?
    @ViewBuilder var tools: () -> Tools
    @State private var above = false

    private func leave() {
        if hovered == item { hovered = nil }
        if shortcuts == item { shortcuts = nil }
    }

    func body(content: Content) -> some View {
        if enabled {
            let active = hovered == item
            let edge: Edge.Set = above ? .top : .bottom
            let spill = active ? RallyLedgerLayout.toolHeight / 2 : 0
            content
                .padding(.bottom, 3)
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                    return viewport.maxY < proxy.size.height + RallyLedgerLayout.toolHeight / 2
                } action: { above = $0 }
                .padding(edge, spill)
                .overlay(alignment: above ? .top : .bottom) {
                    if active { tools() }
                }
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = item } else { leave() }
                }
                .onDisappear { leave() }
                .padding(edge, -spill)
        } else {
            content
        }
    }
}

private struct RallyReasonCell: View {
    let model: StudioModel
    let point: PointAward
    let player: MatchSide
    let number: String
    let note: String
    let showsStroke: Bool
    let selected: Bool
    let selectRow: () -> Void
    var compact = false
    var ledger = false
    var legacyStage: LossStage?
    var editable = true
    @State private var editing: PointAward?

    private var review: StrokeReview? { point.strokeReviews?[player.rawValue] }
    private var won: Bool { point.winner == player }
    private var recorded: Bool { review?.complete(won: won) == true }
    private var action: String { recorded ? "改原因" : "补原因" }

    private func reason(_ entry: StrokeReview) -> String {
        guard let scene = entry.mainScenario, scene != "只记拍次" else { return showsStroke ? entry.stageLabel : entry.stroke.pickerTitle }
        let text = ReviewStroke.sceneLabel(scene)
        return showsStroke ? entry.stageLabel + " · " + text : text
    }

    private func handBadge(_ hand: ReviewStroke.CourtPosition) -> some View {
        Text(hand == .forehand ? "正手" : "反手")
            .font(.caption.weight(.semibold)).fixedSize()
            .foregroundStyle(selected ? gold : accent)
            .padding(.horizontal, 3).padding(.vertical, 2)
            .background((selected ? gold : accent).opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
    }

    private var detail: String? {
        ledgerReason(point: point, player: player, showsStroke: showsStroke, legacyStage: legacyStage)
    }

    private var label: some View {
        HStack(spacing: 4) {
            if !ledger {
                Text(won ? "得" : "失")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(won ? accent : stepInk)
                    .frame(width: 16, height: 17)
                    .background(won ? Color(red: 0.86, green: 0.93, blue: 1) : stepFill, in: RoundedRectangle(cornerRadius: 4))
            }
            if ledger {
                Text(detail ?? "补原因")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(selected ? Color.white : (detail == nil ? steel : accent))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let review, recorded {
                Text(reason(review)).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let hand = review.recordedPosition {
                    handBadge(hand)
                }
            } else {
                Text("补原因").foregroundStyle(selected ? gold : steel).fixedSize()
            }
        }
        .font(.caption).foregroundStyle(selected ? Color.white : accent)
        .padding(.vertical, 2).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func editor(_ original: PointAward) -> some View {
        RallyReasonEditor(number: number, winner: original.winner, existing: original.strokeReviews?[player.rawValue],
            player: player, name: model.scoreboard.lineupName(player, in: model.reviewGame),
            ranked: model.reasonFrequency.ranked(won: original.winner == player), scoreOnly: nil,
            save: { reason in
                guard editing == original, point == original else { return }
                if !model.editPointReason(reason, for: original, player: player) {
                    model.errorMessage = "该球记录已变化，请重新打开原因。"
                }
                editing = nil
            }, close: { editing = nil })
    }

    private var reasonButton: some View {
        Button {
            let flags = NSEvent.modifierFlags
            if !editable || (!compact && (flags.contains(.command) || flags.contains(.shift))) {
                selectRow()
            } else {
                if compact { model.pausePlayback() }
                editing = point
            }
        } label: {
            if compact {
                VStack(spacing: 1) {
                    Text(model.scoreboard.markedPlayer == nil ? "对方失分" : (won ? "得分原因" : "失分原因"))
                        .font(.caption.bold())
                    Text(action).font(.caption2).foregroundStyle(steel)
                }
                .frame(width: 58, height: 48).contentShape(Rectangle())
            } else { label }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第\(number)球，\(note)，\(action)")
        .popover(item: $editing, arrowEdge: .leading) { original in editor(original) }
    }

    var body: some View {
        reasonButton
            .allowsHitTesting(editable)
            .help(editable ? "第\(number)球 · \(note)，点此\(action)，不跳转画面" : note)
    }
}

private struct RallyReasonShortcuts: View {
    let model: StudioModel
    let point: PointAward
    let player: MatchSide
    let number: Int
    let legacyStage: LossStage?
    let selectRow: () -> Void
    let dismiss: () -> Void
    @AppStorage("review.reasonPins.v1") private var pins = Data()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leadingIndex: Int?
    private let visibleCount = 3

    private var review: StrokeReview? { point.strokeReviews?[player.rawValue] }

    private func handBadge(_ hand: ReviewStroke.CourtPosition) -> some View {
        Text(hand == .forehand ? "正手" : "反手")
            .font(.system(size: 10, weight: .semibold)).fixedSize()
            .foregroundStyle(accent)
            .padding(.horizontal, 2).padding(.vertical, 2)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
    }

    private var clearReasonButton: some View {
        Button {
            if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                selectRow()
            } else if !model.clearPointReason(for: point, player: player, legacyStage: legacyStage) {
                model.errorMessage = "该球记录已变化，请重新核对原因。"
            }
        } label: {
            Text("清原因")
                .font(.system(size: 9, weight: .medium)).fixedSize()
                .foregroundStyle(steel)
                .frame(width: 31, height: RallyLedgerLayout.toolHeight)
                .background(steel.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(ReasonClickStyle())
        .help("清除本方原因和手位，保留得分和记分时间")
        .accessibilityLabel("第\(number)球，清除本方原因和手位，保留得分和记分时间")
    }

    private var canEditHand: Bool {
        review?.complete(won: point.winner == player) == true && review?.mainScenario.map(ReviewStroke.supportsPosition) == true
    }

    private func saveReview(_ entry: StrokeReview) {
        if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
            selectRow()
        } else if !model.editPointReason(entry, for: point, player: player) {
            model.errorMessage = "该球记录已变化，请重新核对原因。"
        }
    }

    private func handButton(_ entry: StrokeReview, showing hand: ReviewStroke.CourtPosition,
                            setTo target: ReviewStroke.CourtPosition) -> some View {
        let hint = hand == target ? "补记" + target.rawValue : "切换为" + target.rawValue
        return Button { saveReview(entry.atPosition(target)) } label: {
            handBadge(hand)
                .frame(minWidth: 22, minHeight: RallyLedgerLayout.toolHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(ReasonClickStyle())
        .help(hint)
        .accessibilityLabel("第\(number)球，\(hint)")
    }

    @ViewBuilder private func handControls(_ entry: StrokeReview) -> some View {
        if let hand = entry.recordedPosition {
            if canEditHand {
                handButton(entry, showing: hand, setTo: hand == .forehand ? .backhand : .forehand)
                Button { saveReview(entry.clearingPosition()) } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(steel)
                        .frame(width: 18, height: RallyLedgerLayout.toolHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ReasonClickStyle())
                .help("清除手位，保留得失分原因")
                .accessibilityLabel("第\(number)球，清除手位，保留得失分原因")
            } else {
                handBadge(hand).allowsHitTesting(false)
            }
        } else if canEditHand {
            handButton(entry, showing: .forehand, setTo: .forehand)
            handButton(entry, showing: .backhand, setTo: .backhand)
        }
    }

    private func arrow(forward: Bool, first: Int, last: Int) -> some View {
        let label = forward ? "下一组原因" : "上一组原因"
        let target = min(last, max(0, first + (forward ? visibleCount : -visibleCount)))
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                leadingIndex = target
            }
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(accent.opacity(first == target ? 0.3 : 1))
                .frame(width: 18, height: RallyLedgerLayout.toolHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(first == target)
        .accessibilityLabel(label)
        .help(label)
    }

    private func title(for entry: StrokeReview) -> String {
        // Both serve and receive offer the same edge-ball label.
        if (entry.stroke == .serve || entry.stroke == .receive),
           entry.mainScenario == ReviewStroke.edgeBallWin || entry.mainScenario == ReviewStroke.edgeBallLoss {
            return entry.stroke.pickerTitle + " · " + entry.padTitle
        }
        return entry.padTitle
    }

    var body: some View {
        let won = point.winner == player
        let choices = ReasonPins(data: pins).rowChoices(won: won, side: point.winner,
            ranked: model.reasonFrequency.ranked(won: won), current: point.strokeReviews?[player.rawValue])
        let last = max(0, choices.count - visibleCount)
        let first = min(leadingIndex ?? 0, last)
        HStack(spacing: 2) {
            arrow(forward: false, first: first, last: last)
            strip(choices, won: won)
            arrow(forward: true, first: first, last: last)
            if let review { handControls(review) }
            if review != nil || (won ? point.winningPlay != nil : legacyStage != nil) {
                clearReasonButton
            }
        }
    }

    private func strip(_ choices: [StrokeReview], won: Bool) -> some View {
        let spacing: CGFloat = 3
        return ScrollView(.horizontal) {
            LazyHStack(spacing: spacing) {
                ForEach(choices.indices, id: \.self) { index in
                    let entry = choices[index]
                    let title = title(for: entry)
                    Button {
                        if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                            selectRow()
                        } else if !model.editPointReason(entry, for: point, player: player) {
                            model.errorMessage = "该球记录已变化，请重新核对原因。"
                        }
                        dismiss()
                    } label: {
                        Text(title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.68)
                            .frame(maxWidth: .infinity).frame(height: RallyLedgerLayout.toolHeight)
                            .foregroundStyle(accent)
                            .background(Color(red: 0.87, green: 0.93, blue: 0.99), in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ReasonClickStyle())
                    .containerRelativeFrame(.horizontal, count: visibleCount, span: 1, spacing: spacing)
                    .help(title + (entry.recordedPosition.map { "，保留" + $0.rawValue } ?? "") + " · 双指左右滑动查看更多")
                    .accessibilityLabel("第\(number)球，\(won ? "得分" : "失分")原因改为\(title)")
                }
            }
            .scrollTargetLayout()
        }
        // Keep the shortcut strip usable with persistent macOS scroll bars.
        .scrollIndicators(.never, axes: .horizontal)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByFew))
        .scrollPosition(id: $leadingIndex, anchor: .leading)
        .frame(height: RallyLedgerLayout.toolHeight)
    }
}

// Scoped to one selected row. The origins below are only visual references for
// this visit, never part of a project, auto-save or recognition pass.
private struct SingleRallyProgress: View {
    @ObservedObject var model: StudioModel
    let clip: Rally
    let number: Int
    let sourceClock: Bool
    let canSplit: Bool
    @Binding var trimmingID: UUID?
    let split: () -> Void
    @State private var trim: (start: Bool, motion: JunctionMotion)?
    @State private var original: AnalysisRange?
    @State private var originalScore: Double?
    @State private var hovering = false

    private func stamp(_ value: Double, precise: Bool = true) -> String {
        formatTime(sourceClock ? value : model.navigationOffset(at: value), precise: precise)
    }

    var body: some View {
        let limits = model.rallyTrimLimits(for: clip)
        let bounds = trim.flatMap { limits?.moving(start: $0.start, to: $0.motion.time) }
            ?? AnalysisRange(start: clip.start, end: clip.end)
        let elapsed = min(clip.duration, max(0, model.position - clip.start))
        let range = (sourceClock ? "原片 " : "选段 ") + stamp(bounds.start, precise: false) + " – " + stamp(bounds.end, precise: false)
        VStack(spacing: 1) {
            HStack(spacing: 5) {
                Button { model.preview(clip) } label: {
                    Label("第 \(number) 球 / \(model.visibleRallies.count)", systemImage: "arrow.counterclockwise")
                        .fontWeight(.semibold).foregroundStyle(accent)
                }
                .buttonStyle(.plain).fixedSize().help("从本球起点重播")
                Text(range).foregroundStyle(steel).lineLimit(1).minimumScaleFactor(0.75)
                    .help(range + "，拖动两端调整剪点，拖动中间查看本球")
                rail(bounds, elapsed: elapsed, limits: limits)
                Group {
                    if let trim {
                        Text((trim.start ? "起 " : "终 ") + stamp(trim.motion.time)).bold().foregroundStyle(amberInk)
                    } else {
                        Text(String(format: "%.1f / %.1f 秒", elapsed, clip.duration)).foregroundStyle(accent)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: 82, alignment: .trailing)
                EventSnapToggle()
                Button(action: split) { Label("拆分", systemImage: "scissors") }
                    .controlSize(.small).fixedSize().disabled(!canSplit || trim != nil)
                    .help("拖动本球进度到两球之间，点拆分预览，确认后才保存")
            }
            .font(.caption.monospacedDigit())
            .onHover { hovering = $0 }
            if let track = model.singleScoreTrack(for: clip) {
                JunctionScoreRail(model: model, track: track, label: "第 \(number) 球",
                                  sourceClock: sourceClock, originalTime: originalScore) { value in
                    if model.adjustSingleScore(track, for: clip, to: value), originalScore == nil {
                        originalScore = track.point.time
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let trim {
                JunctionLoupe(model: model, motion: trim.motion, endEdge: !trim.start, sourceClock: sourceClock)
                    .offset(y: model.singleScoreTrack(for: clip) == nil ? -36 : -67)
            }
        }
        .onDisappear {
            if trimmingID == clip.id { trimmingID = nil }
        }
    }

    private func rail(_ bounds: AnalysisRange, elapsed: Double, limits: RallyTrimLimits?) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let handle: CGFloat = 32
            let margin = handle + min(65, max(0, (width - 124) / 2))
            let track = max(1, width - 2 * margin)
            let scale = track / max(0.001, clip.duration)
            let left = min(width - margin - 22, max(handle, margin + (bounds.start - clip.start) * scale))
            let right = max(margin + 22, min(width - handle, width - margin + (bounds.end - clip.end) * scale))
            ZStack(alignment: .leading) {
                Capsule().fill(line).frame(height: 4)
                Slider(value: Binding(get: { elapsed }, set: { model.seekInRally(clip, elapsed: $0) }),
                       in: 0...max(0.001, clip.duration))
                    .controlSize(.small).tint(accent)
                    .frame(width: right - left, height: 26)
                    .background(canvas).offset(x: left)
                    .accessibilityLabel("本球进度").help("拖到两球之间，点「拆分」预览前后两球")
                if let limits {
                    ForEach([true, false], id: \.self) { start in
                        let x = start ? left - handle : right
                        let old = original ?? limits.original
                        let origin = start ? old.start : old.end
                        let edge = start ? clip.start : clip.end
                        let allowed = limits.edgeRange(start: start)
                        edgeHandle(start, edge: edge, allowed: allowed, scale: scale, width: handle)
                            .offset(x: x)
                        if origin != (start ? bounds.start : bounds.end) {
                            let base = start ? margin : width - margin
                            let mark = min(width - 1, max(1, base + (origin - edge) * scale))
                            Capsule().fill(steel).frame(width: 2, height: 32)
                                .offset(x: mark - 1).allowsHitTesting(false)
                        }
                        if hovering && trim == nil && margin >= handle + 61 {
                            JunctionNudge(label: start ? "本球起点" : "本球终点", time: edge, original: origin,
                                          limits: allowed, step: model.frameStep, visible: true) { value in
                                commit(start, to: value)
                            }
                            .background(.white).offset(x: start ? 0 : width - 61)
                        }
                    }
                }
            }
            .frame(width: width, height: 34, alignment: .leading)
        }
        .frame(minWidth: 132).frame(height: 34)
    }

    private func commit(_ start: Bool, to time: Double) {
        guard model.selection == clip, model.editRallyBoundary(start: start, to: time,
                for: clip.id, previewAfterDrag: true) != nil else { return }
        if original == nil { original = AnalysisRange(start: clip.start, end: clip.end) }
    }

    private func edgeHandle(_ start: Bool, edge: Double, allowed: ClosedRange<Double>,
                            scale: Double, width: CGFloat) -> some View {
        let active = trim?.start == start
        return Text(start ? "‹ 起" : "终 ›").font(.caption.bold())
            .foregroundStyle(active ? accent : gold)
            .frame(width: width, height: 25)
            .background(active ? gold : accent, in: RoundedRectangle(cornerRadius: 5))
            .frame(height: 34)
            .modifier(JunctionHandle(model: model, origin: edge, limits: allowed, scale: scale,
                scrub: { motion in
                    trim = motion.map { (start, $0) }
                    trimmingID = motion == nil ? nil : clip.id
                    if let motion, model.selection == clip {
                        model.seek(to: start ? motion.time : motion.time - 1.0 / 60_000)
                    }
                }, commit: { commit(start, to: $0) }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(start ? "本球起点" : "本球终点")
            .accessibilityValue(stamp(edge))
            .accessibilityAdjustableAction { direction in
                commit(start, to: edge + (direction == .increment ? model.frameStep : -model.frameStep))
            }
    }
}

private struct JunctionScoreRail: View {
    let model: StudioModel
    let track: StudioModel.JunctionReview.ScoreTrack
    let label: String
    var sourceClock = false
    var originalTime: Double?
    var relativeTo: Double?
    let commit: (Double) -> Void
    @State private var scrubbing: JunctionMotion?
    @State private var hovering = false

    var body: some View {
        let time = scrubbing?.time ?? track.point.time
        let displayTime = relativeTo.map { time - $0 } ?? (sourceClock ? time : model.navigationOffset(at: time))
        let stamp = formatTime(displayTime, precise: true)
        let origin = originalTime ?? track.origin
        let limits = track.range.start...track.latest
        return HStack(spacing: 4) {
            Text("记分 " + stamp).font(.caption.monospacedDigit()).foregroundStyle(accent).fixedSize()
            JunctionNudge(label: label + "记分时间", time: track.point.time, original: origin, limits: limits,
                          step: model.frameStep, visible: hovering && scrubbing == nil, commit: commit)
            GeometryReader { proxy in
                let scale = max(1, proxy.size.width - 32) / (track.latest - track.range.start)
                let x = 16 + (track.target(time) - track.range.start) * scale
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(0.18)).frame(height: 4).padding(.horizontal, 16)
                    Capsule().fill(accent).frame(width: x - 16, height: 4).offset(x: 16)
                    if time != origin, limits.contains(origin) {
                        Image(systemName: "diamond").foregroundStyle(steel).font(.system(size: 14))
                            .position(x: 16 + (origin - track.range.start) * scale, y: 15)
                            .allowsHitTesting(false)
                    }
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 15)).foregroundStyle(gold)
                        .background(Image(systemName: "diamond.fill").font(.system(size: 18)).foregroundStyle(accent))
                        .frame(width: 32, height: 30)
                        .modifier(JunctionHandle(model: model, origin: track.point.time, limits: limits, scale: scale,
                            scrub: { motion in
                                scrubbing = motion
                                if let motion { model.seek(to: motion.time) }
                            }, commit: commit))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label + "，记分时间")
                        .accessibilityValue(stamp)
                        .accessibilityAdjustableAction { direction in
                            commit(track.point.time + (direction == .increment ? model.frameStep : -model.frameStep))
                        }
                        .position(x: x, y: 15)
                }
            }
            .frame(minWidth: 70, minHeight: 30, maxHeight: 30)
        }
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            if let scrubbing { JunctionLoupe(model: model, motion: scrubbing, timeLabel: stamp).offset(y: -34) }
        }
    }
}


private struct SplitPointRow: View {
    let model: StudioModel
    let draft: StudioModel.TwoRallyPreview
    let first: Bool
    let change: (StudioModel.TwoRallyPreview) -> Void

    var body: some View {
        DraftPointRow(model: model, title: first ? "前球补记" : "后球补记",
            track: draft.newScoreTrack(first: first), relativeTo: draft.clip.start,
            record: { winner, player, reason in
                guard model.canScoreSplit(draft, first: first) else { return }
                change(draft.recordingSplitPoint(first: first, winner: winner, player: player, reason: reason))
            }, move: { time in
                let next = draft.movingNewScore(first: first, to: time)
                if next != draft { change(next) }
            }, replay: { change(draft) }, clear: { change(draft.clearingNewScore(first: first)) })
    }
}

// Capture the original draft's callbacks so a stale popover can't edit a different rally.
private struct DraftPointRow: View {
    let model: StudioModel
    let title: String
    let track: StudioModel.JunctionReview.ScoreTrack?
    var sourceClock = false
    var relativeTo: Double?
    let record: (MatchSide, MatchSide, StrokeReview?) -> Void
    let move: (Double) -> Void
    let replay: () -> Void
    let clear: () -> Void

    private struct Choice: Identifiable {
        let id = UUID()
        let winner: MatchSide
        let player: MatchSide
        let record: (MatchSide, MatchSide, StrokeReview?) -> Void
    }
    @State private var editing: Choice?

    private func name(_ side: MatchSide) -> String {
        model.scoreboard.lineupName(side, in: model.reviewGame)
    }

    private func choose(_ side: MatchSide) {
        model.pausePlayback()
        editing = Choice(winner: side, player: model.scoreboard.markedPlayer ?? side.opposite, record: record)
    }

    private func editor(_ choice: Choice) -> some View {
        let winner = choice.winner
        let player = choice.player
        let existing = track?.point
        func finish(_ reason: StrokeReview?) {
            editing = nil
            guard player == (model.scoreboard.markedPlayer ?? winner.opposite) else { return }
            choice.record(winner, player, reason)
        }
        return RallyReasonEditor(number: "", winner: winner,
            existing: existing?.winner == winner ? existing?.strokeReviews?[player.rawValue] : nil,
            player: player, name: name(player), ranked: model.reasonFrequency.ranked(won: player == winner),
            scoreOnly: { finish(nil) }, save: { finish($0) }, close: { editing = nil }, draftLabel: title)
    }

    private func scoreButton(_ side: MatchSide) -> some View {
        let text = name(side) + " +1"
        let selected = track?.point.winner == side
        return Button(text) { choose(side) }
            .buttonStyle(RallyReviewButtonStyle(emphasized: selected, guidance: !selected && side == .right))
            .frame(minWidth: 65, maxWidth: 105)
            .accessibilityLabel(title + "，" + text)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("选得失分原因和正反手，或只记分。确认后一起保存")
    }

    private func reasonButton(_ point: PointAward) -> some View {
        let player = model.scoreboard.markedPlayer ?? point.winner.opposite
        let entry = point.strokeReviews?[player.rawValue]
        let label = entry.map { (player == point.winner ? "得 · " : "失 · ") + ($0.reasonLabel ?? $0.stroke.pickerTitle) } ?? "补原因"
        return Button(label) { choose(point.winner) }
            .buttonStyle(.bordered).lineLimit(1)
            .accessibilityLabel(title + "，" + label)
            .help(name(player) + " · " + label + "，点此修改")
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.callout.bold()).foregroundStyle(accent).fixedSize()
            scoreButton(.left)
            scoreButton(.right)
            if let track {
                reasonButton(track.point)
                JunctionScoreRail(model: model, track: track, label: title,
                                  sourceClock: sourceClock, relativeTo: relativeTo, commit: move)
                Button("看记分", action: replay).accessibilityLabel(title + "，看记分")
                Button("清除", action: clear)
                    .accessibilityLabel(title + "，清除").help("只清除这球的补记草稿")
            } else {
                Text("可选").font(.caption).foregroundStyle(steel)
                Spacer(minLength: 0)
            }
        }
        .controlSize(.small)
        .popover(item: $editing, arrowEdge: .top) { editor($0) }
    }
}

private struct PreviewServerControl: View {
    let board: Scoreboard
    let game: GameMark
    let clip: Rally
    let turn: Scoreboard.ServiceTurn?
    let label: String
    let changeServer: (MatchSide?, Bool) -> Void

    private func name(_ side: MatchSide) -> String { board.lineupName(side, in: game) }

    private var serviceRule: RaceService { board.serviceRule(for: game) }

    @ViewBuilder private var serverChoices: some View {
        Section(serviceRule == .manual ? "只改本球" : "从本球起 · " + serviceRule.label) {
            ForEach([MatchSide.left, .right], id: \.self) { side in
                Button(name(side) + "发球") { changeServer(side, false) }
            }
        }
        if serviceRule.rawValue > 1 {
            Section("本轮最后一发 · 下一球换人") {
                ForEach([MatchSide.left, .right], id: \.self) { side in
                    Button(name(side) + "发最后一球") { changeServer(side, true) }
                }
            }
        }
        if turn?.supersedesEarlierEdit != true, clip.serverOverride != nil || clip.serveReceiveNote?.server != nil {
            Button("取消这次更正") { changeServer(nil, false) }
        }
    }

    private func serverButton(_ turn: Scoreboard.ServiceTurn) -> some View {
        let server = name(turn.player)
        let order: Int? = serviceRule.rawValue > 1 ? turn.numberInRun : nil
        let detail = order.map { "第 \($0) 发" } ?? ""
        let title = "\(server)发球 \(detail)"
        let hint = serviceRule == .manual ? "只改本球" : "从这球起" + serviceRule.label
        let help = "\(title) · 双击换成\(name(turn.player.opposite))，\(hint)。右键查看更多选项"
        return DoubleClickButton { changeServer(turn.player.opposite, false) } label: {
            HStack(spacing: 2) {
                ServicePaddle()
                Text(server).lineLimit(1).truncationMode(.middle)
                Text(detail.isEmpty ? "发球" : detail).foregroundStyle(steel).fixedSize()
            }
            .font(.caption.weight(.semibold)).foregroundStyle(accent)
            .padding(.horizontal, 5).frame(height: 25)
            .background(gold.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(label)，\(title)"))
        .help(help)
        .contextMenu { serverChoices }
    }

    @ViewBuilder var body: some View {
        if let turn {
            serverButton(turn)
        } else {
            Menu("选发球人") { serverChoices }
                .controlSize(.small)
                .accessibilityLabel(label + "，选发球人")
        }
    }

}

private struct JunctionPointControl: View {
    let model: StudioModel
    let pair: StudioModel.TwoRallyPreview
    let clip: Rally
    let number: Int
    let first: Bool
    let turn: Scoreboard.ServiceTurn?
    let endScore: Scoreboard.RallyEndScore
    let track: StudioModel.JunctionReview.ScoreTrack?
    let moveScore: (StudioModel.JunctionReview.ScoreTrack, Double) -> Void
    let playing: Bool
    let play: () -> Void
    let changeServer: (MatchSide?, Bool) -> Void
    let reverseWinner: (PointAward) -> Void
    let save: (StudioModel.TwoRallyPreview, PicturePointDraft, StrokeReview?) -> Void

    private struct Choice: Identifiable {
        let pair: StudioModel.TwoRallyPreview
        let draft: PicturePointDraft
        var id: UUID { draft.clipID }
    }
    @State private var editing: Choice?

    private var label: String { (first ? "前球 " : "后球 ") + String(number) }
    private var point: PointAward? { first ? pair.award : pair.followingAward }
    private func name(_ side: MatchSide) -> String {
        model.scoreboard.lineupName(side, in: model.reviewGame)
    }

    private func choose(_ winner: MatchSide) {
        model.pausePlayback()
        let player = model.scoreboard.markedPlayer ?? winner.opposite
        editing = Choice(pair: pair, draft: PicturePointDraft(clipID: clip.id, winner: winner, player: player))
    }

    private func winnerButton(_ side: MatchSide) -> some View {
        let title = name(side) + " +1"
        return Button(title) { choose(side) }
            .buttonStyle(RallyReviewButtonStyle(emphasized: side == .left, guidance: side == .right))
            .accessibilityLabel(label + "，" + title)
            .help("选得失分原因和手位，或只记分")
    }

    private func recorded(_ point: PointAward) -> some View {
        let player = model.pointReasonPlayer(for: point)
        let entry = point.strokeReviews?[player.rawValue]
        let note = entry.map { $0.reasonLabel ?? $0.stroke.pickerTitle } ?? "补原因"
        let winner = name(point.winner) + " +1"
        let action = (point.winner == player ? "得 · " : "失 · ") + note
        return Button { choose(point.winner) } label: {
            HStack(spacing: 5) {
                Text(winner).fontWeight(.semibold).foregroundStyle(point.winner == .left ? accent : amberInk)
                Text(action).foregroundStyle(steel)
                Image(systemName: "pencil")
            }
            .lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(RallyReviewButtonStyle())
        .accessibilityLabel(label + "，" + winner + "，" + action)
        .help(winner + "，" + name(player) + action + "。只改原因和手位，保留原记分时间")
    }

    private func editor(_ choice: Choice) -> some View {
        let draft = choice.draft
        let existing = first ? choice.pair.award : choice.pair.followingAward
        func finish(_ entry: StrokeReview?) {
            editing = nil
            save(choice.pair, draft, entry)
        }
        return RallyReasonEditor(number: String(number), winner: draft.winner,
            existing: existing?.winner == draft.winner ? existing?.strokeReviews?[draft.player.rawValue] : nil,
            player: draft.player, name: name(draft.player), ranked: model.reasonFrequency.ranked(won: draft.won),
            scoreOnly: existing?.automatic == false ? nil : { finish(nil) },
            save: { finish($0) }, close: { editing = nil })
    }

    private var scoreLabel: String {
        switch endScore.status {
        case .recorded: "球后比分"
        case .missing: "未记分"
        case .pending: "待确认"
        case .letServe: "重发球"
        case .nonPoint: "不计分"
        }
    }

    private var resultRow: some View {
        let left = name(endScore.first)
        let right = name(endScore.first.opposite)
        let pending = endScore.status == .missing || endScore.status == .pending
        let summary = "\(label)，\(scoreLabel)，\(left) \(endScore.digits) \(right)"
        return HStack(spacing: 7) {
            Text(scoreLabel)
                .font(.caption.bold()).foregroundStyle(pending ? amberInk : steel)
                .padding(.horizontal, 5).frame(height: 19)
                .background(pending ? gold.opacity(0.32) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .fixedSize()
            Text(left).frame(maxWidth: .infinity, alignment: .trailing)
            Text(endScore.digits)
                .font(.body.bold().monospacedDigit()).foregroundStyle(gold)
                .padding(.horizontal, 8).frame(minWidth: 54, minHeight: 22)
                .background(accent, in: RoundedRectangle(cornerRadius: 5))
                .fixedSize()
            Text(right).frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1).truncationMode(.middle)
        .font(.callout.weight(.semibold)).foregroundStyle(accent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .help(summary + (pending ? "。显示截至本球结束时记分牌上的比分" : ""))
    }

    private func correctionButton(_ point: PointAward) -> some View {
        let target = name(point.winner.opposite)
        return DoubleClickButton { reverseWinner(point) } label: {
            Label("改判", systemImage: "arrow.left.arrow.right")
                .font(.caption.bold()).foregroundStyle(accent)
                .padding(.horizontal, 6).frame(minHeight: 23)
                .background(canvas, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("\(label)，改判给\(target)")
        .help("双击改判给\(target)，保留记分时间，清除本球原得失分原因和手位。可撤销")
    }

    private var actions: some View {
        HStack(spacing: 5) {
            Button(action: play) {
                Label(label, systemImage: playing ? "pause.fill" : "play.fill")
                    .font(.callout.bold()).foregroundStyle(accent).frame(minHeight: 25).contentShape(Rectangle())
            }
            .buttonStyle(.plain).fixedSize().help("单独回看第 \(number) 球")
            PreviewServerControl(board: model.scoreboard, game: model.reviewGame, clip: clip,
                                 turn: turn, label: label, changeServer: changeServer)
                .frame(maxWidth: 112).layoutPriority(1)
            if let point, !point.automatic {
                recorded(point)
            } else if model.scoreboard.hasManualPoint(in: clip) {
                Text("已有独立记分点").font(.caption).foregroundStyle(steel).frame(maxWidth: .infinity)
            } else {
                winnerButton(.left)
                winnerButton(.right)
            }
        }
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 5) {
                resultRow
                if let point, !point.automatic { correctionButton(point) }
            }
            actions
            if let track {
                JunctionScoreRail(model: model, track: track, label: label) { moveScore(track, $0) }
            }
        }
        .frame(maxWidth: .infinity)
        .popover(item: $editing, arrowEdge: .top) { editor($0) }
    }
}

private struct RallyReasonEditor: View {
    let number: String
    let winner: MatchSide
    let existing: StrokeReview?
    let player: MatchSide
    let name: String
    let ranked: [StrokeReview]
    let scoreOnly: (() -> Void)?
    let save: (StrokeReview) -> Void
    let close: () -> Void
    @AppStorage("review.reasonPins.v1") private var pins = Data()

    private var won: Bool { winner == player }
    var draftLabel: String? = nil
    private var title: String { (draftLabel ?? ("第" + number + "球")) + " · " + name + (won ? "得分" : "失分") }

    private var choices: [StrokeReview] {
        var entries = ReasonPins(data: pins).entries(won: won, side: winner, ranked: ranked)
        if let existing, existing.complete(won: won) {
            let current = StrokeReview(stroke: existing.stroke, scenario: existing.mainScenario)
            entries.removeAll { $0 == current }
            entries.insert(current, at: 0)
        }
        return entries
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                if let scoreOnly {
                    Button("只记分", action: scoreOnly).fixedSize().controlSize(.small)
                }
                AllReasonsButton(won: won, ranked: ranked, title: title, choose: save)
                Button(action: close) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).accessibilityLabel("取消")
            }
            ForEach(choices, id: \.self) { entry in
                let current = existing?.stroke == entry.stroke && existing?.mainScenario == entry.mainScenario
                ReasonChoice(entry: entry, label: entry.padTitle, current: current,
                             hand: current ? existing?.recordedPosition : nil, choose: save)
            }
            Text(draftLabel == nil ? "点原因可只记原因，点正手或反手一起记" : "点原因或旁边的正反手，确认后一起保存").font(.caption).foregroundStyle(steel)
        }
        .font(.callout).foregroundStyle(accent).frame(width: 322, height: CGFloat(choices.count * 37 + 44))
        .padding(10).background(panel)
    }
}

// A preview is never a selected winner. Keep the score rail and the video
// stationary, including while the pointer crosses into the full catalog.
private struct PictureReasonMenu: View {
    let draft: PicturePointDraft
    let pinned: Bool
    let overButton: Bool
    let winner: String
    let player: String
    let ranked: [StrokeReview]
    let existing: StrokeReview?
    var sides: [(MatchSide, String)] = []
    var browse: ((MatchSide) -> Void)? = nil
    var scoreOnly: (() -> Void)? = nil
    let close: () -> Void
    let save: (StrokeReview) -> Void
    @AppStorage("review.reasonPins.v1") private var pins = Data()
    @State private var inside = false
    @State private var catalog = false

    private var away: Bool { !pinned && !overButton && !inside && !catalog }
    private var title: String { winner + " +1" + (draft.won ? "" : " · " + player + "失分") }

    private func choose(_ entry: StrokeReview) {
        save(entry.recordedPosition == nil ? entry.atPosition(existing?.recordedPosition) : entry)
    }

    private func row(_ entry: StrokeReview, current: Bool) -> some View {
        let label = entry.mainScenario.map { entry.stageLabel + " · " + ReviewStroke.sceneLabel($0) }
        return ReasonChoice(entry: entry, label: label ?? entry.padTitle, current: current,
                            hand: current ? existing?.recordedPosition : nil, choose: choose,
                            clearHand: { if let existing { save(existing.clearingPosition()) } })
    }

    var body: some View {
        let choices = ReasonPins(data: pins).entries(won: draft.won, side: draft.winner, ranked: ranked)
        VStack(spacing: 4) {
            if let browse, sides.count == 2 {
                HStack(spacing: 4) {
                    ForEach(sides, id: \.0) { side, name in
                        let active = draft.winner == side
                        Button { browse(side) } label: {
                            Text(name + "得分")
                                .font(.callout.bold()).lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .foregroundStyle(active ? gold : accent)
                                .background(active ? accent : canvas, in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 && !active { browse(side) } }
                    }
                }
            }
            HStack(spacing: 6) {
                Text(title).font(.callout.bold()).lineLimit(1).help(title)
                Spacer(minLength: 0)
                if let scoreOnly {
                    Button(action: scoreOnly) {
                        Text("只记分").font(.callout.bold()).foregroundStyle(Color.white)
                            .frame(width: 58, height: 29)
                            .background(accent, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ReasonClickStyle())
                    .accessibilityLabel("只记分，" + winner + "得分，进入下一球")
                    .help("给" + winner + "记一分并进入下一球，不自动填原因和手位")
                }
                AllReasonsButton(won: draft.won, ranked: ranked, title: title,
                                 visibilityChanged: { catalog = $0 }, choose: choose)
                Button(action: close) { Image(systemName: "xmark").frame(width: 24, height: 26) }
                    .buttonStyle(.plain).accessibilityLabel("关闭快捷原因")
            }
            if let existing, existing.complete(won: draft.won),
               !choices.contains(where: { $0.stroke == existing.stroke && $0.mainScenario == existing.mainScenario }) {
                row(existing.clearingPosition(), current: true)
            }
            ForEach(choices.indices, id: \.self) { i in
                let entry = choices[i]
                row(entry, current: existing?.stroke == entry.stroke && existing?.mainScenario == entry.mainScenario)
                    .contextMenu {
                        ReasonPinAction(index: i, won: draft.won, side: draft.winner, ranked: ranked)
                    }
            }
        }
        .foregroundStyle(accent).padding(8).frame(width: 304)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(panel)
                .shadow(color: .black.opacity(0.16), radius: 7, y: 2)
        }
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(line).allowsHitTesting(false) }
        .padding(.bottom, 3).contentShape(Rectangle())
        .onHover { inside = $0 }
        .task(id: away) {
            guard away else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if away { close() }
        }
    }
}

// Reserve each control group independently so a score, a longer name or an
// autoplay filter cannot move Play under the pointer.
private struct PictureRailLayout {
    static let height: CGFloat = 48
    static let secondary = Color(red: 0.82, green: 0.88, blue: 0.95)
    let width: CGFloat
    var compact: Bool { width < 700 }
    var tight: Bool { width < 580 }
    var spacing: CGFloat { tight ? 2 : compact ? 4 : 6 }
    var inset: CGFloat { tight ? 6 : compact ? 10 : 17 }
    var playerWidth: CGFloat { tight ? 73 : compact ? 86 : 103 }
    var reasonWidth: CGFloat { tight ? 42 : compact ? 50 : 64 }
    var navWidth: CGFloat { tight ? 26 : compact ? 29 : 34 }
    var playSize: CGFloat { tight ? 32 : compact ? 34 : 38 }

    var separator: some View {
        Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 21)
            .frame(maxWidth: .infinity)
    }
}

private struct PictureStars: View {
    let model: StudioModel
    let clip: Rally
    let compact: Bool

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...2, id: \.self) { level in
                let active = clip.highlightStars == level
                let title = level == 1 ? "精彩" : "非常精彩"
                Button {
                    guard model.pictureRally?.id == clip.id else { return }
                    model.togglePictureHighlight(clip.id, double: level == 2)
                } label: {
                    HStack(spacing: 0) {
                        ForEach(0..<level, id: \.self) { _ in
                            Image(systemName: active ? "star.fill" : "star")
                        }
                    }
                    .font(.system(size: compact ? 11 : 14, weight: .medium))
                    .foregroundStyle(active ? gold : PictureRailLayout.secondary)
                    .frame(width: (compact ? 14 : 20) + CGFloat(level) * (compact ? 11 : 14), height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
                .help(active ? "取消精彩标记，保留成片勾选" : "标为" + title + "，加入精彩球库")
            }
        }
        .disabled(clip.excludedAsDuplicate)
    }
}

private struct PictureScoreButton: View {
    let model: StudioModel
    let clip: Rally
    let side: MatchSide
    let turn: Scoreboard.ServiceTurn?
    let number: Int
    let canScore: Bool
    let winner: MatchSide?
    let compact: Bool
    let score: () -> Void
    let preview: (Bool) -> Void
    let showingPreview: Bool
    let correct: (PointAward) -> Void

    private var name: String { model.scoreboard.lineupName(side, in: model.reviewGame) }
    private var selected: Bool { winner == side }
    private var switching: Bool { winner != nil && !selected }
    private var serving: Bool { turn?.player == side }
    private var rule: RaceService { model.scoreboard.serviceRule(for: model.reviewGame) }
    private var confirmedServer: Bool { serving && turn?.isConfirmed(for: clip) == true }

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var overScore = false
    @State private var overPaddle = false

    private func scoreLabel(filled: Bool) -> some View {
        let idle = contrast == .increased ? 0.8 : 0.46
        return Text("+1").font(.system(size: compact ? 14 : 16, weight: .bold))
            .frame(width: compact ? 28 : 35, height: 30)
            .foregroundStyle(Color.white.opacity(filled || overScore ? 1 : idle))
            .background(filled ? pointRed : overScore ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
    }

    private var serveStatus: String {
        let status = confirmedServer ? "发球已确认" : "发球待确认"
        if let order = turn?.numberInRun, rule.rawValue > 1 {
            return name + status + " · 第\(order)发"
        }
        return name + status
    }

    private var paddle: some View {
        ServicePaddle(outline: serving ? gold : PictureRailLayout.secondary, fill: serving ? gold : Color.clear)
            .scaleEffect(serving ? 1.14 : 1)
            .opacity(serving || overPaddle || contrast == .increased ? 1 : 0.52)
            .frame(width: compact ? 21 : 25, height: 30)
            .background(Color.white.opacity(overPaddle ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }

    private var serviceButton: some View {
        let title = serving ? serveStatus : name + "发球"
        return Group {
            if turn == nil {
                Button { _ = model.setPictureServer(side, for: clip) } label: { paddle }
            } else {
                DoubleClickButton { _ = model.setPictureServer(side, for: clip) } label: { paddle }
            }
        }
        .disabled(winner != nil)
        .onHover { overPaddle = $0 }
        .accessibilityLabel("第\(number)球，\(title)")
        .help((turn == nil ? "指定" : confirmedServer ? "" : serving ? "双击确认" : "双击换成") + title + " · 右键更多选项")
        .contextMenu {
            RallyServerMenu(model: model, game: model.reviewGame, clip: clip, turn: turn).choices
        }
    }

    @ViewBuilder private var scoreButton: some View {
        if canScore {
            Button {
                score()
            } label: {
                scoreLabel(filled: selected)
            }
            .accessibilityLabel((switching ? "改选" : "选择") + name + "得分")
            .help("悬停后点原因，直接记分。单击 +1 可先选人")
            .onHover(perform: preview)
            .overlay(alignment: .top) {
                if showingPreview {
                    Image(systemName: "arrowtriangle.down.fill").font(.caption)
                        .foregroundStyle(gold).allowsHitTesting(false)
                }
            }
        } else if let point = model.scoreboard.award(for: clip), !point.automatic {
            let scored = point.winner == side
            DoubleClickButton {
                if !scored { correct(point) }
            } label: {
                scoreLabel(filled: scored)
            }
            .id(point.id)
            .accessibilityLabel(scored ? "第\(number)球，\(name)已得分" : "第\(number)球，改判给\(name)")
            .accessibilityAddTraits(scored ? .isSelected : [])
            .help(scored ? name + "已得分，双击另一方的 +1 可改判" :
                  "双击改判给\(name)，保留记分时间，清除本球原得失分原因和手位。可撤销")
        } else {
            scoreLabel(filled: false).opacity(0.45).accessibilityLabel("已有记分记录")
        }
    }

    var body: some View {
        HStack(spacing: compact ? 1 : 3) {
            serviceButton
            Text(name).font(.system(size: compact ? 12 : 14, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 30)
                .help(name)
            scoreButton
                .onHover { overScore = $0 }
        }
        .id(clip.id)
        .buttonStyle(.plain).foregroundStyle(Color.white)
    }
}

private struct PointButton: View {
    let side: MatchSide
    let name: String
    let action: () -> Void

    private var hint: String {
        let key = side == .left ? "（J）" : "（K）"
        return "确认" + name + "得分，自动播放下一项" + key
    }

    var body: some View {
        let title = name + " +1"
        return Button(action: action) {
            Text(title).lineLimit(1).minimumScaleFactor(0.75).fontWeight(.bold)
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(side == .left ? Color.white : accent)
                .background(side == .left ? accent : gold, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(hint)
    }
}

private struct NonPointMenu: View {
    @ObservedObject var model: StudioModel
    let clip: Rally
    let skip: () -> Void

    var body: some View {
        Menu("不计分") {
            Button("发球擦网重发") {
                guard model.selection == clip, model.isPadCandidate(clip) else { return }
                model.markServiceLet(clip)
                skip()
            }
            Button("非回合 · 排除") {
                guard model.selection == clip, model.isPadCandidate(clip), !clip.keepsTimingOnAnalysis else { return }
                model.excludeDuplicate(clip)
                skip()
            }.disabled(clip.keepsTimingOnAnalysis)
        }.fixedSize()
    }
}

private struct QuickPointPanel: View {
    @ObservedObject var model: StudioModel
    let clip: Rally
    let remaining: Int
    let score: (MatchSide, StrokeReview?) -> Void
    let skip: () -> Void
    let close: () -> Void
    @Binding var position: ReviewStroke.CourtPosition?
    @Binding var customizing: Bool
    @Binding var compact: Bool
    @Binding var pinned: Bool
    var reasonsOnly = false
    var guided = false
    var floating = false
    @AppStorage("review.reasonPins.v1") private var saved = Data()
    @State private var picker: Choice?

    private struct Choice: Identifiable {
        let id = UUID()
        let side: MatchSide
        let slot: Int
    }

    private var board: Scoreboard { model.scoreboard }
    private var game: GameMark { model.reviewGame }
    private func name(_ side: MatchSide) -> String { board.lineupName(side, in: game) }
    private func won(_ side: MatchSide) -> Bool { board.markedPlayer == side }

    var body: some View {
        let clips = model.rallies(in: game)
        let turn = board.serviceTurns(in: clips)[clip.id]
        let number = (clips.firstIndex(where: { $0.id == clip.id }) ?? 0) + 1
        let locked = reasonsOnly ? board.award(for: clip)?.winner : nil
        return VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            HStack(spacing: 5) {
                Text("第 \(number) 球").font(.headline).fixedSize()
                if compact && !reasonsOnly {
                    RallyServerMenu(model: model, game: game, clip: clip, turn: turn)
                        .font(.caption).lineLimit(1)
                } else if !guided && !floating {
                    Text("待判 \(remaining)").foregroundStyle(steel).lineLimit(1)
                }
                Spacer(minLength: 1)
                if compact && !reasonsOnly { nonPoint }
                if floating {
                    Toggle(isOn: $pinned) {
                        Label("连判", systemImage: pinned ? "pin.fill" : "pin")
                    }
                    .toggleStyle(.button).fixedSize()
                    .accessibilityLabel("固定面板连续判分")
                    .help(pinned ? "已固定。再点一次，判分后自动收起面板" : "固定面板，判完一球后在原位继续判下一球")
                }
                Button(floating ? "编辑" : "完整编辑", action: close).help("打开完整回合编辑")
                if !compact { skipButton }
            }
            if !compact { playbackRow }
            if let locked {
                Label(name(locked) + "已得分 · 只补原因", systemImage: "lock.fill").foregroundStyle(accent)
            } else {
                if !compact {
                    HStack(spacing: 6) {
                        RallyServerMenu(model: model, game: game, clip: clip, turn: turn)
                        Spacer(minLength: 1)
                        Text(board.serviceRule(for: game).label).foregroundStyle(steel)
                    }.font(.caption).lineLimit(1)
                }
                suggestionRow
                HStack(spacing: 6) {
                    pointButton(.left)
                    pointButton(.right)
                }
            }
            if compact { playbackRow }
            HStack(spacing: 4) {
                Text(board.markedPlayer.map { name($0) + "击球位" } ?? "失分方位置")
                    .lineLimit(1).font(.caption)
                Spacer(minLength: 1)
                ForEach(ReviewStroke.CourtPosition.allCases, id: \.self) { p in
                    Button(p.rawValue) { position = position == p ? nil : p }
                        .buttonStyle(RallyReviewButtonStyle(emphasized: position == p)).fixedSize()
                }
                Toggle("紧凑", isOn: $compact).toggleStyle(.button).fixedSize()
                    .help("在常用原因旁显示正手和反手按钮，点一次同时记录原因和击球位")
                Button { customizing.toggle() } label: {
                    Image(systemName: customizing ? "checkmark" : "slider.horizontal.3")
                }.help(customizing ? "完成设置" : "更换常用原因，按位置固定")
            }
            if customizing { Text("点选要更换的位置，不会记分").font(.caption.bold()).foregroundStyle(amberInk) }
            HStack(alignment: .top, spacing: 6) {
                if let locked { column(locked) }
                else {
                    column(.left)
                    column(.right)
                }
            }
            if !customizing && !compact {
                Text(reasonsOnly ? "点原因补标 · 保留原记分" : "点姓名记分，点原因可同时记分和标注")
                    .foregroundStyle(steel).font(.caption2).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .padding(8).controlSize(.small)
        .popover(item: $picker) { request in
            ReasonCatalog(won: won(request.side), ranked: model.reasonFrequency.ranked(won: won(request.side)),
                          title: "更换常用原因", offersHand: false) { entry in
                picker = nil
                var pins = ReasonPins(data: saved)
                pins.replace(request.slot, with: entry, won: won(request.side), side: request.side,
                             ranked: model.reasonFrequency.ranked(won: won(request.side)))
                saved = pins.data
                customizing = false
            }
        }
    }

    private var nonPoint: some View {
        NonPointMenu(model: model, clip: clip, skip: skip)
    }

    private var skipButton: some View {
        Button("稍后", action: skip).help("跳过本球，保留待核对状态（G）")
    }

    private var playbackRow: some View {
        HStack(spacing: 5) {
            Button("看末拍") { model.previewFinish(clip) }.help("回看本球最后几拍（R）")
            Button("慢放末拍") { model.previewFinish(clip, rate: 0.5) }.help("以半速回看最后几拍（T）")
            Button("看整球") { model.preview(clip) }.help("从本球起点播到结束（Y）")
            Spacer(minLength: 1)
            if compact { skipButton }
            else if !reasonsOnly { nonPoint }
        }
    }

    @ViewBuilder private var suggestionRow: some View {
        if let proposed = model.padSuggestion(for: clip) {
            let detail = proposed.reason.map { " · " + $0.padTitle } ?? ""
            Button {
                guard !customizing, let fresh = model.padSuggestion(for: clip),
                      fresh.winner == proposed.winner, fresh.reason == proposed.reason else { return }
                if let reason = fresh.reason { apply(reason, to: fresh.winner) }
                else { score(fresh.winner, nil) }
            } label: {
                HStack(spacing: 4) {
                    Text("建议 " + name(proposed.winner) + " +1" + detail).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("确认").foregroundStyle(accent).fixedSize()
                }.font(.caption.bold()).padding(.horizontal, 7).frame(height: 26)
                    .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(customizing).help("采纳建议，" + name(proposed.winner) + "得分" + detail + "（回车）")
        } else {
            Text(model.hasConflictingWinnerSuggestion(for: clip) ? "得分证据冲突，请看整球" :
                    (model.needsRallyConfirmation(clip) || clip.reviewSuggestion?.restart != nil ? "剪点存疑，请先看整球" : "请选择得分方，或直接点下方原因"))
                .font(.caption).lineLimit(1).foregroundStyle(steel).frame(height: 26)
        }
    }

    private func pointButton(_ side: MatchSide) -> some View {
        PointButton(side: side, name: name(side)) { score(side, nil) }.disabled(customizing)
    }

    private func apply(_ entry: StrokeReview, to side: MatchSide) {
        score(side, entry.atPosition(entry.recordedPosition ?? position))
    }

    private func positionButtons(_ entry: StrokeReview, _ side: MatchSide) -> some View {
        ForEach(ReviewStroke.CourtPosition.allCases, id: \.self) { hand in
            let label = name(side) + "得分 · " + entry.padTitle + " · " + hand.rawValue
            Button {
                score(side, entry.atPosition(hand))
            } label: {
                Text(hand == .forehand ? "正手" : "反手")
                    .font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.9)
                    .foregroundStyle(side == .left ? accent : amberInk)
                    .frame(width: 26, height: 27)
                    .background(side == .left ? Color.blue.opacity(0.16) : gold.opacity(0.42),
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(label).help(label)
        }
    }

    private func column(_ side: MatchSide) -> some View {
        let ranked = model.reasonFrequency.ranked(won: won(side))
        let list = ReasonPins(data: saved).entries(won: won(side), side: side, ranked: ranked)
        return VStack(spacing: 4) {
            ForEach(list.indices, id: \.self) { i in
                let entry = list[i]
                let split = compact && !customizing && entry.mainScenario.map(ReviewStroke.supportsPosition) == true
                HStack(spacing: 2) {
                    if split && side == .right { positionButtons(entry, side) }
                    Button {
                        if customizing { picker = Choice(side: side, slot: i) }
                        else { apply(entry, to: side) }
                    } label: {
                        HStack(spacing: 2) {
                            if customizing { Image(systemName: "pencil") }
                            ReasonButtonTitle(title: entry.padTitle)
                        }.font(.caption.weight(.medium)).padding(.horizontal, 2)
                            .frame(maxWidth: .infinity, minHeight: 27)
                            .background(side == .left ? Color.blue.opacity(0.09) : gold.opacity(0.24),
                                        in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .contextMenu {
                        ReasonPinAction(index: i, won: won(side), side: side, ranked: ranked)
                    }
                    .help(customizing ? "更换这项常用原因" :
                              (reasonsOnly ? "只补原因" : name(side) + "得分") + " · " + entry.stroke.rawValue + " · " + entry.padTitle)
                    if split && side == .left { positionButtons(entry, side) }
                }
            }
            if !customizing {
                AllReasonsButton(won: won(side), ranked: ranked,
                                 title: name(side) + (reasonsOnly ? " · 只补原因" : " +1")) { entry in
                    apply(entry, to: side)
                }
            }
        }.frame(maxWidth: .infinity)
    }
}

private extension StrokeReview {
    var padTitle: String {
        guard let scenario else { return stroke.pickerTitle }
        let scene = ReviewStroke.sceneLabel(scenario)
        return [.third, .fourth, .later].contains(stroke) ? stroke.pickerTitle + " · " + scene : scene
    }

}

private struct ReasonButtonTitle: View {
    let title: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(title).lineLimit(1).fixedSize()
            Text(title.replacingOccurrences(of: " · ", with: "\n"))
                .font(.caption.weight(.medium)).lineLimit(2).minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
        }
    }
}

private struct ReasonPinAction: View {
    let index: Int
    let won: Bool
    let side: MatchSide
    let ranked: [StrokeReview]
    @AppStorage("review.reasonPins.v1") private var saved = Data()

    var body: some View {
        let pins = ReasonPins(data: saved)
        let fixed = pins.isFixed(index, won: won, side: side)
        return Button(fixed ? "取消固定，按频率排序" : "固定在此位置") {
            var updated = pins
            if fixed {
                updated.unpin(index, won: won, side: side)
            } else {
                let entry = pins.entries(won: won, side: side, ranked: ranked)[index]
                updated.replace(index, with: entry, won: won, side: side, ranked: ranked)
            }
            saved = updated.data
        }
    }
}

// Hover can reveal hand controls under the pointer. Commit only a complete
// press and release on the same visible target, never a drag across choices.
private struct ReasonClickStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Target(configuration: configuration)
    }

    private struct Target: View {
        let configuration: PrimitiveButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @GestureState private var cancelled = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .overlay {
                    GeometryReader { geometry in
                        let bounds = CGRect(origin: .zero, size: geometry.size)
                        Color.clear.contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .updating($cancelled) { value, invalid, _ in
                                    if !isClick(value, in: bounds) { invalid = true }
                                }
                                .onEnded { value in
                                    guard enabled, !cancelled, isClick(value, in: bounds) else { return }
                                    configuration.trigger()
                                })
                    }
                }
                .accessibilityAction { if enabled { configuration.trigger() } }
        }

        private func isClick(_ value: DragGesture.Value, in bounds: CGRect) -> Bool {
            bounds.contains(value.startLocation) && bounds.contains(value.location) &&
                hypot(value.translation.width, value.translation.height) <= 5
        }
    }
}

// Only the final click writes a reason. Pointer movement is navigation only.
private struct ReasonChoice: View {
    let entry: StrokeReview
    let label: String
    var current = false
    var hand: ReviewStroke.CourtPosition?
    var offersHand = true
    let choose: (StrokeReview) -> Void
    var clearHand: (() -> Void)? = nil
    @State private var hovering = false

    private var canMark: Bool {
        offersHand && entry.mainScenario.map(ReviewStroke.supportsPosition) == true
    }

    var body: some View {
        HStack(spacing: 2) {
            Button { choose(entry) } label: {
                HStack(spacing: 3) {
                    if current { Image(systemName: "checkmark").font(.caption.bold()) }
                    ReasonButtonTitle(title: label)
                    Spacer(minLength: 0)
                }
                .font(.callout.weight(.medium))
                .padding(.leading, 6).padding(.trailing, 4)
                .frame(maxWidth: .infinity, minHeight: 29).contentShape(Rectangle())
            }
            .accessibilityLabel(entry.padTitle + "，只记原因")
            if canMark {
                ForEach(ReviewStroke.CourtPosition.allCases, id: \.self) { position in
                    Button {
                        if hand == position, let clearHand { clearHand() }
                        else { choose(entry.atPosition(position)) }
                    } label: {
                        Text(position == .forehand ? "正手" : "反手").font(.caption.bold())
                            .foregroundStyle(hand == position ? Color.white : accent)
                            .frame(width: 32, height: 25)
                            .background(hand == position ? accent : panel, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .help(hand == position && clearHand != nil ? "清除手位，保留原因" : entry.padTitle + " · " + position.rawValue)
                    .accessibilityLabel(entry.padTitle + "，" + position.rawValue)
                }
            }
        }
        .buttonStyle(ReasonClickStyle()).foregroundStyle(accent)
        .padding(.trailing, 2).frame(height: 29)
        .background(hovering || current ? studioBlue.opacity(0.13) : canvas, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .id(entry)
    }
}

private struct AllReasonsButton: View {
    let won: Bool
    let ranked: [StrokeReview]
    let title: String
    var visibilityChanged: ((Bool) -> Void)? = nil
    let choose: (StrokeReview) -> Void
    @State private var showing = false
    @State private var hovering = false
    @State private var inside = false
    @State private var pinned = false

    var body: some View {
        Button {
            pinned = true
            showing = true
        } label: {
            HStack(spacing: 3) {
                Text("全部").font(.callout.bold())
                Image(systemName: "chevron.right").font(.caption2)
            }
            .foregroundStyle(accent).frame(width: 54, height: 29)
            .background(studioBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("全部原因")
        .onChange(of: showing) { _, value in visibilityChanged?(value) }
        .onHover { hovering = $0 }
        .task(id: hovering) {
            guard hovering, !showing else { return }
            try? await Task.sleep(for: .milliseconds(160))
            if !Task.isCancelled && hovering { showing = true }
        }
        .popover(isPresented: $showing) {
            ReasonCatalog(won: won, ranked: ranked, title: title) { entry in
                guard showing else { return }
                showing = false
                choose(entry)
            }
            .onHover { inside = $0 }
            .onDisappear { inside = false; pinned = false }
        }
        .task(id: showing && !hovering && !inside && !pinned) {
            guard showing, !hovering, !inside, !pinned else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled && !hovering && !inside && !pinned { showing = false }
        }
    }
}

private struct ReasonCatalog: View {
    let won: Bool
    let ranked: [StrokeReview]
    let title: String
    var offersHand = true
    let choose: (StrokeReview) -> Void
    @State private var query = ""
    @State private var selected: ReviewStroke?

    private var stages: [ReviewStroke] {
        ReviewStroke.stages(won: won).filter { !$0.selectableScenarios(won: won).isEmpty }
    }

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func label(_ entry: StrokeReview) -> String {
        guard let scene = entry.scenario else { return entry.stroke.pickerTitle }
        return scene == "只记拍次" ? scene : ReviewStroke.sceneLabel(scene)
    }

    // Frequency only affects choices within a stage. Never shuffle the stage tabs.
    private func entries(for stage: ReviewStroke) -> [StrokeReview] {
        let options = ReasonPins.catalog(won: won).filter { $0.stroke == stage }
        let common = ranked.filter { options.contains($0) }
        return common + options.filter { !common.contains($0) }
    }

    private func choice(_ entry: StrokeReview) -> some View {
        ReasonChoice(entry: entry, label: label(entry), offersHand: offersHand, choose: choose)
    }

    private func grid(_ entries: [StrokeReview]) -> some View {
        VStack(spacing: 2) {
            ForEach(entries, id: \.self) { choice($0) }
        }
    }

    private var stageList: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button("全部拍次") { selected = nil }
                .buttonStyle(.plain).font(.callout.bold()).padding(.horizontal, 7)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
                .onHover { if $0 { selected = nil } }
            ForEach(stages, id: \.self) { stage in
                let current = stage == selected
                Button { selected = stage } label: {
                    HStack {
                        Text(stage.rawValue).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 7).frame(height: 30)
                    .foregroundStyle(current ? Color.white : accent)
                    .background(current ? accent : canvas, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                .onHover { if $0 { selected = stage } }
            }
            Divider().padding(.vertical, 4)
            grid(ReasonPins.catalog(won: won).filter { $0.scenario == nil })
        }
        .frame(width: 110)
    }

    private var searchResults: some View {
        let matches = ReasonPins.catalog(won: won).filter { entry in
            let text = entry.stageLabel + entry.stroke.rawValue + entry.stroke.pickerTitle + label(entry)
            return search.split(whereSeparator: { $0.isWhitespace }).allSatisfy { text.localizedStandardContains(String($0)) }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if matches.isEmpty { Text("没有匹配的原因").foregroundStyle(steel) }
                ForEach(stages, id: \.self) { stage in
                    let group = search.isEmpty ? entries(for: stage) : matches.filter { $0.stroke == stage }
                    if !group.isEmpty {
                        Text(stage.rawValue).font(.callout.bold()).foregroundStyle(accent)
                        grid(group)
                    }
                }
                grid(matches.filter { $0.scenario == nil })
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.id(search)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(.headline).foregroundStyle(accent).lineLimit(1)
                Spacer()
                TextField("搜索全部拍次和原因", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 174)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            if search.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    stageList
                    Divider()
                    if let selected {
                        ScrollView {
                            grid(entries(for: selected))
                        }.id(selected)
                    } else {
                        searchResults
                    }
                }
            } else {
                searchResults
            }
        }
        .padding(12).frame(width: 426, height: 403, alignment: .topLeading)
        .background(panel)
    }
}

private struct MatchReviewPanel: View {
    @ObservedObject var model: StudioModel
    let reviewCuts: (MatchReviewGame) -> Void
    let reviewPoints: (MatchReviewGame) -> Void
    let close: () -> Void

    var body: some View {
        let reports = model.matchReviewGames()
        let agreed = reports.flatMap(\.agreed)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("复盘结果").font(.title3.weight(.semibold))
                Spacer()
                Button("完成", action: close).keyboardShortcut(.cancelAction)
            }
            if let filled = model.matchReview?.filled, !filled.isEmpty {
                Label("自动记分 \(filled.count) 球 · 已有记分和时间未改动", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(accent)
            }
            if reports.isEmpty {
                ContentUnavailableView("暂无可用复盘结果", systemImage: "viewfinder", description: Text("选好比赛片段后，点「\(MatchVideoReview.title)」。"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(reports) { report in gameCard(report) }
                    }
                }
                .frame(maxHeight: 390)
                if model.matchReview?.sourceScoreFailed == true {
                    Label("原片比分读取失败，已保留画面建议。", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(amberInk)
                } else if model.matchReview?.usedSourceScore == false {
                    Text("已按画面核对。证据不足的球留在「待判分」。").font(.caption).foregroundStyle(steel)
                }
                if !agreed.isEmpty {
                    HStack {
                        Text("已确认剪点，且画面与原片比分一致").font(.caption).foregroundStyle(steel)
                        Spacer(minLength: 4)
                        Button("采用 \(agreed.count) 条一致判分") { model.confirmMatchReviewScores(agreed) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 500)
    }

    private func gameCard(_ report: MatchReviewGame) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("第 \(model.selectedGameNumber(at: report.game.start)) \(model.scoreboard.unit)").font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                Text("\(report.candidates) 个回合候选").font(.caption).foregroundStyle(steel)
                Spacer(minLength: 4)
                Text("已确认比分 \(report.checkedScore.left):\(report.checkedScore.right)").font(.caption.monospacedDigit())
            }
            if let expected = report.game.expected, expected != report.checkedScore {
                let label = "现场局末 \(expected.left):\(expected.right) · 与已确认比分有差异"
                Label(label, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(amberInk)
            }
            if let expected = report.game.expected {
                let board = model.scoreboard
                let confirmed = board.format.pointTarget == nil ? [] : board.confirmedGameScores(for: Set(model.rallies.map(\.id)))
                let opening = board.openingScore(for: report.game, confirmed: confirmed)
                let shortfall = expected.left + expected.right - opening.left - opening.right - report.candidates
                if shortfall > 0 {
                    Label("按现场比分，至少还有 \(shortfall) 球待补查", systemImage: "magnifyingglass")
                        .font(.caption.weight(.semibold)).foregroundStyle(amberInk)
                }
            } else if report.candidates < 11 {
                Label("若这是完整一局，当前回合偏少，请先查漏球。", systemImage: "magnifyingglass")
                    .font(.caption.weight(.semibold)).foregroundStyle(amberInk)
            }
            if !report.conflicts.isEmpty || report.serviceConflicts > 0 {
                HStack(spacing: 8) {
                    if !report.conflicts.isEmpty { Text("画面与比分冲突 \(report.conflicts.count)") }
                    if report.serviceConflicts > 0 { Text("发球轮次异常 \(report.serviceConflicts)") }
                }.font(.caption).foregroundStyle(amberInk)
            }
            HStack(spacing: 6) {
                if report.unconfirmedCuts > 0 || !report.findings.isEmpty {
                    let label = report.findings.isEmpty
                        ? "看待确认剪点 \(report.unconfirmedCuts)" : "看剪点疑点 \(report.findings.count)"
                    Button { reviewCuts(report) } label: { Label(label, systemImage: "scissors") }
                }
                let count = model.guidedSteps(in: report.game).count
                if count > 0 {
                    Button { reviewPoints(report) } label: {
                        Label("连续复盘 \(count)", systemImage: "play.fill")
                    }.buttonStyle(.borderedProminent).tint(accent)
                    .disabled(!model.playbackReady)
                }
                if report.candidates == 0 { Text("待回看所选录像").font(.caption).foregroundStyle(steel) }
            }.controlSize(.small)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(canvas, in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct PointReasonsPanel: View {
    @ObservedObject var model: StudioModel
    let close: () -> Void
    @State private var skipped: Set<UUID> = []

    var body: some View {
        let proposals = model.pointReasonProposals()
        let checked = proposals.filter { !skipped.contains($0.id) }
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("本局得失分建议").font(.headline)
                Spacer(minLength: 4)
                Button {
                    close()
                    model.requestRallySuggestions()
                } label: {
                    Label("按画面分析本局", systemImage: "viewfinder")
                }
                .disabled(!model.canReviewConfirmedRallies)
            }
            if proposals.isEmpty {
                Text("确认完整和得分方后，可分析本局。建议会自动出现在回合旁。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(proposals) { proposal in
                            let rally = proposal.rally
                            let number = model.visibleRallies.firstIndex(where: { $0.id == rally.id }).map { $0 + 1 }
                            let label = proposal.suggestion.entry
                            HStack(spacing: 6) {
                                Toggle(isOn: Binding(get: { !skipped.contains(rally.id) }, set: {
                                    if $0 { skipped.remove(rally.id) } else { skipped.insert(rally.id) }
                                })) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text([number.map { "第 \($0) 球" }, label.stroke.pickerTitle, label.reasonLabel]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption.weight(.semibold))
                                        Text(proposal.suggestion.evidence).font(.caption2).foregroundStyle(steel)
                                    }
                                }.toggleStyle(.checkbox)
                                Spacer(minLength: 2)
                                Button {
                                    close()
                                    let time = proposal.suggestion.time ?? rally.pointTime
                                    model.playPreview(from: max(rally.start, time - 1.5), to: min(rally.end, time + 0.55))
                                } label: { Image(systemName: "play.circle").accessibilityLabel("回看这一球") }
                                .buttonStyle(.borderless).disabled(!model.playbackReady)
                            }
                        }
                    }
                }
                .frame(maxHeight: 176)
                Button("采用 \(checked.count) 条建议") {
                    model.applyPointReasons(checked)
                    close()
                }.buttonStyle(.borderedProminent).disabled(checked.isEmpty || model.operation != nil)
            }
        }
        .controlSize(.small)
        .padding(12).frame(width: 350)
    }
}

private struct CoverageReviewSession: Identifiable {
    struct Item: Identifiable {
        let game: GameMark
        let finding: CoverageFinding
        var id: String { "\(game.id)-\(finding.id)" }
    }

    let id = UUID()
    let startGame: Double?
    let items: [Item]
    var index = 0
    var decisions: [String: CoverageRepair] = [:]
    var summary = false

    init(_ batches: [(GameMark, [CoverageFinding])]) {
        startGame = batches.first?.0.id
        items = batches.flatMap { game, findings in
            let precise = findings.filter { $0.kind == .recovered }
            return findings.compactMap { finding -> Item? in
                if [.gap, .opening].contains(finding.kind), precise.contains(where: {
                    finding.range.start <= $0.range.start && $0.range.end <= finding.range.end
                }) { return nil }
                return Item(game: game, finding: finding)
            }
        }
    }

    var current: Item? { items.indices.contains(index) ? items[index] : nil }
    var staged: [CoverageRepair] { items.compactMap { decisions[$0.id] } }
}

private struct CoverageReviewPane: View {
    @ObservedObject var model: StudioModel
    @Binding var session: CoverageReviewSession
    let close: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("先核对疑点", systemImage: "viewfinder").font(.headline)
                Spacer(minLength: 3)
                if let item = session.current, !session.summary {
                    Text("第 \(model.selectedGameNumber(at: item.game.start)) \(model.scoreboard.unit)").font(.caption.weight(.semibold))
                }
                Button { close(false) } label: {
                    Image(systemName: "xmark").accessibilityLabel("退出疑点核对，放弃暂存")
                }
                .buttonStyle(.borderless)
                .help("退出核对，放弃未应用的处理")
            }
            Divider()
            if let item = session.current, !session.summary {
                review(item)
            } else {
                summary
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PanelStyle())
        .onChange(of: session.index, initial: true) { preview() }
        .onChange(of: session.summary) { preview() }
        .onChange(of: model.operation) { if model.operation == nil { preview() } }
        .onChange(of: model.playbackReady) { if model.playbackReady { preview() } }
    }

    private func review(_ item: CoverageReviewSession.Item) -> some View {
        let finding = item.finding
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(finding.label, systemImage: isGap(finding) ? "rectangle.dashed" : "film")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 3)
                Text("\(session.index + 1) / \(session.items.count)").monospacedDigit().foregroundStyle(steel)
            }
            Text(formattedRange(finding)).font(.caption.monospacedDigit()).foregroundStyle(steel)
            if let decision = session.decisions[item.id],
               let title = model.coverageRepairLabel(finding, choice: decision.choice) {
                Label("已暂存 · " + title, systemImage: "checkmark")
                    .font(.caption.weight(.semibold)).foregroundStyle(accent)
            }
            HStack(spacing: 6) {
                Button { preview() } label: {
                    Label("重播", systemImage: "play.fill")
                }
                Button("慢放 0.5×") { preview(rate: 0.5) }
                Button(finding.range.duration > 9 && finding.rally == nil ? "看整个空档" : "看前后") {
                    model.previewCoverage(finding, in: item.game, context: true)
                }
            }
            HStack(spacing: 7) {
                if let label = model.coverageRepairLabel(finding, choice: .keep) {
                    decisionButton(label, icon: isGap(finding) ? "checkmark.shield.fill" : "checkmark.circle.fill",
                                   fill: isGap(finding) ? gold : accent, ink: isGap(finding) ? accent : .white) {
                        stage(.keep, item: item)
                    }
                }
                if let label = model.coverageRepairLabel(finding) {
                    let removesClip = [.preparation, .uncertainRally].contains(finding.kind)
                    decisionButton(label, icon: removesClip ? "trash" : (isGap(finding) ? "plus.circle.fill" : "scissors"),
                                   fill: removesClip ? pointRed : stepFill, ink: removesClip ? .white : stepInk) {
                        stage(.suggested, item: item)
                    }
                }
            }
            if let label = model.coverageRepairLabel(finding, choice: .serviceLet) {
                Button { stage(.serviceLet, item: item) } label: {
                    Label(label, systemImage: "arrow.counterclockwise")
                }
                .help("片段只有发球擦网重发时使用。保留片段和发球人，此球不计分。")
            }
            Divider()
            HStack {
                Button { session.index -= 1 } label: {
                    Label("上一处", systemImage: "chevron.left")
                }
                .disabled(session.index == 0)
                Button(session.decisions[item.id] == nil ? "稍后核对" : "取消暂存") {
                    if session.decisions.removeValue(forKey: item.id) == nil { session.index += 1 }
                }
                Spacer(minLength: 3)
                Button("查看暂存 \(session.decisions.count) 项") { session.summary = true }
                    .disabled(session.decisions.isEmpty)
            }
        }
        .controlSize(.small)
        .disabled(model.operation != nil || !model.playbackReady)
    }

    private func isGap(_ finding: CoverageFinding) -> Bool {
        [.opening, .gap, .recovered].contains(finding.kind)
    }

    private func decisionButton(_ label: String, icon: String, fill: Color, ink: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
        }
        .buttonStyle(CoverageDecisionStyle(fill: fill, ink: ink))
    }

    private func stage(_ choice: CoverageRepair.Choice, item: CoverageReviewSession.Item) {
        session.decisions[item.id] = CoverageRepair(finding: item.finding, game: item.game.id,
                                                    position: model.position, choice: choice)
        session.index += 1
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(session.staged.isEmpty ? "没有要应用的处理" : "待应用 \(session.staged.count) 项")
                .font(.subheadline.weight(.semibold))
            if !session.staged.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.items.filter { session.decisions[$0.id] != nil }) { item in
                            if let decision = session.decisions[item.id] {
                                Button {
                                    guard let index = session.items.firstIndex(where: { $0.id == item.id }) else { return }
                                    session.index = index
                                    session.summary = false
                                } label: {
                                    HStack {
                                        Text(model.coverageRepairLabel(decision.finding, choice: decision.choice) ?? decision.finding.label)
                                        Spacer(minLength: 3)
                                        Text(formattedRange(decision.finding)).font(.caption2.monospacedDigit())
                                        Image(systemName: "chevron.right").font(.caption2)
                                    }.padding(5).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(canvas, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 165)
                Button {
                    model.applyCoverageRepairs(session.staged)
                    close(true)
                } label: {
                    Label("应用并继续", systemImage: "arrow.right").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RallyReviewButtonStyle(emphasized: true))
                .disabled(model.operation != nil)
            }
            HStack {
                if session.current != nil {
                    Button("继续核对") { session.summary = false }
                } else if !session.items.isEmpty {
                    Button("回到最后一处") { session.index = session.items.count - 1 }
                }
                Spacer(minLength: 3)
                Button(session.staged.isEmpty ? "继续逐球核对" : "放弃暂存") { close(session.staged.isEmpty) }
            }
        }
        .controlSize(.small)
    }

    private func formattedRange(_ finding: CoverageFinding) -> String {
        formatTime(model.navigationOffset(at: finding.range.start)) + " – " +
            formatTime(model.navigationOffset(at: finding.range.end))
    }

    private func preview(rate: Float? = nil) {
        guard let item = session.current, !session.summary else { model.pausePlayback(); return }
        model.previewCoverage(item.finding, in: item.game, focused: true, rate: rate)
    }
}

private struct CoverageDecisionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let fill: Color
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(fill, in: RoundedRectangle(cornerRadius: 6))
            .opacity(!isEnabled ? 0.46 : configuration.isPressed ? 0.76 : 1)
            .contentShape(Rectangle())
    }
}

private struct GameAuditPanel: View {
    @ObservedObject var model: StudioModel
    let game: GameMark
    let start: (GameMark, [CoverageFinding]) -> Void
    let dismiss: () -> Void
    @State private var left = ""
    @State private var right = ""
    @State private var seen: Set<String> = []

    var body: some View {
        let game = model.scoreboard.games.first { $0.id == self.game.id } ?? self.game
        let audit = model.audit(for: game)
        let expected = game.expected
        let findings = model.coverageFindings(for: game, audit: audit).filter { !seen.contains($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("第 \(model.selectedGameNumber(at: game.start)) \(model.scoreboard.unit)待核对").font(.headline)
                    Spacer()
                    Button {
                        seen = []
                        if model.scoringTable == nil { dismiss() }
                        model.scanCoverage(for: game)
                    } label: {
                        Label("按画面补查", systemImage: "viewfinder")
                    }
                    .disabled(model.operation != nil)
                }
                if model.operation == "按画面补查本局" {
                    ProgressView(value: model.progress).accessibilityLabel("补查进度")
                }
                Text("已记分 \(audit.confirmed.left):\(audit.confirmed.right)")
                    .font(.callout.monospacedDigit())
                let clips = model.rallies(in: game)
                let turns = model.scoreboard.serviceTurns(in: clips)
                Grid(alignment: .leading, horizontalSpacing: 12) {
                    GridRow { Text("已判分回合"); Text("发球得分"); Text("接发得分") }
                    ForEach([MatchSide.left, .right], id: \.self) { player in
                        let classified = clips.filter { model.scoreboard.award(for: $0)?.automatic == false && turns[$0.id] != nil }
                        let own = classified.filter { turns[$0.id]?.player == player }
                        let other = classified.filter { turns[$0.id]?.player != player }
                        GridRow {
                            Text(player == .left ? model.scoreboard.leftName : model.scoreboard.rightName)
                            Text("\(own.count { model.scoreboard.award(for: $0)?.winner == player }) / \(own.count)")
                            Text("\(other.count { model.scoreboard.award(for: $0)?.winner == player }) / \(other.count)")
                        }
                    }
                }.font(.caption.monospacedDigit())
                HStack {
                    jumpToPending("剪点", clips: audit.pendingBoundaries)
                    jumpToPending("判分", clips: audit.pending)
                    jumpToPending("拍次", clips: audit.pendingLoss)
                }
                HStack {
                    TextField("\(model.scoreboard.leftName)局末分", text: $left)
                    TextField("\(model.scoreboard.rightName)局末分", text: $right)
                    Button("对照") {
                        if let a = Int(left), let b = Int(right) {
                            model.setGameExpected(GamePoints(left: a, right: b), for: game)
                        }
                    }
                    .disabled(!(Int(left).map { (0...999).contains($0) } ?? false) ||
                              !(Int(right).map { (0...999).contains($0) } ?? false))
                }
                if let expected {
                    Text(expected == audit.confirmed ? "已确认得分与局末比分一致。" : "左方\(difference(expected.left - audit.confirmed.left))，右方\(difference(expected.right - audit.confirmed.right))。")
                        .font(.caption)
                        .foregroundStyle(expected == audit.confirmed ? Color.secondary : amberInk)
                    Button("清除局末比分") {
                        model.setGameExpected(nil, for: game)
                        left = ""
                        right = ""
                    }.controlSize(.small)
                } else {
                    Text("可填入现场的局末比分，对照两位选手已确认的得分。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                if findings.isEmpty {
                    Label("暂未发现剪点异常", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("剪点异常 · \(findings.count)").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button { start(game, findings) } label: {
                            Label("只核对疑点", systemImage: "play.rectangle.on.rectangle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.playbackReady || model.operation != nil)
                    }
                    ForEach(findings) { finding in
                        findingRow(finding, game: game)
                    }
                }
                if model.scoreboard.opener(for: game) != nil {
                    let conflicts = clips.filter { !model.scoreboard.isNonPoint($0) && turns[$0.id]?.conflictsWithOpeningOrder == true }
                    if !conflicts.isEmpty {
                        Divider()
                        Text("发球轮次待核对").font(.subheadline.weight(.semibold))
                        ForEach(conflicts) { clip in
                            Button("回看 " + formatTime(model.navigationOffset(at: clip.start))) {
                                model.select(clip)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 414, height: 440)
        .onAppear {
            left = game.expected.map { String($0.left) } ?? ""
            right = game.expected.map { String($0.right) } ?? ""
        }
    }

    private func findingRow(_ finding: CoverageFinding, game: GameMark) -> some View {
        let label = model.coverageRepairLabel(finding)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.label).font(.caption.weight(.semibold))
                Text(formatTime(model.navigationOffset(at: finding.range.start)) + " – " +
                     formatTime(model.navigationOffset(at: finding.range.end)))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            Button { model.previewCoverage(finding, in: game); dismiss() } label: {
                Label("回看", systemImage: "play.fill")
            }
            .disabled(!model.playbackReady || model.operation != nil)
            Menu {
                if let title = model.coverageRepairLabel(finding, choice: .keep) {
                    Button(title) { model.repairCoverage(finding, in: game, choice: .keep) }
                }
                if let title = model.coverageRepairLabel(finding, choice: .serviceLet) {
                    Button(title) { model.repairCoverage(finding, in: game, choice: .serviceLet) }
                }
                if let label {
                    Button(label) { model.repairCoverage(finding, in: game) }
                }
                Button("本次略过") { seen.insert(finding.id) }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("处理" + finding.kind.rawValue)
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(model.operation != nil)
        }
        .controlSize(.small).padding(6)
        .background(canvas, in: RoundedRectangle(cornerRadius: 5))
    }

    private func jumpToPending(_ label: String, clips: [Rally]) -> some View {
        Button("\(label) \(clips.count)") {
            if let first = clips.first {
                model.select(first)
                dismiss()
            }
        }
        .disabled(clips.isEmpty)
    }

    private func difference(_ gap: Int) -> String {
        if gap > 0 { return "还差 \(gap) 分" }
        if gap < 0 { return "多记 \(-gap) 分" }
        return "一致"
    }
}

private struct FramingRequest: Identifiable {
    enum Target { case game(GameMark), rally(Rally) }
    let id = UUID()
    let target: Target
    let clock: VideoRangeClock
    let label: String
}

private struct FramingSheet: View {
    @ObservedObject var model: StudioModel
    let request: FramingRequest
    let source: URL
    let base: FrameCrop
    let resetLabel: String
    @Environment(\.dismiss) private var dismiss
    @State private var offset: Double
    @State private var draft: FrameCrop
    @State private var frame: CGImage?
    @State private var failed = false

    init(model: StudioModel, request: FramingRequest, source: URL) {
        self.model = model
        self.request = request
        self.source = source
        let custom: CGRect?
        let inherited: CGRect?
        switch request.target {
        case .game(let game):
            inherited = nil
            custom = game.framing
        case .rally(let rally):
            inherited = model.scoreboard.gameFraming(for: rally)
            custom = rally.framing
        }
        resetLabel = inherited == nil ? "恢复整场视野" : "恢复本\(model.scoreboard.unit)视野"
        base = model.crop.framed(inherited, preserving: model.leveledSourceScore)
        _offset = State(initialValue: request.clock.offset(at: model.position))
        _draft = State(initialValue: model.crop.framed(custom ?? inherited, preserving: model.leveledSourceScore))
    }

    private var time: Double { request.clock.frameTime(at: offset) }

    private func apply() {
        let rect = draft.rect == base.rect ? nil : draft.rect
        switch request.target {
        case .game(let game): model.setGameFraming(rect, for: game.id)
        case .rally(let rally): model.setRallyFraming(rect, for: rally.id)
        }
        dismiss()
    }

    private var keepsScore: Bool {
        model.leveledSourceScore.map { draft.rect.contains($0.rect) } ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("调整" + request.label + "视野").font(.title2.bold()).foregroundStyle(accent)
            HStack {
                Text("拖四角缩放，拖框移动。")
                if case .game = request.target { Text("单独调整过的回合保留原视野。") }
            }.font(.subheadline).foregroundStyle(.secondary)
            ZStack {
                Color.black
                if let frame {
                    let size = CGSize(width: frame.width, height: frame.height)
                    let ratio = (base.rect.width * size.width) / (base.rect.height * size.height)
                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                    CropGuide(source: size, crop: draft, lockedRatio: ratio) { draft = $0 }
                } else if failed {
                    Text("无法读取此帧").foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            HStack {
                Text(formatTime(offset)).monospacedDigit()
                Slider(value: $offset, in: 0...request.clock.duration)
                    .accessibilityLabel("选择" + request.label + "预览帧")
                Text(formatTime(request.clock.duration)).monospacedDigit()
            }.foregroundStyle(steel)
            HStack {
                Button(resetLabel) { draft = base }
                    .disabled(draft.rect == base.rect)
                if !keepsScore { Text("框内需保留原片比分").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用到" + request.label, action: apply)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(frame == nil || !keepsScore)
            }
        }
        .padding(20)
        .frame(width: 690)
        .task(id: time) {
            do {
                if frame != nil { try await Task.sleep(for: .milliseconds(120)) }
                let preview = try await SourceScoreReader.preview(source, turns: model.scoreboard.turns, at: time,
                                                                  leveling: model.scoreboard.leveling)
                try Task.checkCancellation()
                frame = preview
                failed = false
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { frame = nil; failed = true }
            }
        }
    }
}

private struct ClipRangeCropSheet: View {
    enum Purpose: Equatable {
        case exportClip, serveStudy, montage

        var title: String {
            switch self {
            case .exportClip: "编辑导出片段"
            case .serveStudy: "调整对比范围"
            case .montage: "调整成片剪点"
            }
        }

        var confirmTitle: String {
            switch self {
            case .exportClip: "导出 GIF…"
            case .serveStudy: "应用范围"
            case .montage: "应用剪点"
            }
        }
    }

    let clip: ClipCropDraft
    let limits: AnalysisRange
    let purpose: Purpose
    let exportMP4: ((ClipCropDraft) -> Void)?
    let confirm: (ClipCropDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var range: AnalysisRange
    @State private var crop: FrameCrop
    @State private var caption: ClipCaption
    @State private var cursor: Double
    @State private var frame: CGImage?
    @State private var error: String?
    @State private var previewing = false
    @State private var player = AVPlayer()
    @State private var liveCrop: FrameCrop?
    @State private var enlarged = false
    @State private var paused = false
    @State private var speed: ClipSpeed

    init(clip: ClipCropDraft, limits: AnalysisRange? = nil, purpose: Purpose = .exportClip,
         exportMP4: ((ClipCropDraft) -> Void)? = nil,
         confirm: @escaping (ClipCropDraft) -> Void) {
        self.clip = clip
        self.exportMP4 = exportMP4
        self.confirm = confirm
        let limits = limits ?? clip.exportLimits ?? clip.range
        self.limits = limits
        self.purpose = purpose
        let start = clip.range.start - limits.start
        _range = State(initialValue: AnalysisRange(start: start, end: clip.range.end - limits.start))
        _cursor = State(initialValue: start)
        _crop = State(initialValue: purpose == .exportClip ? clip.crop : FrameCrop(rect: clip.crop.rect, aspect: .free))
        _caption = State(initialValue: clip.caption ?? ClipCaption())
        _speed = State(initialValue: clip.clipSpeed)
    }

    private var span: AnalysisRange { AnalysisRange(start: 0, end: limits.duration) }
    private var sourceRange: AnalysisRange {
        AnalysisRange(start: limits.start + range.start, end: limits.start + range.end)
    }
    private var frameTime: Double {
        // Show the last frame inside the selection when the cursor is on the end handle.
        limits.start + min(max(0, span.end - 0.02), max(0, cursor))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(purpose.title, systemImage: "film").font(.title2.bold()).foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if purpose == .montage { Text("拖两侧把手调整入点和出点").font(.callout.weight(.semibold)) }
                    else { step(1, "选时间", hint: "拖两侧把手") }
                    Spacer()
                    Text("\(range.duration, specifier: "%.1f") 秒").font(.caption.monospacedDigit()).foregroundStyle(steel)
                }
                TrimTimeline(range: range, visible: span, position: cursor, nearby: [], canEdit: true,
                             minimumLength: AnalysisRange.minimumLength, trackHeight: 27, seek: seek) { range = $0 }
            }
            if purpose == .exportClip {
                exportEditor
            } else {
                if purpose == .serveStudy {
                    HStack {
                        step(2, "裁画面", hint: "拖框或四角")
                        Spacer()
                        Button("完整画面") {
                            stopPreview()
                            crop = FrameCrop(rect: FrameCrop.fullRect, aspect: .free)
                        }
                        .disabled(frame == nil || crop.isFullFrame)
                    }
                }
                cropCanvas
                if let error { Text(error).font(.caption).foregroundStyle(amberInk) }
            }
            HStack(spacing: 10) {
                if purpose == .exportClip {
                    Text(gifSizeLabel + " · MP4 同步倍速").font(.caption).foregroundStyle(steel)
                } else {
                    Button {
                        if previewing { stopPreview() } else { previewing = true }
                    } label: {
                        Label(previewing ? "返回裁剪" : "播放预览", systemImage: previewing ? "crop" : "play.fill")
                    }
                    .disabled(frame == nil)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if let exportMP4 {
                    Button("导出 MP4…") { submit(exportMP4) }
                        .disabled(frame == nil)
                }
                Button(purpose.confirmTitle) { submit(confirm) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(frame == nil)
            }
        }
        .padding(18)
        .frame(width: purpose == .exportClip ? 940 : 620)
        .task(id: frameTime) { await loadFrame(at: frameTime) }
        .task(id: previewing) { if previewing { await playPreview() } }
        .onDisappear { stopPreview() }
    }

    private var exportEditor: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                if !enlarged {
                    VStack(spacing: 7) {
                        HStack {
                            step(2, "裁画面", hint: "拖框或四角")
                            Spacer()
                            Button("完整画面") { crop = .full }
                                .disabled(frame == nil || crop == .full)
                        }
                        cropCanvas
                        Picker("画面比例", selection: Binding(get: { crop.aspect }, set: { setCropAspect($0) })) {
                            ForEach(CropAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(frame == nil)
                    }
                    .frame(maxWidth: .infinity)
                }
                VStack(spacing: 7) {
                    HStack {
                        Label("片段预览", systemImage: "repeat").font(.callout.bold()).foregroundStyle(accent)
                        Text("\(range.duration / speed.rawValue, specifier: "%.2f") 秒").monospacedDigit()
                            .foregroundStyle(steel)
                        Spacer()
                        Button {
                            enlarged.toggle()
                        } label: {
                            Label(enlarged ? "返回裁剪" : "放大预览",
                                  systemImage: enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        }
                    }
                    previewCanvas
                    HStack(spacing: 8) {
                        Button {
                            if previewing {
                                paused.toggle()
                                if paused { player.pause() } else { resumePreview() }
                            } else {
                                previewing = true
                            }
                        } label: {
                            Label(previewing ? (paused ? "继续" : "暂停") : "播放",
                                  systemImage: previewing && !paused ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(.borderedProminent).tint(accent)
                        Button { restartPreview() } label: { Image(systemName: "arrow.counterclockwise") }
                            .help("从选段起点重播").accessibilityLabel("重播")
                        Picker("导出倍速", selection: $speed) {
                            ForEach(ClipSpeed.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented)
                        .onChange(of: speed) { if previewing && !paused { resumePreview() } }
                    }
                    .disabled(frame == nil)
                }
                .frame(maxWidth: .infinity)
            }
            .onChange(of: crop) { stopPreview() }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
                guard previewing, !paused, let item = note.object as? AVPlayerItem,
                      item === player.currentItem else { return }
                restartPreview()
            }
            if let error { Text(error).font(.caption).foregroundStyle(amberInk) }
            Divider()
            captionControls
        }
    }

    private var previewCanvas: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let frame {
                    let current = liveCrop ?? crop
                    let rect = current.rect.applying(CGAffineTransform(scaleX: CGFloat(frame.width),
                                                                       y: CGFloat(frame.height)))
                    let scale = min(proxy.size.width / rect.width, proxy.size.height / rect.height)
                    ZStack {
                        if previewing {
                            PlayerSurface(player: player, scoreboard: nil, score: MatchScore(), showControls: false)
                                .allowsHitTesting(false)
                        } else if let area = frame.cropping(to: rect.integral) {
                            Image(decorative: area, scale: 1).resizable()
                        }
                        if !caption.isEmpty { ClipCaptionOverlay(caption: caption) }
                    }
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .clipped()
                } else if error == nil {
                    ProgressView().tint(.white)
                }
            }
        }
        .frame(height: enlarged ? 360 : 266)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var cropCanvas: some View {
        ZStack {
            Color.black
            if previewing && purpose != .exportClip {
                PlayerSurface(player: player, scoreboard: nil, score: MatchScore(), showControls: false)
            } else if let frame {
                if purpose == .montage {
                    let rect = crop.rect.applying(CGAffineTransform(scaleX: CGFloat(frame.width), y: CGFloat(frame.height)))
                    Image(decorative: frame.cropping(to: rect.integral) ?? frame, scale: 1).resizable().scaledToFit()
                } else {
                    ZStack {
                        Image(decorative: frame, scale: 1).resizable().scaledToFit()
                        CropGuide(source: CGSize(width: frame.width, height: frame.height), crop: crop,
                                  drawsNewFrame: true, onDraft: { draft in
                            if purpose == .exportClip {
                                if previewing { stopPreview() }
                                liveCrop = draft
                            }
                        }) { crop = $0 }
                    }
                    .padding(10)
                }
            } else if error == nil {
                ProgressView().tint(.white)
            }
        }
        .frame(height: purpose == .exportClip ? 266 : 310)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var captionControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                step(3, "加文字", hint: "可选")
                Spacer()
                HStack(spacing: 5) {
                    Text("位置")
                    Picker("位置", selection: $caption.placement) {
                        ForEach(ClipCaption.Placement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 95)
                    Text("字号")
                    Picker("字号", selection: $caption.size) {
                        ForEach(ClipCaption.Size.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 95)
                }
                .font(.caption)
                .foregroundStyle(steel)
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            TextField("输入要显示的文字", text: $caption.text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .accessibilityLabel("片段文字")
        }
    }

    private var gifSizeLabel: String {
        let limit = ClipExporter.gifSizeLimit(for: crop.aspect)
        if crop.aspect == .original || crop.aspect == .free { return "GIF 长边最多 \(Int(limit.width)) 像素" }
        return "GIF 最大 \(Int(limit.width)) × \(Int(limit.height))"
    }

    private func setCropAspect(_ aspect: CropAspect) {
        guard let frame else { return }
        stopPreview()
        crop = crop.changingAspect(to: aspect, in: CGSize(width: frame.width, height: frame.height))
    }

    private func submit(_ action: (ClipCropDraft) -> Void) {
        var edited = clip
        edited.range = sourceRange
        edited.crop = crop
        if purpose == .exportClip {
            edited.caption = caption.isEmpty ? nil : caption
            edited.exportLimits = limits
            edited.clipSpeed = speed
        }
        action(edited)
        dismiss()
    }

    private func step(_ number: Int, _ title: String, hint: String) -> some View {
        HStack(spacing: 7) {
            Text("\(number)").font(.caption.bold()).foregroundStyle(stepInk)
                .frame(width: 19, height: 19).background(stepFill, in: Circle())
            Text(title).font(.callout.bold()).foregroundStyle(accent)
            Text(hint).font(.caption).foregroundStyle(steel)
        }
    }

    private func seek(_ time: Double) {
        stopPreview()
        cursor = min(span.end, max(span.start, time))
    }

    private func stopPreview() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        previewing = false
        paused = false
    }

    private func resumePreview() {
        guard previewing, !paused, let item = player.currentItem else { return }
        if item.currentTime() >= item.forwardPlaybackEndTime {
            restartPreview()
        } else {
            player.playImmediately(atRate: Float(speed.rawValue))
        }
    }

    private func restartPreview() {
        paused = false
        guard previewing, player.currentItem != nil else { previewing = true; return }
        let start = CMTime(seconds: sourceRange.start, preferredTimescale: 60_000)
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        player.playImmediately(atRate: Float(speed.rawValue))
    }

    private func loadFrame(at seconds: Double) async {
        do {
            if frame != nil { try await Task.sleep(for: .milliseconds(70)) }
            let limit: CGFloat = purpose == .exportClip ? 1920 : 960
            let image = try await SourceScoreReader.preview(clip.source, turns: clip.turns, at: seconds,
                                                            maximumSize: CGSize(width: limit, height: limit),
                                                            leveling: clip.leveling)
            try Task.checkCancellation()
            frame = image
            error = nil
        } catch {
            if !Task.isCancelled { self.error = "无法读取此帧，拖动时间轴换一帧。" }
        }
    }

    private func playPreview() async {
        do {
            let info = try await VideoInfo.load(clip.source)
            try Task.checkCancellation()
            let item = AVPlayerItem(url: clip.source)
            if clip.turns != 0 || !crop.isFullFrame || clip.leveling.degrees != 0 {
                item.videoComposition = info.geometry.rotated(clip.turns).leveled(clip.leveling).geometry
                    .composition(trackID: info.trackID, crop: crop, duration: info.duration)
            }
            let start = CMTime(seconds: sourceRange.start, preferredTimescale: 60_000)
            item.forwardPlaybackEndTime = CMTime(seconds: sourceRange.end, preferredTimescale: 60_000)
            player.replaceCurrentItem(with: item)
            player.isMuted = true
            let ready = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            try Task.checkCancellation()
            if ready && previewing {
                if purpose == .exportClip { resumePreview() } else { player.play() }
            }
        } catch {
            if !Task.isCancelled {
                stopPreview()
                self.error = "无法播放这段预览。"
            }
        }
    }
}

private struct ClipCaptionOverlay: View {
    let caption: ClipCaption

    var body: some View {
        GeometryReader { geometry in
            if let image = caption.image(at: geometry.size) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct CropGuide: View {
    let source: CGSize
    let crop: FrameCrop
    var lockedRatio: CGFloat? = nil
    var drawsNewFrame = false
    var showsLevelGuide = false
    var onDraft: ((FrameCrop?) -> Void)? = nil
    let commit: (FrameCrop) -> Void

    @State private var draft: FrameCrop?

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    var body: some View {
        GeometryReader { geometry in
            if source.width > 0 && source.height > 0 {
                let scale = min(geometry.size.width / source.width, geometry.size.height / source.height)
                let size = CGSize(width: source.width * scale, height: source.height * scale)
                let current = (draft ?? crop).rect
                let box = CGRect(x: current.minX * size.width, y: current.minY * size.height,
                                 width: current.width * size.width, height: current.height * size.height)
                ZStack(alignment: .topLeading) {
                    if drawsNewFrame {
                        Rectangle().fill(.clear).frame(width: size.width, height: size.height)
                            .contentShape(Rectangle())
                            .gesture(draw(in: size))
                    }
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(box)
                    }
                    .fill(Color.black.opacity(0.65), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)

                    Path { path in
                        for fraction in [1.0 / 3, 2.0 / 3] {
                            let x = box.minX + fraction * box.width
                            let y = box.minY + fraction * box.height
                            path.move(to: CGPoint(x: x, y: box.minY))
                            path.addLine(to: CGPoint(x: x, y: box.maxY))
                            path.move(to: CGPoint(x: box.minX, y: y))
                            path.addLine(to: CGPoint(x: box.maxX, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)

                    if showsLevelGuide {
                        Path { path in
                            path.move(to: CGPoint(x: box.minX, y: box.midY))
                            path.addLine(to: CGPoint(x: box.maxX, y: box.midY))
                        }
                        .stroke(gold.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [7, 5]))
                        .allowsHitTesting(false)
                    }

                    Rectangle()
                        .strokeBorder(.white, lineWidth: 2)
                        .contentShape(Rectangle())
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .gesture(drag(in: size, corner: nil))
                        .allowsHitTesting(!drawsNewFrame || !crop.isFullFrame)
                        .help("拖动画面裁剪框")
                    ForEach(Corner.allCases, id: \.self) { corner in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(accent)
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 2) }
                            .frame(width: 16, height: 16)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                            .position(x: corner.isLeft ? box.minX : box.maxX,
                                      y: corner.isTop ? box.minY : box.maxY)
                            .gesture(drag(in: size, corner: corner))
                            .help("拖动角点调整裁剪大小")
                    }
                }
                .frame(width: size.width, height: size.height)
                .coordinateSpace(name: "cropImage")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coordinateSpace(name: "cropPreview")
                .onChange(of: draft) { onDraft?(draft) }
            }
        }
    }

    private func draw(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("cropImage"))
            .onChanged { draft = drawn(from: $0.startLocation, to: $0.location, in: size) }
            .onEnded {
                if let result = drawn(from: $0.startLocation, to: $0.location, in: size) { commit(result) }
                draft = nil
            }
    }

    private func drawn(from start: CGPoint, to end: CGPoint, in size: CGSize) -> FrameCrop? {
        let x = max(0, min(start.x, end.x)) / size.width
        let y = max(0, min(start.y, end.y)) / size.height
        let width = min(size.width, max(start.x, end.x)) / size.width - x
        let height = min(size.height, max(start.y, end.y)) / size.height - y
        guard width >= 0.03, height >= 0.03 else { return nil }
        guard let ratio = lockedRatio ?? crop.aspect.ratio(in: size) else {
            return FrameCrop(rect: CGRect(x: x, y: y, width: width, height: height), aspect: .free)
        }
        let normalizedRatio = ratio * size.height / size.width
        let fittedWidth = min(width, height * normalizedRatio)
        let fittedHeight = fittedWidth / normalizedRatio
        guard fittedWidth >= 0.03, fittedHeight >= 0.03 else { return nil }
        let originX = start.x <= end.x ? x : x + width - fittedWidth
        let originY = start.y <= end.y ? y : y + height - fittedHeight
        return FrameCrop(rect: CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight), aspect: crop.aspect)
    }

    private func drag(in size: CGSize, corner: Corner?) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("cropPreview"))
            .onChanged { draft = adjusted(by: $0.translation, in: size, corner: corner) }
            .onEnded {
                commit(adjusted(by: $0.translation, in: size, corner: corner))
                draft = nil
            }
    }

    private func adjusted(by movement: CGSize, in size: CGSize, corner: Corner?) -> FrameCrop {
        let rect = crop.rect
        let dx = movement.width / size.width
        let dy = movement.height / size.height
        guard let corner else {
            let x = min(1 - rect.width, max(0, rect.minX + dx))
            let y = min(1 - rect.height, max(0, rect.minY + dy))
            return FrameCrop(rect: CGRect(x: x, y: y, width: rect.width, height: rect.height), aspect: crop.aspect)
        }
        let anchorX = corner.isLeft ? rect.maxX : rect.minX
        let anchorY = corner.isTop ? rect.maxY : rect.minY
        let maxWidth = corner.isLeft ? anchorX : 1 - anchorX
        let maxHeight = corner.isTop ? anchorY : 1 - anchorY
        var width = rect.width + (corner.isLeft ? -dx : dx)
        var height = rect.height + (corner.isTop ? -dy : dy)
        let minimum = drawsNewFrame ? 0.03 : 0.12
        if let ratio = lockedRatio ?? crop.aspect.ratio(in: size) {
            let limit = min(maxWidth * size.width, maxHeight * size.height * ratio)
            let proposed = (width * size.width + height * size.height / ratio) / (1 + 1 / (ratio * ratio))
            let projected = min(limit, max(limit * minimum, proposed))
            width = projected / size.width
            height = projected / ratio / size.height
        } else {
            width = min(maxWidth, max(minimum, width))
            height = min(maxHeight, max(minimum, height))
        }
        let x = corner.isLeft ? max(0, anchorX - width) : anchorX
        let y = corner.isTop ? max(0, anchorY - height) : anchorY
        return FrameCrop(rect: CGRect(x: x, y: y, width: width, height: height), aspect: crop.aspect)
    }
}

// Keep the timeline toolbar flat and make the whole label a hit target.
private struct RailToolStyle: ButtonStyle {
    var highlighted = false

    func makeBody(configuration: Configuration) -> some View {
        ToolLabel(configuration: configuration, highlighted: highlighted)
    }

    private struct ToolLabel: View {
        let configuration: ButtonStyle.Configuration
        let highlighted: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.callout.weight(.medium))
                .foregroundStyle(highlighted ? Color.white : accent)
                .padding(.horizontal, 7)
                .frame(minHeight: 26)
                .background(highlighted ? accent : hovered && enabled ? line : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.65 : 1)
                .onHover { hovered = $0 }
        }
    }
}

private struct QuickAddRallyButton: View {
    @ObservedObject var model: StudioModel
    var shortTitle = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(shortTitle || model.rallyUnderPlayhead == nil ? "补球" : "球后补", systemImage: "plus")
        }
        .buttonStyle(RailToolStyle(highlighted: true)).fixedSize()
        .disabled(model.quickRallyRange == nil)
        .help("从播放线补球，在球内则从本球结束处补（A）")
    }
}

// Draft endpoints are source times. Nothing goes into the edit history until Add.
private struct RallyKnife {
    var start: Double?
    var end: Double?

    var range: AnalysisRange? {
        guard let start, let end, start < end else { return nil }
        return AnalysisRange(start: start, end: end)
    }

    mutating func mark(_ time: Double, start first: Bool) {
        if first { start = time } else { end = time }
    }

    @MainActor func problem(_ model: StudioModel) -> String? {
        if let start, model.rallies.contains(where: { !$0.excludedAsDuplicate && $0.start <= start && start < $0.end }) {
            return "起点在已有回合内，请在空档重新选起点。"
        }
        guard start != nil, end != nil else { return nil }
        guard let range, range.duration >= Rally.minimumLength else { return "终点要比起点晚至少 0.15 秒。" }
        return model.canInsertRally(in: range) ? nil : "请选同一局、同一选段内的空档，不能覆盖已有回合。"
    }

    @MainActor func hint(_ model: StudioModel) -> String {
        if let problem = problem(model) { return problem }
        if start == nil { return end == nil ? "在回合行点起点，或直接拖出整球范围。" : "再点一下定起点。" }
        if end == nil { return "再点一下定终点，也可以移动播放线后点「设终点」。" }
        return "拖动起终点微调 · 预览满意后点「添加回合」"
    }
}

private struct RallyKnifeControls: View {
    @ObservedObject var model: StudioModel
    @Binding var draft: RallyKnife?
    let preview: () -> Void
    let commit: () -> Void
    let cancel: () -> Void

    private func endpoint(_ first: Bool) -> some View {
        let time = first ? draft?.start : draft?.end
        return Button {
            model.pausePlayback()
            draft?.mark(model.position, start: first)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: first ? "arrow.right.to.line" : "arrow.left.to.line")
                Text(first ? "设起点" : "设终点")
                Text(time.map { formatTime(model.navigationOffset(at: $0), precise: true) } ?? "—")
                    .monospacedDigit().foregroundStyle(steel)
            }
            .frame(minWidth: 138, minHeight: 34)
            .background(canvas, in: RoundedRectangle(cornerRadius: 7))
        }.help(first ? "用当前画面设起点（I）" : "用当前画面设终点（O）")
    }

    var body: some View {
        let ready = draft?.range != nil && draft?.problem(model) == nil
        HStack(spacing: 8) {
            endpoint(true)
            endpoint(false)
            if let range = draft?.range {
                Text(String(format: "%.2f 秒", range.duration)).monospacedDigit().foregroundStyle(steel)
            }
            Spacer(minLength: 2)
            Button(action: preview) {
                Label(model.isPlaying ? "暂停" : ready ? "预览本球" : "播放",
                      systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 84, height: 34).contentShape(Rectangle())
            }
            Button(action: commit) {
                Label("添加回合", systemImage: "plus")
                    .frame(width: 96, height: 34).foregroundStyle(Color.white)
                    .background(ready ? accent : steel.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            }.disabled(!ready)
            Button("取消", action: cancel).padding(.horizontal, 6).help("放弃选段（Esc）")
        }
        .font(.callout.weight(.semibold)).foregroundStyle(accent).buttonStyle(.plain)
        .frame(height: 50)
    }
}

private struct FixedTimelineActions {
    let canSwitch: Bool
    let canAdjustStart: Bool
    let adjustStart: () -> Void
    let showScope: () -> Void
    let collapse: () -> Void
}

private struct RallyEditTimeline: View {
    let compactReviewTools: Bool
    @ObservedObject var model: StudioModel
    let trackHeight: CGFloat
    @Binding var selectedRange: AnalysisRange?
    @Binding var knife: RallyKnife?
    let knifeAvailable: Bool
    let foldedClock: VideoRangeClock?
    let reviewing: Bool
    let fixed: FixedTimelineActions?
    @Binding var showsSourceClock: Bool
    @State private var toolbarWidth: CGFloat = 0
    @State private var scorePopover: ScoreMarker.ID?
    @State private var fullOverview = false
    let hasGameTabs: Bool
    let quickAdd: () -> Void
    let requestDeletion: (Set<UUID>) -> Void
    let requestMerge: (Set<UUID>) -> Void
    let requestSplit: () -> Void
    let revealAddedRally: () -> Void
    @State private var pinchStart: Double?
    @State private var activeScore: ScoreMarker.ID?
    @State private var drag: EditDrag?
    @GestureState private var knifeOrigin: RallyKnife?
    @State private var showsEventTrack = false
    @State private var automaticWindow: AnalysisRange?
    @State private var eventFilter: TimelineEvent.Kind?
    @State private var statusFilter: TimelineEvent.Status?
    @State private var showingEvidence = false
    @State private var activeEvent: TimelineEvent?
    @State private var openEventGroup: EventGroup?
    @State private var showingTrimTools = false

    private struct EventGroup: Identifiable {
        struct ID: Hashable {
            let lane: Int
            let column: Int
        }
        let id: ID
        let firstX: CGFloat
        let columnX: CGFloat
        var events: [TimelineEvent]

        var x: CGFloat { events.count == 1 ? firstX : columnX }
    }

    private let eventTrackHeight: CGFloat = 48

    private struct ScoreMarker: Identifiable {
        enum ID: Hashable { case rally(UUID), manual(Double) }
        let id: ID
        let time: Double
        let label: String
        let color: Color
    }

    private struct ClipTrim {
        let id: UUID
        let start: Bool
        let limits: RallyTrimLimits
        let visible: AnalysisRange
        let secondsPerPoint: Double
        let fixedOffset: Double
        var proposed: AnalysisRange

        var fixedTime: Double { start ? limits.original.end : limits.original.start }
        var originalEdge: Double { start ? limits.original.start : limits.original.end }
        var edge: Double { start ? proposed.start : proposed.end }
    }

    private enum EditDrag {
        case playhead
        case range
        case pan(Double)
        case trim(ClipTrim)
        case score(ScoreMarker.ID, Double)
    }

    private struct Rail {
        let range: AnalysisRange
        let sourceOffset: (Double) -> Double
        let sourceAt: (Double) -> Double
        let visible: (Double) -> Bool
        let width: CGFloat
        let height: CGFloat
        let eventHeight: CGFloat
        let seams: [Double]
        let margin: CGFloat = 12
        let rulerHeight: CGFloat = 20
        var usable: CGFloat { max(1, width - 2 * margin) }
        var laneHeight: CGFloat { (height - rulerHeight - eventHeight) / 2 }
        var laneDivider: CGFloat { rulerHeight + laneHeight }
        var rallyY: CGFloat { rulerHeight + laneHeight / 2 }
        var scoreY: CGFloat { laneDivider + laneHeight / 2 }
        var eventY: CGFloat { height - eventHeight / 2 }
        var lineY: CGFloat { (height + rulerHeight) / 2 }

        func contains(_ time: Double) -> Bool { visible(time) && range.start <= sourceOffset(time) && sourceOffset(time) <= range.end }
        func x(_ time: Double) -> CGFloat {
            xOffset(sourceOffset(time))
        }
        func xOffset(_ time: Double) -> CGFloat {
            margin + usable * min(1, max(0, (time - range.start) / max(0.001,range.duration)))
        }
        func time(at x: CGFloat) -> Double {
            sourceAt(timeOffset(at: x))
        }
        func timeOffset(at x: CGFloat) -> Double {
            range.start + range.duration * min(1, max(0, (x - margin) / usable))
        }
        func offset(_ translation: CGFloat) -> Double { range.duration * translation / usable }
    }

    private var railDuration: Double { foldedClock?.duration ?? model.navigationDuration }

    private func railOffset(_ time: Double) -> Double {
        foldedClock?.offset(at: time) ?? model.navigationOffset(at: time)
    }

    private func sourceTime(_ offset: Double, preferPreviousEnd: Bool = false) -> Double {
        foldedClock?.sourceTime(at: offset, preferPreviousEnd: preferPreviousEnd) ??
            model.sourceTime(atOffset: offset, preferPreviousEnd: preferPreviousEnd)
    }

    private func isOnRail(_ time: Double) -> Bool {
        if let foldedClock { return foldedClock.contains(time) }
        return !model.usesSelectionClock || model.analysisRanges.contains { $0.start <= time && time <= $0.end }
    }

    private func displayedRange(_ source: AnalysisRange) -> AnalysisRange {
        let start = railOffset(source.start), end = railOffset(source.end)
        return end > start ? AnalysisRange(start: start, end: end) : AnalysisRange(start: 0, end: railDuration)
    }

    private var editingBounds: AnalysisRange? {
        guard foldedClock == nil, model.editorPane == .rallies else { return nil }
        return displayedRange(model.gameRange(model.reviewGame))
    }

    private var window: AnalysisRange {
        if let manual = model.timelineWindow {
            let visible = displayedRange(manual)
            if fixed != nil && !fullOverview {
                return navigationBounds.editingWindow(around: (visible.start + visible.end) / 2, span: visible.duration)
            }
            return visible
        }
        guard let bounds = editingBounds else { return displayedRange(model.gameRange(model.reviewGame)) }
        return automaticWindow ?? bounds.editingWindow(around: railOffset(model.position))
    }

    private func showWholeGame() {
        automaticWindow = editingBounds
        model.timelineWindow = nil
    }

    private var activeTrim: ClipTrim? {
        if case let .trim(session) = drag { return session }
        return nil
    }

    private var draftClock: VideoRangeClock? {
        guard foldedClock != nil, let trim = activeTrim else { return nil }
        return model.foldedRallyClock(replacing: trim.id, with: trim.proposed)
    }

    private func renderedRail(width: CGFloat, height: CGFloat, eventHeight: CGFloat) -> Rail {
        let clock = draftClock ?? foldedClock
        let visible: AnalysisRange
        if let clock = draftClock, let trim = activeTrim {
            visible = clock.window(trim.visible, keeping: trim.fixedTime, at: trim.fixedOffset)
        } else { visible = activeTrim?.visible ?? window }
        return Rail(range: visible, sourceOffset: { clock?.offset(at: $0) ?? railOffset($0) },
                    sourceAt: { clock?.sourceTime(at: $0) ?? sourceTime($0) },
                    visible: { clock?.contains($0) ?? isOnRail($0) },
                    width: width, height: height, eventHeight: eventHeight, seams: clock?.seams ?? [])
    }

    private var markers: [ScoreMarker] {
        let board = model.scoreboard
        let points = board.awards.filter { !board.onlyConfirmedPoints || !$0.automatic }.map { award in
            ScoreMarker(id: .rally(award.id), time: award.time,
                        label: award.winner == .left ? board.leftName + "得分" : board.rightName + "得分",
                        color: !award.automatic && award.winner == board.markedPlayer ? gold : (award.winner == .left ? accent : steel))
        }
        return points + board.displayCues.map { cue in
            ScoreMarker(id: .manual(cue.time), time: cue.time, label: "比分 \(cue.score.left):\(cue.score.right)",
                        color: amberInk)
        }
    }

    private func rallyStatus(_ clip: Rally, number: Int) -> some View {
        let elapsed = min(clip.duration, max(0, model.position - clip.start))
        let progress = String(format: "%.1f / %.1f 秒", elapsed, clip.duration)
        let start = formatTime(model.navigationOffset(at: clip.start))
        let end = formatTime(model.navigationOffset(at: clip.end))
        return ViewThatFits(in: .horizontal) {
            Text("第 \(number) 球 · \(start) – \(end) · \(progress)").fixedSize()
            Text("第 \(number) 球 · \(progress)").fixedSize()
            Text("第 \(number) 球").fixedSize()
            EmptyView()
        }
        .monospacedDigit().foregroundStyle(accent)
        .help("第 \(number) 球 · \(start) – \(end)")
    }

    private var hasEventTrack: Bool { foldedClock == nil && showsEventTrack && model.timelineEvents != nil }

    private var filteredEvents: [TimelineEvent] {
        guard hasEventTrack, let events = model.timelineEvents else { return [] }
        return events.filter { event in
            let visible = statusFilter.map { event.status == $0 } ?? (event.status == .observed || event.status == .inferred)
            return visible && (eventFilter == nil || event.kind == eventFilter)
        }
    }

    private var timelineLayout: some View {
        let markers = markers
        let events = filteredEvents
        let eventHeight = hasEventTrack ? eventTrackHeight : 0
        let focusedID = activeScore ?? model.selectedID.map { ScoreMarker.ID.rally($0) }
        let focusedMarker = markers.first { $0.id == focusedID }
        return VStack(spacing: 5) {
            if let fixed { fixedToolbar(fixed) }
            else { otherToolbar }
            lanes(markers: markers, focusedID: focusedID, events: events, eventHeight: eventHeight)
            if fixed != nil { overview } else { panTrack }
            if fixed == nil || knife != nil || selectedRange != nil || hasEventTrack {
                contextBar(events: events, focusedMarker: focusedMarker)
            }
        }
        .font(.caption)
        .controlSize(.small)
        .disabled(model.operation != nil)
    }

    var body: some View {
        timelineLayout
        // Keep the default viewport local, separate from a saved zoom or gap preview.
        .onDisappear { knife = nil }
        .onChange(of: knifeAvailable && !reviewing) { if !knifeAvailable || reviewing { knife = nil } }
        .onChange(of: model.editorPane) { knife = nil }
        .onChange(of: model.reviewGame.id) {
            knife = nil
            scorePopover = nil
        }
        .onChange(of: model.operation) { knife = nil }
        .onChange(of: model.currentGap) { if model.currentGap != nil { knife = nil } }
        .onChange(of: fullOverview) { if !fullOverview { showWholeGame() } }
        .onChange(of: editingBounds, initial: true) { _, bounds in
            automaticWindow = bounds?.editingWindow(around: railOffset(model.position))
        }
        .onChange(of: model.position) { _, seconds in
            guard drag == nil else { return }
            if model.timelineWindow != nil {
                let offset = railOffset(seconds)
                if offset < window.start || offset > window.end {
                    setWindow(span: window.duration, around: railOffset(seconds))
                }
            } else if let bounds = editingBounds {
                let offset = railOffset(seconds)
                if offset < window.start || offset > window.end {
                    automaticWindow = bounds.editingWindow(around: offset)
                }
            }
        }
        .onChange(of: model.foldsRallyTimeline) {
            scorePopover = nil
            knife = nil
            selectedRange = nil
            drag = nil
            activeScore = nil
            activeEvent = nil
            openEventGroup = nil
        }
        .onChange(of: model.selectedID) { _, id in
            if let activeScore, activeScore != id.map({ .rally($0) }) { self.activeScore = nil }
            if case let .rally(rallyID) = scorePopover, rallyID != id { scorePopover = nil }
            activeEvent = nil
        }
        .onChange(of: eventFilter) { _, _ in
            activeEvent = nil
            openEventGroup = nil
        }
        .onChange(of: statusFilter) { _, _ in
            activeEvent = nil
            openEventGroup = nil
        }
        .onChange(of: window) { _, _ in
            openEventGroup = nil
            scorePopover = nil
        }
        .onChange(of: model.currentProjectHistoryID) {
            showsEventTrack = false
            eventFilter = nil
            statusFilter = nil
        }
        .onChange(of: hasEventTrack) { _, visible in
            if !visible {
                activeEvent = nil
                openEventGroup = nil
            }
        }
        .onChange(of: model.timelineEvents) { _, events in
            openEventGroup = nil
            if let activeEvent {
                self.activeEvent = events?.first { $0.id == activeEvent.id && filteredEvents.contains($0) }
            }
        }
    }

    private func lanes(markers: [ScoreMarker], focusedID: ScoreMarker.ID?,
                       events: [TimelineEvent], eventHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if fixed == nil || hasEventTrack {
                VStack(spacing: 0) {
                    Text("回合").frame(height: (trackHeight - 20) / 2)
                    Text("比分").frame(height: (trackHeight - 20) / 2)
                    if hasEventTrack {
                        Text("画面").frame(height: 16)
                        Text("推断").frame(height: 16)
                        Text("声音").frame(height: 16)
                    }
                }
                .font(.caption.weight(.medium)).foregroundStyle(steel)
                .padding(.top, 20)
            }
            GeometryReader { geometry in
                let rail = renderedRail(width: geometry.size.width, height: geometry.size.height, eventHeight: eventHeight)
                track(rail, markers: markers, focusedID: focusedID, events: events)
                    .popover(item: $openEventGroup) { eventGroupPanel($0) }
                    .background(TimelineScrollMonitor { delta in
                        guard model.operation == nil, drag == nil, window.duration < navigationBounds.duration else { return false }
                        pan(by: rail.offset(delta))
                        return true
                    })
                    .simultaneousGesture(MagnifyGesture().onChanged { gesture in
                        guard drag == nil else { return }
                        if pinchStart == nil { pinchStart = window.duration }
                        let span = (pinchStart ?? window.duration) / Double(gesture.magnification)
                        setWindow(span: span, around: zoomAnchor)
                    }.onEnded { _ in pinchStart = nil })
            }
            .frame(height: trackHeight + eventHeight)
        }
    }

    private func fixedToolbar(_ actions: FixedTimelineActions) -> some View {
        let small = toolbarWidth < 810
        let narrow = toolbarWidth < 610
        return HStack(spacing: 4) {
            ReviewGameStepper(games: model.selectedGames, currentID: model.reviewGame.id,
                              unit: model.scoreboard.unit, compact: true,
                              adjust: actions.adjustStart, canAdjust: actions.canAdjustStart) { id in
                selectedRange = nil
                model.showReviewGame(id)
            }
            .disabled(!actions.canSwitch)
            if !narrow, let clip = model.selection,
               let index = model.visibleRallies.firstIndex(where: { $0.id == clip.id }) {
                Divider().frame(height: 15).padding(.horizontal, 5)
                Text("第 \(index + 1) 球").fontWeight(.semibold).foregroundStyle(accent)
                    .help(formatTime(railOffset(clip.start)) + " – " + formatTime(railOffset(clip.end)))
                if !small {
                    Text(String(format: "%.1f 秒", clip.duration)).foregroundStyle(steel).padding(.leading, 5)
                }
            }
            Spacer(minLength: 0)
            if knife == nil && selectedRange == nil && model.currentGap == nil {
                if small { editTools.labelStyle(.iconOnly) } else { editTools }
            }
            Spacer(minLength: 0)
            if !narrow {
                rateMenu
                Divider().frame(height: 15)
            }
            zoomTools
            viewMenu(actions, narrow: narrow)
        }
        .monospacedDigit().lineLimit(1)
        .buttonStyle(RailToolStyle())
        .frame(height: 30)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolbarWidth = $0 }
    }

    private var rateMenu: some View {
        Menu {
            ForEach(StudioModel.playbackRates, id: \.self) { rate in
                Button(String(format: "%g×", rate)) { model.setPlaybackRate(rate) }
            }
        } label: {
            Text(String(format: "%g×", model.playbackRate))
        }
        .menuStyle(.borderlessButton).fixedSize().disabled(!model.playbackReady)
        .accessibilityLabel("播放速度")
    }

    private var zoomTools: some View {
        let label = window.duration >= 1 ? String(format: "%.0f 秒", window.duration) :
            String(format: "%.1f 秒", window.duration)
        return HStack(spacing: 0) {
            if toolbarWidth >= 530 {
                Button { setWindow(span: window.duration * 2, around: zoomAnchor) } label: {
                    Image(systemName: "minus")
                }.disabled(window.duration >= navigationBounds.duration).help("缩小时间轴")
            }
            Menu {
                Button("整" + model.scoreboard.unit) { showWholeGame() }
                if toolbarWidth < 610 {
                    Button("定位本球", action: locateRally).disabled(model.selection == nil)
                }
                Divider()
                ForEach([5, 15, 30, 60, 120], id: \.self) { seconds in
                    Button("\(seconds) 秒") { setWindow(span: Double(seconds), around: zoomAnchor) }
                }
            } label: { Text(label) }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 6).frame(height: 24)
            .background(canvas, in: RoundedRectangle(cornerRadius: 6))
            .help("选择显示时长，也可以用触控板捏合缩放")
            if toolbarWidth >= 530 {
                Button { setWindow(span: window.duration / 2, around: zoomAnchor) } label: {
                    Image(systemName: "plus")
                }.disabled(window.duration <= minimumSpan).help("放大时间轴")
            }
            if toolbarWidth >= 610 {
                Button(action: locateRally) { Image(systemName: "scope") }
                    .disabled(model.selection == nil).help("定位本球")
            }
        }
        .fixedSize()
    }

    private func locateRally() {
        guard let clip = model.selection else { return }
        setWindow(span: clip.duration + 1.6, around: railOffset((clip.start + clip.end) / 2))
        if model.position < clip.start || model.position > clip.end { model.seek(to: clip.start) }
    }

    private func viewMenu(_ actions: FixedTimelineActions, narrow: Bool) -> some View {
        Menu {
            Button(foldedClock == nil ? "折叠空档" : "展开空档") {
                model.setFoldedRallyTimeline(!model.foldsRallyTimeline)
            }.disabled(!model.foldsRallyTimeline && !model.canFoldRallyTimeline)
            if foldedClock == nil { eventMenu }
            if narrow { rateMenu }
            Toggle("缩略图显示全部选段", isOn: $fullOverview)
            if model.usesSelectionClock || foldedClock != nil {
                Toggle("播放线显示原片时间", isOn: $showsSourceClock)
            }
            Divider()
            Button("分析范围", action: actions.showScope)
            Button("收起时间轴", action: actions.collapse)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "slider.horizontal.3")
                if !narrow { Text("视图") }
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("时间轴视图")
        .help("折叠空档、事件、分析范围与收起时间轴")
    }

    private var navigationBounds: AnalysisRange {
        fixed != nil && !fullOverview
            ? displayedRange(model.gameRange(model.reviewGame))
            : AnalysisRange(start: 0, end: railDuration)
    }

    private var overview: some View {
        let bounds = navigationBounds
        let clips = fullOverview ? model.rallies : model.visibleRallies
        let visible = window
        let length = max(0.001, bounds.duration)
        let current = railOffset(model.position)
        return HStack(spacing: 9) {
            Text(preciseTime(bounds.start, digits: 0))
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let scale = width / length
                let left = max(0, (visible.start - bounds.start) * scale)
                let right = min(width, (visible.end - bounds.start) * scale)
                Canvas { context, size in
                    for clip in clips {
                        if foldedClock != nil && !model.isFoldableRally(clip) { continue }
                        let x = (railOffset(clip.start) - bounds.start) * scale
                        let w = (railOffset(clip.end) - railOffset(clip.start)) * scale
                        let rect = CGRect(x: x, y: 5, width: max(2, w), height: size.height - 10)
                        let color = clip.id == model.selectedID ? studioBlue : steel.opacity(0.35)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
                    }
                    if right > left {
                        let box = CGRect(x: left, y: 0.8, width: max(2, right - left), height: size.height - 1.6)
                        let outline = Path(roundedRect: box, cornerRadius: 4)
                        context.fill(outline, with: .color(studioBlue.opacity(0.10)))
                        context.stroke(outline, with: .color(studioBlue.opacity(0.8)), lineWidth: 1.3)
                    }
                    let cursor = CGRect(x: (current - bounds.start) * scale - 1, y: 0, width: 2, height: size.height)
                    context.fill(Path(cursor), with: .color(studioBlue))
                }
                .background(canvas).clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard abs(value.translation.width) >= 3 else { return }
                        let anchor: Double
                        if case let .pan(original) = drag { anchor = original }
                        else {
                            guard drag == nil else { return }
                            model.pausePlayback()
                            let origin = value.startLocation.x
                            anchor = origin >= left && origin <= right ?
                                (visible.start + visible.end) / 2 : bounds.start + origin / scale
                            drag = .pan(anchor)
                        }
                        let span = min(length, visible.duration)
                        let target = anchor + value.translation.width / scale
                        let center = min(bounds.end - span / 2, max(bounds.start + span / 2, target))
                        setWindow(span: span, around: center)
                    }
                    .onEnded { value in
                        if case .pan = drag { drag = nil; return }
                        guard drag == nil, model.playbackReady else { return }
                        let offset = min(bounds.end - 0.001, max(bounds.start, bounds.start + value.location.x / scale))
                        model.scrubTimeline(to: sourceTime(offset))
                    })
            }
            Text(preciseTime(bounds.end, digits: 0))
        }
        .frame(height: 19)
        .font(.caption2.monospacedDigit()).foregroundStyle(steel)
        .help("点击跳转，拖动蓝框平移时间轴。视图菜单可切换全部选段")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("缩略时间轴")
        .accessibilityValue(preciseTime(current, digits: 1))
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 1.0 : -1.0
            model.scrubTimeline(to: sourceTime(min(bounds.end - 0.001, max(bounds.start, current + delta))))
        }
    }


    private var otherToolbar: some View {
        HStack(spacing: 6) {
            Text("时间轴").font(.headline).foregroundStyle(accent).fixedSize()
            if knife == nil, model.editorPane == .rallies, let clip = model.selection,
               let index = model.visibleRallies.firstIndex(where: { $0.id == clip.id }) {
                rallyStatus(clip, number: index + 1)
                    .padding(.horizontal, 7).frame(height: 24)
                    .background(canvas, in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text(preciseTime(window.start, digits: 1) + " – " + preciseTime(window.end, digits: 1))
                    .foregroundStyle(steel).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "minus.magnifyingglass").accessibilityHidden(true)
            Slider(value: Binding(get: { zoomAmount }, set: { amount in zoom(to: amount) }), in: 0...1)
                .frame(minWidth: 55, idealWidth: 90, maxWidth: 120)
                .accessibilityLabel("时间轴缩放")
                .help("滑动缩放，也可以在时间轴上捏合")
            Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
            gameControl
            Divider().frame(height: 14)
            if model.editorPane == .rallies {
                Button {
                    model.setFoldedRallyTimeline(!model.foldsRallyTimeline)
                } label: {
                    Label(foldedClock == nil ? "折叠空档" : "展开空档",
                          systemImage: foldedClock == nil ? "rectangle.split.3x1" : "arrow.left.and.right")
                }
                .buttonStyle(RailToolStyle(highlighted: foldedClock != nil))
                .accessibilityAddTraits(foldedClock == nil ? [] : .isSelected)
                .help(foldedClock == nil ? "折叠回合之间的空档，保留连播设置" : "切回原片时间轴")
                .disabled(!model.foldsRallyTimeline && !model.canFoldRallyTimeline)
            }
            if foldedClock == nil {
                eventMenu
                if hasEventTrack { TimelineEventLegendButton() }
            }
            Button("定位回合") {
                guard let clip = model.selection else { return }
                setWindow(span: clip.duration + 1.6, around: railOffset((clip.start + clip.end) / 2))
                if model.position < clip.start || model.position > clip.end { model.seek(to: clip.start) }
            }
            .disabled(model.selection == nil)
        }
        .buttonStyle(RailToolStyle())
        .foregroundStyle(steel)
    }

    private func contextBar(events: [TimelineEvent], focusedMarker: ScoreMarker?) -> some View {
        HStack(spacing: 4) {
            if fixed == nil && model.editorPane == .rallies && selectedRange == nil && model.currentGap == nil {
                if knifeAvailable && foldedClock == nil && !reviewing {
                    Button {
                        model.pausePlayback()
                        activeScore = nil
                        activeEvent = nil
                        knife = knife == nil ? RallyKnife() : nil
                    } label: { Label("回合刀", systemImage: "scissors") }
                    .buttonStyle(RailToolStyle(highlighted: knife != nil))
                    .fixedSize().disabled(!model.playbackReady || drag != nil)
                    .help("在回合行点两次，或拖出范围，预览后再添加")
                }
                if knife == nil {
                    if compactReviewTools { editTools.labelStyle(.iconOnly) }
                    else { editTools }
                }
            }
            if !reviewing && (model.editorPane != .rallies || selectedRange != nil) {
                playheadScoreMenu
            }
            Spacer(minLength: 2)
            if let knife {
                Text(knife.hint(model)).foregroundStyle(knife.problem(model) == nil ? steel : pointRed)
                    .lineLimit(1)
                Spacer()
            } else if fixed != nil, hasEventTrack, selectedRange == nil {
                eventNavigation(events)
                TimelineEventLegendButton()
            } else if foldedClock != nil {
                if activeScore != nil, let marker = focusedMarker {
                    scoreTools(marker)
                } else {
                    Label("空档已折叠 · 拖两端修剪", systemImage: "scissors")
                        .foregroundStyle(steel).lineLimit(1)
                    Spacer()
                }
            } else if let selectedRange {
                let selectedTime = preciseTime(model.navigationOffset(at: selectedRange.start), digits: 2) + " – " +
                    preciseTime(model.navigationOffset(at: selectedRange.end), digits: 2)
                Text(selectedTime)
                    .fontWeight(.semibold).monospacedDigit().lineLimit(1)
                    .accessibilityLabel("所选时间段 · " + selectedTime)
                    .foregroundStyle(accent)
                Spacer(minLength: 0)
                Button { model.previewTimelineRange(selectedRange) } label: {
                    Label("预览", systemImage: "play.fill")
                }
                rangeAction(selectedRange).buttonStyle(.borderedProminent)
                Menu("导出") { exportButtons(for: selectedRange) }
                removeEnclosedButton(selectedRange)
                Button { self.selectedRange = nil } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("清除时间段")
            } else if hasEventTrack, activeEvent != nil || focusedMarker == nil {
                eventNavigation(events)
            } else if let marker = focusedMarker {
                scoreTools(marker)
            } else {
                Text("拖动回合行空白处选段，拖动回合两端调整长短")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
        }
        .buttonStyle(RailToolStyle())
        .frame(minHeight: 28)
    }

    private var playheadScoreMenu: some View {
        Menu("播放点记分") {
            Button(model.scoreboard.leftName + "得分") { model.scoreAtPlayhead(.left) }
            Button(model.scoreboard.rightName + "得分") { model.scoreAtPlayhead(.right) }
        }
        .fixedSize()
        .help("在竖线所在时间记分")
    }

    private var editTools: some View {
        let clip = model.selection
        let pending = clip.map { model.reviewStep(for: $0) == .boundaries } ?? false
        return HStack(spacing: 2) {
            if foldedClock == nil {
                QuickAddRallyButton(model: model, shortTitle: fixed != nil, action: quickAdd)
            }
            Group {
                if pending {
                    Button("确认") { if let clip { model.confirmBoundaries(for: clip) } }
                        .background(gold.opacity(0.38), in: RoundedRectangle(cornerRadius: 6))
                        .help("确认本球剪点（C）")
                }
                Button { model.setRallyEdgeAtPlayhead(start: true) } label: {
                    Label("入点", systemImage: "arrow.right.to.line")
                }
                    .help("把播放线设为入点（I）")
                    .disabled(!model.canSetRallyEdgeAtPlayhead(start: true))
                Button { model.setRallyEdgeAtPlayhead(start: false) } label: {
                    Label("出点", systemImage: "arrow.left.to.line")
                }
                    .help("把播放线设为出点（O）")
                    .disabled(!model.canSetRallyEdgeAtPlayhead(start: false))
                Button {
                    requestSplit()
                } label: { Label("拆分", systemImage: fixed == nil ? "rectangle.split.2x1" : "scissors") }
                    .help("从播放线拆分（S）").disabled(!model.canSplitSelection)
                if fixed == nil {
                    Button("微调") { showingTrimTools.toggle() }
                        .help("逐帧调整入点和出点")
                }
            }.disabled(clip == nil || clip?.excludedAsDuplicate == true)
            Menu {
                if fixed != nil {
                    Button("逐帧微调…") { showingTrimTools = true }
                        .disabled(clip == nil || clip?.excludedAsDuplicate == true)
                    if knifeAvailable && foldedClock == nil && !reviewing {
                        Button("回合刀 · 画出新回合") {
                            model.pausePlayback()
                            activeScore = nil
                            activeEvent = nil
                            knife = RallyKnife()
                        }.disabled(!model.playbackReady)
                    }
                }
                if !reviewing {
                    playheadScoreMenu
                    Divider()
                }
                Group {
                    Button("定位入点") { model.locateRallyEdge(start: true) }
                    Button("定位出点") { model.locateRallyEdge(start: false) }
                    Divider()
                    Button("延长片尾 0.5 秒") { model.extendSelectionReaction() }.disabled(!model.canExtendSelectionReaction)
                    Button("合并下一段") { requestMerge(model.mergeSelectionIDs) }.disabled(!model.canMergeSelection)
                    Divider()
                    Button("删除本球", role: .destructive) { if let clip { requestDeletion([clip.id]) } }
                }.disabled(clip == nil || clip?.excludedAsDuplicate == true)
            } label: {
                Image(systemName: "ellipsis.circle").font(.body).accessibilityLabel("更多剪辑工具")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
            .help("播放点记分、定位剪点、延长片尾、合并或删除")
        }
        .controlSize(.small).fixedSize()
        .disabled(drag != nil)
        .popover(isPresented: $showingTrimTools) {
            VStack(spacing: 8) {
                RallyBoundaryRow(model: model, start: true)
                RallyBoundaryRow(model: model, start: false)
            }
            .padding(12).frame(width: 285)
        }
    }

    private var eventMenu: some View {
        Menu(hasEventTrack ? "事件已开" : "事件") {
            if model.timelineEvents != nil {
                Toggle("显示事件轨", isOn: $showsEventTrack)
            }
            Button(model.timelineEvents == nil ? "标记关键事件" : "重新扫描关键事件") {
                activeEvent = nil
                showsEventTrack = true
                model.requestTimelineEvents()
            }
            .disabled(model.rangeStart != nil)
            if model.timelineEvents != nil {
                Picker("事件状态", selection: $statusFilter) {
                    Text("检测与推断").tag(nil as TimelineEvent.Status?)
                    ForEach(TimelineEvent.Status.allCases, id: \.self) { status in
                        Text(status.rawValue).tag(Optional(status))
                    }
                }
                Picker("显示类型", selection: $eventFilter) {
                    Text("全部事件").tag(nil as TimelineEvent.Kind?)
                    ForEach(TimelineEvent.Kind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(Optional(kind))
                    }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("扫描分析范围，在时间轴上查看画面候选和声音峰值")
    }

    private func eventNavigation(_ events: [TimelineEvent]) -> some View {
        let game = model.gameRange(model.reviewGame)
        let local = events.filter { game.start <= $0.time && $0.time < game.end }
        let index = activeEvent.flatMap { local.firstIndex(of: $0) }
        let previous = index.flatMap { $0 > 0 ? local[$0 - 1] : nil }
            ?? (index == nil ? local.last { $0.time < model.position } : nil)
        let next = index.flatMap { $0 + 1 < local.count ? local[$0 + 1] : nil }
            ?? (index == nil ? local.first { $0.time >= model.position } : nil)
        return Group {
            Text(activeEvent.map(eventDescription) ?? "拖动回合行空白处选段，拖动回合两端调整长短")
                .foregroundStyle(activeEvent == nil ? .secondary : .primary).monospacedDigit().lineLimit(1)
            if let activeEvent {
                Button("判断依据") { showingEvidence = true }
                    .popover(isPresented: $showingEvidence) { evidencePanel(activeEvent) }
            }
            Spacer(minLength: 0)
            Button { if let previous { focus(previous) } } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("上个事件").help("上个事件").disabled(previous == nil)
            Button { if let next { focus(next) } } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("下个事件").help("下个事件").disabled(next == nil)
        }
    }

    private func evidencePanel(_ event: TimelineEvent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(eventDescription(event)).font(.headline)
            if let range = event.interval {
                Text("原片范围  " + preciseTime(range.lowerBound) + " – " + preciseTime(range.upperBound))
                    .monospacedDigit()
            }
            Text(event.observationReason).fixedSize(horizontal: false, vertical: true)
            ForEach(event.sources, id: \.self) { key in
                Button {
                    showingEvidence = false
                    model.seek(to: key.time)
                } label: {
                    let source = TimelineEvent(time: key.time, kind: key.kind, side: key.side)
                    Text(eventDescription(source))
                }.buttonStyle(.link)
            }
            if event.status != .inferred && event.kind != .serviceLet {
                Divider()
                HStack {
                    Button("保留") { decide(event, .retain) }
                    Button("排除") { decide(event, .exclude) }
                    Button("恢复自动判断") { decide(event, nil) }
                }
            }
        }.padding(16).frame(width: 340, alignment: .leading)
    }

    private func decide(_ event: TimelineEvent, _ decision: RallyReconstruction.Decision?) {
        showingEvidence = false
        model.reviewEvent(event, decision: decision)
    }

    private func focus(_ event: TimelineEvent) {
        selectedRange = nil
        activeScore = nil
        activeEvent = event
        model.seek(to: event.time)
    }

    private func eventDescription(_ event: TimelineEvent) -> String {
        event.title + event.sideLabel + " · " + preciseTime(model.navigationOffset(at: event.time), digits: 2)
    }

    private var gameControl: some View {
        let games = model.selectedGames
        let title = "第\(model.selectedGameNumber(at: model.reviewGame.start))\(model.scoreboard.unit)"
        return Group {
            if hasGameTabs {
                Button("整" + model.scoreboard.unit, action: showWholeGame)
                    .help("在时间轴显示" + title + "全貌")
            } else if games.count > 1 {
                Menu {
                    ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                        let name = "第\(index + 1)\(model.scoreboard.unit)"
                        Button { selectedRange = nil; model.showReviewGame(game.id) } label: {
                            if game.id == model.reviewGame.id {
                                Label(name, systemImage: "checkmark")
                            } else {
                                Text(name)
                            }
                        }
                    }
                } label: {
                    Text(title)
                } primaryAction: {
                    showWholeGame()
                }
                .menuStyle(.borderedButton)
                .help("点局名显示整局，点箭头切换分局")
            } else {
                Button(title, action: showWholeGame)
                    .help("在时间轴显示整局")
            }
        }
        .fixedSize()
    }

    private var minimumSpan: Double { min(railDuration, max(0.5, model.frameStep * 12)) }

    private var zoomAmount: Double {
        guard railDuration > minimumSpan, window.duration > 0 else { return 0 }
        return min(1, max(0, log(railDuration / window.duration) / log(railDuration / minimumSpan)))
    }

    private var zoomAnchor: Double {
        let range = window
        let current = railOffset(model.position)
        return (range.start...range.end).contains(current) ? current : (range.start + range.end) / 2
    }

    private func zoom(to fraction: Double) {
        guard railDuration > minimumSpan else { return }
        let length = railDuration * pow(minimumSpan / railDuration, fraction)
        setWindow(span: length, around: zoomAnchor)
    }

    private func pan(by seconds: Double) {
        model.pausePlayback()
        setWindow(span: window.duration, around: (window.start + window.end) / 2 + seconds)
    }

    private func setWindow(span: Double, around center: Double) {
        let view = navigationBounds.editingWindow(around: center, span: max(minimumSpan, span))
        let range = AnalysisRange(start: sourceTime(view.start), end: sourceTime(view.end, preferPreviousEnd: true))
        if model.timelineWindow != range { model.timelineWindow = range }
    }

    private var panTrack: some View {
        let span = window.duration
        let duration = railDuration
        let scrollable = max(0, duration - span)
        return HStack(spacing: 6) {
            Image(systemName: "arrow.left.and.right")
                .font(.caption.weight(.semibold)).foregroundStyle(steel).frame(width: 24)
            GeometryReader { geometry in
                let width = geometry.size.width
                let thumb = min(width, max(24, width * span / max(0.001, duration)))
                let trackWidth = max(1, width - thumb)
                let offset = scrollable > 0 ? trackWidth * window.start / scrollable : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(canvas).frame(height: 6)
                    Capsule().fill(steel.opacity(scrollable > 0 ? 0.32 : 0.10))
                        .overlay(alignment: .center) {
                            if scrollable > 0 {
                                Image(systemName: "line.3.horizontal").font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(accent)
                            }
                        }
                        .frame(width: thumb, height: 13)
                        .offset(x: offset)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let anchor: Double
                        if case let .pan(start) = drag {
                            anchor = start
                        } else {
                            guard drag == nil else { return }
                            model.pausePlayback()
                            let onThumb = (offset...(offset + thumb)).contains(value.startLocation.x)
                            let start = onThumb ? offset : value.startLocation.x - thumb / 2
                            anchor = Double(start)
                            drag = .pan(anchor)
                        }
                        let start = (anchor + Double(value.translation.width)) / Double(trackWidth) * scrollable
                        setWindow(span: span, around: start + span / 2)
                    }
                    .onEnded { _ in if case .pan = drag { drag = nil } })
            }
        }
        .frame(height: 17)
        .allowsHitTesting(scrollable > 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("左右滑动时间轴")
        .accessibilityValue(preciseTime(window.start, digits: 1))
        .accessibilityAdjustableAction { direction in
            guard scrollable > 0 else { return }
            switch direction {
            case .increment: pan(by: span * 0.25)
            case .decrement: pan(by: -span * 0.25)
            @unknown default: break
            }
        }
        .help(scrollable > 0 ? "左右拖动查看其他时间，播放线和回合选择会留在原位" : "放大时间轴后可左右拖动")
    }

    private func track(_ rail: Rail, markers: [ScoreMarker], focusedID: ScoreMarker.ID?, events: [TimelineEvent]) -> some View {
        let numbers = Dictionary(uniqueKeysWithValues: model.visibleRallies.enumerated().map { ($0.element.id, $0.offset + 1) })
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.956, green: 0.97, blue: 0.985))
                .contentShape(Rectangle())
                .gesture(railDrag(rail, selectsRange: false))
                .help("拖动移动播放线")
                .accessibilityHidden(true)
            ruler(rail)
            Color.clear.frame(width: rail.width, height: rail.laneHeight)
                .contentShape(Rectangle())
                .gesture(railDrag(rail, selectsRange: foldedClock == nil))
                .contextMenu { if foldedClock == nil { timelineMenu() } }
                .help(foldedClock == nil ? "框选两个完整回合可合并为一球，按 Delete 删除框内完整回合，也可添加或导出" : "拖动播放线浏览回合")
                .position(x: rail.width / 2, y: rail.rallyY)
                .accessibilityHidden(true)
            if let selectedRange, rail.sourceOffset(selectedRange.end) > rail.range.start,
               rail.sourceOffset(selectedRange.start) < rail.range.end {
                let left = rail.x(selectedRange.start), right = rail.x(selectedRange.end)
                Rectangle().fill(gold.opacity(0.27))
                    .overlay { Rectangle().strokeBorder(amberInk.opacity(0.75), lineWidth: 1) }
                    .frame(width: max(2, right - left), height: rail.laneHeight)
                    .position(x: (left + right) / 2, y: rail.rallyY)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ForEach(model.scoreboard.gameStarts.filter(rail.contains), id: \.self) { time in
                Rectangle().fill(accent.opacity(0.30))
                    .frame(width: 1, height: rail.height - rail.rulerHeight)
                    .position(x: rail.x(time), y: rail.lineY)
                    .allowsHitTesting(false)
            }
            let clips = foldedClock == nil ? model.rallies : model.rallies.filter { model.isFoldableRally($0) }
            ForEach(clips.filter { rail.sourceOffset($0.start) < rail.range.end && rail.sourceOffset($0.end) > rail.range.start && rail.sourceOffset($0.end) > rail.sourceOffset($0.start) }) { clip in
                clipBand(clip, number: numbers[clip.id], rail: rail).zIndex(model.selectedID == clip.id ? 2 : 1)
            }
            ForEach(markers.filter { rail.contains(displayTime($0)) }) { marker in
                scoreMarker(marker, rail: rail, focused: marker.id == focusedID)
                    .allowsHitTesting(knife == nil)
                    .zIndex(marker.id == focusedID ? 4 : 3)
            }
            if rail.eventHeight > 0, let interval = activeEvent?.interval {
                let left = rail.x(interval.lowerBound), right = rail.x(interval.upperBound)
                Capsule().fill(accent.opacity(0.15))
                    .frame(width: max(1, right - left), height: rail.eventHeight - 2)
                    .position(x: (left + right) / 2, y: rail.eventY)
                    .allowsHitTesting(false)
            }
            ForEach(eventGroups(events, rail: rail)) { group in
                eventMarker(group, rail: rail)
                    .zIndex(group.events.contains(where: { $0.id == activeEvent?.id }) ? 4 : 3)
            }
            if !rail.seams.isEmpty {
                ForEach(rail.seams.filter { rail.range.start < $0 && $0 < rail.range.end }, id: \.self) { seam in
                    Image(systemName: "scissors")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(steel)
                        .position(x: rail.xOffset(seam), y: rail.laneDivider)
                        .allowsHitTesting(false).accessibilityHidden(true).zIndex(3)
                }
            }
            if let knife {
                knifeOverlay(knife, rail: rail).zIndex(6)
            }
            if rail.contains(model.position) {
                Text(preciseTime(fixed != nil && showsSourceClock ? model.position : model.navigationOffset(at: model.position), digits: 1))
                    .font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 5).frame(height: 17)
                    .background(accent, in: RoundedRectangle(cornerRadius: 4))
                    .position(x: min(rail.width - 37, max(37, rail.x(model.position))), y: rail.rulerHeight / 2)
                    .allowsHitTesting(false).accessibilityHidden(true).zIndex(5)
                Rectangle().fill(studioBlue)
                    .frame(width: 1.5, height: rail.height - rail.rulerHeight)
                    .position(x: rail.x(model.position), y: rail.lineY)
                    .allowsHitTesting(false).accessibilityHidden(true).zIndex(5)
            }
        }
        .coordinateSpace(name: "rallyTimeline")
    }

    // Decide which handle was grabbed from the original bounds, even when
    // the pointer moves past the opposite handle or the viewport edge.
    private func knifeDrag(_ value: DragGesture.Value, from original: RallyKnife, rail: Rail) -> RallyKnife {
        let anchor = value.startLocation.x, x = value.location.x
        func distance(_ time: Double?) -> CGFloat {
            guard let time, rail.contains(time) else { return .infinity }
            return abs(rail.x(time) - anchor)
        }
        let left = distance(original.start), right = distance(original.end)
        if min(left, right) <= 9 && original.start != nil && original.end != nil {
            var result = original
            result.mark(sourceTime(rail.timeOffset(at: x), preferPreviousEnd: right < left), start: left <= right)
            return result
        }
        return RallyKnife(start: rail.time(at: min(anchor, x)),
                          end: sourceTime(rail.timeOffset(at: max(anchor, x)), preferPreviousEnd: true))
    }

    // Only intercept the rally lane. The ruler and other lanes remain scrub surfaces.
    private func knifeOverlay(_ draft: RallyKnife, rail: Rail) -> some View {
        let color = draft.problem(model) == nil ? studioBlue : pointRed
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: rail.width, height: rail.laneHeight)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($knifeOrigin) { _, origin, _ in
                        if origin == nil { origin = draft }
                    }
                    .onChanged { value in
                        guard knife != nil else { return }
                        drag = .playhead
                        model.seek(to: rail.time(at: value.location.x))
                        if abs(value.translation.width) >= 4 {
                            knife = knifeDrag(value, from: knifeOrigin ?? draft, rail: rail)
                        }
                    }
                    .onEnded { value in
                        defer { drag = nil }
                        guard knife != nil else { return }
                        if abs(value.translation.width) >= 4 { return }
                        let initial = knifeOrigin ?? draft
                        let x = value.location.x
                        let time = rail.time(at: x)
                        let first: Bool
                        if let start = initial.start, let end = initial.end {
                            first = abs(time - start) < abs(time - end)
                        } else {
                            first = initial.start == nil || initial.problem(model) != nil
                        }
                        knife?.mark(sourceTime(rail.timeOffset(at: x), preferPreviousEnd: !first), start: first)
                    })
            if let range = draft.range {
                let a = rail.x(range.start), b = rail.x(range.end)
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.2))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1.5) }
                    .frame(width: max(0, b - a), height: rail.laneHeight - 2)
                    .offset(x: a, y: 1).allowsHitTesting(false)
            }
            ForEach([true, false], id: \.self) { first in
                if let edge = first ? draft.start : draft.end, rail.contains(edge) {
                    Text(first ? "起" : "终").font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 18, height: rail.laneHeight - 2)
                        .background(color, in: RoundedRectangle(cornerRadius: 4))
                        .position(x: rail.x(edge), y: rail.laneHeight / 2)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: rail.width, height: rail.laneHeight)
        .position(x: rail.width / 2, y: rail.rallyY)
    }

    private func railDrag(_ rail: Rail, selectsRange: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("rallyTimeline"))
            .onChanged { updateRailDrag($0, rail: rail, selectsRange: selectsRange) }
            .onEnded { value in
                defer { drag = nil }
                guard model.operation == nil else { return }
                if selectsRange, abs(value.translation.width) >= 4 {
                    updateRailDrag(value, rail: rail, selectsRange: true)
                } else {
                    if selectsRange { selectedRange = nil }
                    seekOnRail(rail.time(at: value.location.x))
                }
            }
    }

    private func updateRailDrag(_ value: DragGesture.Value, rail: Rail, selectsRange: Bool) {
        guard model.operation == nil else { return }
        if !selectsRange {
            drag = .playhead
            seekOnRail(rail.time(at: value.location.x))
            return
        }
        activeEvent = nil
        activeScore = nil
        drag = .range
        guard abs(value.translation.width) >= 4 else {
            selectedRange = nil
            return
        }
        selectedRange = model.timelineRange(from: rail.timeOffset(at: value.startLocation.x), to: rail.timeOffset(at: value.location.x))
        if let selectedRange { model.seek(to: value.translation.width < 0 ? selectedRange.start : selectedRange.end) }
    }

    private func seekOnRail(_ time: Double) {
        if foldedClock != nil { model.scrubTimeline(to: time) }
        else { model.seek(to: time) }
    }

    private func addSelection(_ range: AnalysisRange) {
        if model.addManual(in: range) {
            selectedRange = nil
            revealAddedRally()
        }
    }

    @ViewBuilder private func rangeAction(_ range: AnalysisRange) -> some View {
        let ids = model.rallyIDs(inside: range)
        if ids.count == 2 {
            Button("合并为一球") { requestMerge(ids) }
                .disabled(model.mergePair(ids) == nil)
                .help("预览相邻两球，调整起点和终点后确认合并")
        } else {
            Button("添加为回合") { addSelection(range) }
                .disabled(!model.canInsertRally(in: range)).help("A 添加选段并确认剪点，不能跨局或覆盖已有回合")
        }
    }

    @ViewBuilder private func removeEnclosedButton(_ range: AnalysisRange) -> some View {
        let ids = model.rallyIDs(inside: range)
        if !ids.isEmpty {
            Button(role: .destructive) { requestDeletion(ids) } label: {
                Label("删除 \(ids.count) 球", systemImage: "trash").foregroundStyle(pointRed)
            }.help("只删除完整框选的回合，保留边缘未选全的回合")
        }
    }

    @ViewBuilder private func timelineMenu(clip: Rally? = nil) -> some View {
        if let selectedRange {
            rangeAction(selectedRange)
            Button("预览所选时间段") { model.previewTimelineRange(selectedRange) }
            Divider()
            exportButtons(for: selectedRange)
            Divider()
            removeEnclosedButton(selectedRange)
            Button("清除时间段") { self.selectedRange = nil }
        } else if let clip {
            if !clip.excludedAsDuplicate, model.reviewStep(for: clip) == .boundaries {
                Button("确认完整") { model.confirmBoundaries(for: clip) }
                Divider()
            }
            Button("导出 GIF…") {
                if let draft = model.rallyClipDraft(for: clip) { model.saveCroppedClip(draft, as: .gif) }
            }
            Button("导出 MP4…") {
                if let draft = model.rallyClipDraft(for: clip) { model.saveCroppedClip(draft, as: .mp4) }
            }
            Button("裁剪或加字再导出…") { model.cropClip(from: clip) }
        } else {
            Button("从播放点加回合") { if model.addManual() { revealAddedRally() } }
        }
    }

    @ViewBuilder private func exportButtons(for range: AnalysisRange) -> some View {
        Button("导出 GIF…") {
            if let draft = model.timelineClipDraft(for: range) { model.saveCroppedClip(draft, as: .gif) }
        }
        Button("导出 MP4…") {
            if let draft = model.timelineClipDraft(for: range) { model.saveCroppedClip(draft, as: .mp4) }
        }
        Button("裁剪或加字再导出…") { model.cropTimelineClip(range) }
    }

    private func ruler(_ rail: Rail) -> some View {
        let divisions = max(2, min(7, Int(rail.usable / 75)))
        return ZStack(alignment: .topLeading) {
            ForEach(0...divisions, id: \.self) { index in
                let seconds = rail.range.start + rail.range.duration * Double(index) / Double(divisions)
                let x = rail.xOffset(seconds)
                Rectangle().fill(line).frame(width: 1, height: rail.height - rail.rulerHeight)
                    .position(x: x, y: rail.lineY)
                Text(preciseTime(seconds, digits: rail.range.duration < 5 ? 2 : 0))
                    .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    .position(x: max(28, min(rail.width - 28, x)), y: 10)
            }
            Rectangle().fill(line).frame(height: 1).position(x: rail.width / 2, y: rail.laneDivider)
            if rail.eventHeight > 0 {
                Rectangle().fill(line).frame(height: 1).position(x: rail.width / 2, y: rail.height - rail.eventHeight)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func eventGroups(_ events: [TimelineEvent], rail: Rail) -> [EventGroup] {
        // A 16-point marker has room for only one click target per column.
        // Keep every event in the group so zooming and browsing never lose data.
        let columns = max(1, Int(rail.usable / 16))
        let width = rail.usable / CGFloat(columns)
        var groups: [EventGroup] = []
        var indices: [EventGroup.ID: Int] = [:]
        let start = rail.sourceAt(rail.range.start)
        let first = events.firstIndex(atOrAfter: start, by: \.time)
        for event in events[first...] {
            let offset = rail.sourceOffset(event.time)
            if offset > rail.range.end { break }
            guard offset >= rail.range.start, rail.visible(event.time) else { continue }
            let x = rail.xOffset(offset)
            let column = min(columns - 1, max(0, Int((x - rail.margin) / width)))
            let sound = event.kind == .impact || event.kind == .softImpact
            let lane = sound ? 2 : event.status == .inferred ? 1 : 0
            let key = EventGroup.ID(lane: lane, column: column)
            if let index = indices[key] {
                groups[index].events.append(event)
            } else {
                indices[key] = groups.count
                let columnX = rail.margin + (CGFloat(column) + 0.5) * width
                groups.append(EventGroup(id: key, firstX: x, columnX: columnX, events: [event]))
            }
        }
        return groups
    }

    private func eventMarker(_ group: EventGroup, rail: Rail) -> some View {
        let event = group.events[0]
        let isGroup = group.events.count > 1
        let containsActiveEvent = group.events.contains { $0.id == activeEvent?.id }
        let mark = TimelineEventMark(kind: event.kind, status: event.status, side: event.side)
        let color = isGroup ? steel : mark.tint
        let title = isGroup ? "\(group.events.count) 个重叠事件" : eventDescription(event)
        return Button {
            if isGroup { openEventGroup = group } else { focus(event) }
        } label: {
            Group {
                if isGroup {
                    Text(group.events.count, format: .number)
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
                        .padding(.horizontal, 1)
                        .frame(width: 15, height: 12)
                        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                } else {
                    mark
                }
            }
            .frame(width: 16, height: 16)
            .background {
                if containsActiveEvent { Circle().strokeBorder(color, lineWidth: 1.4) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: group.x, y: rail.eventY + CGFloat(group.id.lane - 1) * 16)
        .help(isGroup ? title + "，点击逐个查看" : title + "\n" + event.observationReason)
        .accessibilityLabel(title)
    }

    private func eventGroupPanel(_ group: EventGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(group.events.count) 个重叠事件").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(group.events) { event in
                        Button {
                            openEventGroup = nil
                            focus(event)
                        } label: {
                            HStack {
                                TimelineEventMark(kind: event.kind, status: event.status, side: event.side)
                                    .frame(width: 16)
                                Text(eventDescription(event)).monospacedDigit().lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: min(240, CGFloat(group.events.count) * 24))
        }
        .padding(12)
        .frame(width: 255, alignment: .leading)
    }

    private func clipBand(_ clip: Rally, number: Int?, rail: Rail) -> some View {
        let bounds = clipBounds(clip)
        let startX = rail.x(bounds.start), endX = rail.x(bounds.end)
        let enclosed = selectedRange.map { $0.start <= clip.start && clip.end <= $0.end } ?? false
        let selected = knife == nil && selectedRange == nil && model.selectedID == clip.id
        let step = model.reviewStep(for: clip)
        let noServe = model.scoreboard.isNoServeSegment(clip)
        let marks = clip.markDescription
        let width = max(4, endX - startX)
        let height = min(34, rail.laneHeight - 8)
        let fill = clip.included ? studioBlue.opacity(0.19) : panel
        let face = RoundedRectangle(cornerRadius: 5)
                .fill(enclosed ? gold : selected ? Color(red: 0.73, green: 0.86, blue: 1) : fill)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(selected ? accent : steel.opacity(0.5),
                                      style: StrokeStyle(lineWidth: selected ? 1.5 : 1,
                                                         dash: step == .boundaries ? [3, 2] : []))
                }
                .overlay(alignment: .bottom) {
                    if let color = clip.labelColor {
                        Capsule().fill(color.swatch).frame(height: 2)
                            .padding(.horizontal, 2).padding(.bottom, 1)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    if endX - startX >= 31 {
                        HStack(spacing: 3) {
                            if clip.highlightStars > 0 {
                                HStack(spacing: 0) {
                                    ForEach(0..<clip.highlightStars, id: \.self) { _ in
                                        Image(systemName: "star.fill").foregroundStyle(amberInk)
                                    }
                                }.font(.system(size: width < 66 ? 8 : 10))
                            } else {
                                Image(systemName: noServe ? "film" : step.symbol).foregroundStyle(step.tint)
                            }
                            if let number, width >= (selected ? 62 : 48) {
                                Text(selected && width >= 98 ? "第 \(number) 球" : "\(number)").monospacedDigit()
                            }
                        }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .allowsHitTesting(false)
                    }
                }
        return ZStack(alignment: .topLeading) {
            Group {
                if foldedClock != nil {
                    face.frame(width: width, height: height)
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            let fraction = min(1, max(0, tap.location.x / width))
                            let requested = rail.time(at: startX + (endX - startX) * fraction)
                            let inside = max(clip.start, min(clip.end - 2.0 / 60_000, requested))
                            model.select(clip, at: inside)
                        })
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { model.select(clip) }
                } else {
                    Button {
                        selectedRange = nil
                        model.select(clip)
                    } label: { face }
                    .buttonStyle(.plain)
                    .frame(width: width, height: height)
                }
            }
            .contextMenu { timelineMenu(clip: clip) }
            .position(x: (startX + endX) / 2, y: rail.rallyY)
            .accessibilityLabel("回合 \(preciseTime(model.navigationOffset(at:bounds.start))) 至 \(preciseTime(model.navigationOffset(at:bounds.end)))，\(step.title(for: clip, noServe: noServe))")
            .accessibilityHint(marks)
            if selected && !clip.excludedAsDuplicate {
                let separation = max(0, (20 - width) / 2)
                if rail.contains(bounds.start) { clipHandle(clip, start: true, at: startX - separation, rail: rail) }
                if rail.contains(bounds.end) { clipHandle(clip, start: false, at: endX + separation, rail: rail) }
            }
        }
    }

    private func clipBounds(_ clip: Rally) -> AnalysisRange {
        if let trim = activeTrim, trim.id == clip.id { return trim.proposed }
        return AnalysisRange(start: clip.start, end: clip.end)
    }

    private func clipHandle(_ clip: Rally, start: Bool, at x: CGFloat, rail: Rail) -> some View {
        let label = start ? "入点" : "出点"
        return RoundedRectangle(cornerRadius: 3).fill(accent)
            .overlay { Capsule().fill(gold).frame(width: 2, height: 12).allowsHitTesting(false) }
            .frame(width: 14, height: min(40, rail.laneHeight - 5))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("rallyTimeline"))
                .onChanged { value in
                    let session: ClipTrim
                    if let activeTrim, activeTrim.id == clip.id, activeTrim.start == start {
                        session = activeTrim
                    } else {
                        guard drag == nil, let limits = model.rallyTrimLimits(for: clip) else { return }
                        session = ClipTrim(id: clip.id, start: start, limits: limits, visible: rail.range,
                                           secondsPerPoint: rail.offset(1),
                                           fixedOffset: rail.sourceOffset(start ? clip.end : clip.start),
                                           proposed: limits.original)
                    }
                    let updated = movedTrim(session, by: value.translation.width)
                    drag = .trim(updated)
                    model.seek(to: start ? updated.edge : max(updated.proposed.start, updated.edge - 1.0 / 60_000))
                }
                .onEnded { value in
                    guard let session = activeTrim, session.id == clip.id, session.start == start else { return }
                    defer { drag = nil }
                    let updated = movedTrim(session, by: value.translation.width)
                    guard model.editRallyBoundary(start: start, to: updated.edge, for: clip.id, previewAfterDrag: true) != nil,
                          let clock = model.foldedRallyClock else { return }
                    let visible = clock.window(session.visible, keeping: session.fixedTime, at: session.fixedOffset)
                    let span = min(visible.duration, clock.duration)
                    let left = max(0, min(visible.start, clock.duration - span))
                    model.timelineWindow = AnalysisRange(start: clock.sourceTime(at: left),
                                                         end: clock.sourceTime(at: left + span, preferPreviousEnd: true))
                })
            .background {
                if model.canScrollTrim(clip), drag == nil {
                    EdgeWheel { frames, commit in
                        guard model.canScrollTrim(clip), let limits = model.rallyTrimLimits(for: clip) else { return }
                        if commit { model.scrollTrim(clip, start: start, frames: frames) }
                        else {
                            let edge = (start ? clip.start : clip.end) + Double(frames) * model.frameStep
                            let preview = limits.moving(start: start, to: edge)
                            model.pausePlayback()
                            model.seek(to: start ? preview.start : max(preview.start, preview.end - 1.0 / 60_000))
                        }
                    }.id(clip.id)
                }
            }
            .position(x: x, y: rail.rallyY)
            .help(model.canScrollTrim(clip) ? "上下滚动逐帧微调" + label + "，松手确认。也可拖动" : "拖动调整" + label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label + "把手")
            .accessibilityValue(preciseTime(model.navigationOffset(at: start ? clipBounds(clip).start : clipBounds(clip).end)))
            .accessibilityAdjustableAction { direction in
                let edge = start ? clip.start : clip.end
                let step = direction == .increment ? model.frameStep : -model.frameStep
                model.editRallyBoundary(start: start, to: edge + step, for: clip.id)
            }
    }

    private func movedTrim(_ session: ClipTrim, by points: CGFloat) -> ClipTrim {
        var draft = session
        draft.proposed = session.limits.moving(start: session.start,
                                               to: session.originalEdge + Double(points) * session.secondsPerPoint)
        return draft
    }

    private func displayTime(_ marker: ScoreMarker) -> Double {
        if case let .score(id, time) = drag, id == marker.id { return time }
        return marker.time
    }

    @ViewBuilder private func scoreTools(_ marker: ScoreMarker) -> some View {
        Image(systemName: "diamond.fill").foregroundStyle(marker.color)
        Text(marker.label).lineLimit(1).foregroundStyle(steel)
        Text(preciseTime(railOffset(displayTime(marker))))
            .monospacedDigit().fontWeight(.semibold).foregroundStyle(accent).fixedSize()
        if scoreTime(marker, near: marker.time) != nil {
            let earlier = scoreNudgeTime(marker, by: -model.frameStep)
            let later = scoreNudgeTime(marker, by: model.frameStep)
            Button { adjust(marker, to: earlier) } label: { Image(systemName: "minus") }
                .disabled(scoreTime(marker, near: earlier) == marker.time)
                .help("提前一帧").accessibilityLabel("比分提前一帧")
            Button { adjust(marker, to: later) } label: { Image(systemName: "plus") }
                .disabled(scoreTime(marker, near: later) == marker.time)
                .help("推后一帧").accessibilityLabel("比分推后一帧")
            Button { adjust(marker, to: model.position) } label: {
                if compactReviewTools { Image(systemName: "scope").accessibilityLabel("移到播放点") }
                else { Text("移到播放点") }
            }
                .background(canvas, in: RoundedRectangle(cornerRadius: 6))
                .disabled(scoreTime(marker, near: model.position) == marker.time)
                .help("在当前播放位置显示这一分")
        } else {
            Text("确认回合和得分后可调").foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func scoreNudgeTime(_ marker: ScoreMarker, by delta: Double) -> Double {
        if case .manual = marker.id, let foldedClock {
            return foldedClock.sourceTime(at: foldedClock.offset(at: marker.time) + delta, preferPreviousEnd: delta < 0)
        }
        return marker.time + delta
    }

    private func scoreMarker(_ marker: ScoreMarker, rail: Rail, focused: Bool) -> some View {
        let editable = scoreTime(marker, near: marker.time) != nil
        return Rectangle()
            .fill(marker.color)
            .overlay { Rectangle().strokeBorder(.white, lineWidth: focused ? 2 : 0.75) }
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(45))
            .frame(width: 21, height: 25)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("rallyTimeline"))
                .onChanged { value in
                    let requested = rail.time(at: rail.x(marker.time) + value.translation.width)
                    if fixed != nil && abs(value.translation.width) < 3 { return }
                    let time = abs(value.translation.width) >= 1 ? scoreTime(marker, near: requested) : nil
                    if let time { drag = .score(marker.id, time) }
                    focus(marker, at: time ?? marker.time)
                }
                .onEnded { value in
                    defer { drag = nil }
                    if fixed != nil && abs(value.translation.width) < 3 {
                        model.pausePlayback()
                        scorePopover = marker.id
                        return
                    }
                    guard abs(value.translation.width) >= 1 else { return }
                    adjust(marker, to: rail.time(at: rail.x(marker.time) + value.translation.width))
                })
            .popover(isPresented: Binding(get: { scorePopover == marker.id }, set: { if !$0 { scorePopover = nil } })) {
                HStack(spacing: 4) { scoreTools(marker) }
                    .buttonStyle(RailToolStyle()).fixedSize().padding(10)
            }
            .position(x: rail.x(displayTime(marker)), y: rail.scoreY)
            .help(marker.label + " · " + preciseTime(railOffset(marker.time)) + (editable ? "，拖动可调整" : "，确认回合和得分后可调"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(marker.label)
            .accessibilityValue(preciseTime(railOffset(displayTime(marker))))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? model.frameStep : -model.frameStep
                adjust(marker, to: scoreNudgeTime(marker, by: delta))
            }
    }

    private func focus(_ marker: ScoreMarker, at time: Double) {
        selectedRange = nil
        activeEvent = nil
        if case let .rally(id) = marker.id, let clip = model.rallies.first(where: { $0.id == id }) {
            model.select(clip, at: time)
        } else {
            model.seek(to: time)
        }
        activeScore = marker.id
    }

    private func scoreTime(_ marker: ScoreMarker, near time: Double) -> Double? {
        if case let .rally(id) = marker.id { return model.rallyScoreTime(for: id, near: time) }
        return min(model.duration, max(0, time))
    }

    private func adjust(_ marker: ScoreMarker, to requested: Double) {
        guard let time = scoreTime(marker, near: requested) else { return }
        focus(marker, at: time)
        switch marker.id {
        case .rally(let id):
            if let clip = model.rallies.first(where: { $0.id == id }) { model.moveRallyScore(clip, to: time) }
        case .manual(let oldTime):
            let newTime = model.moveScoreChange(from: oldTime, to: time)
            activeScore = .manual(newTime)
        }
    }

    private func preciseTime(_ time: Double, digits: Int = 3) -> String {
        let scale = pow(10.0, Double(digits))
        let rounded = (time * scale).rounded() / scale
        let minutes = Int(rounded / 60)
        let seconds = rounded - Double(minutes) * 60
        let width = digits == 0 ? 2 : 3 + digits
        return String(format: "%02d:%0*.*f", minutes, width, digits, seconds)
    }
}

private struct RallyBoundaryRow: View {
    @ObservedObject var model: StudioModel
    let start: Bool

    var body: some View {
        if let rally = model.selection {
            let label = start ? "入点" : "出点"
            let time = start ? rally.start : rally.end
            HStack(spacing: 6) {
                Text(label).foregroundStyle(.secondary)
                Text(formatTime(model.navigationOffset(at: time), precise: true)).monospacedDigit()
                Spacer(minLength: 4)
                nudge(label, to: time - model.frameStep, earlier: true)
                nudge(label, to: time + model.frameStep, earlier: false)
                Button("定位") { model.locateRallyEdge(start: start) }
                    .help(label + (start ? "（[）" : "（]）"))
            }
            .controlSize(.small)
            .font(.caption)
        }
    }

    private func nudge(_ label: String, to time: Double, earlier: Bool) -> some View {
        let direction = earlier ? "提前一帧" : "推后一帧"
        return Button { model.editRallyBoundary(start: start, to: time) } label: {
            Image(systemName: earlier ? "minus" : "plus")
        }
        .disabled(!model.canEditRallyBoundary(start: start, to: time))
        .help(direction)
        .accessibilityLabel(label + direction)
    }
}

// Observe only the movie area. AVPlayerView keeps normal clicks and playback controls.
private struct VideoPointMenu: NSViewRepresentable {
    let show: (UnitPoint) -> Bool
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.show = show }

    final class Surface: NSView {
        var show: ((UnitPoint) -> Bool)?
        private var monitor: Any?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                      window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return event }
                let anchor = UnitPoint(x: p.x / self.bounds.width, y: p.y / self.bounds.height)
                return self.show?(anchor) == true ? nil : event
            }
        }
    }
}

// Vertical motion over a handle previews one reversible trim. Horizontal
// scrolling still belongs to the timeline; inertial events never commit edits.
private struct EdgeWheel: NSViewRepresentable {
    var horizontal = false
    let change: (Int, Bool) -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.horizontal = horizontal; view.change = change }

    final class Surface: NSView {
        var horizontal = false
        private static weak var wheelOwner: Surface?
        private var session: ((Int, Bool) -> Void)?
        var change: ((Int, Bool) -> Void)?
        private var monitor: Any?
        private var pending: Task<Void, Never>?
        private var distance = 0.0
        private var frames = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            reset()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: horizontal ? [.scrollWheel, .leftMouseDown, .rightMouseDown] : .scrollWheel) { [weak self] event in
                guard let self else { return event }
                if self.horizontal && (event.type != .scrollWheel || event.phase.contains(.cancelled)) {
                    self.session?(0, true)
                    self.reset()
                    return event
                }
                guard let window = self.window, event.window === window, window.attachedSheet == nil,
                      event.momentumPhase.isEmpty, event.modifierFlags.intersection([.shift,.control,.option,.command]).isEmpty,
                      window.isKeyWindow else { return event }
                if event.phase.contains(.cancelled) { self.reset(); return event }
                let inside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                let delta: Double
                if self.horizontal {
                    guard Self.wheelOwner == nil || Self.wheelOwner === self,
                          event.hasPreciseScrollingDeltas, NSEvent.pressedMouseButtons == 0,
                          self.session != nil || inside,
                          let amount = JunctionMotion.wheelDelta(horizontal: event.scrollingDeltaX,
                              vertical: event.scrollingDeltaY, inverted: event.isDirectionInvertedFromDevice)
                    else { return event }
                    Self.wheelOwner = self
                    if self.session == nil { self.session = self.change }
                    delta = amount
                } else {
                    guard inside, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
                    delta = event.scrollingDeltaY
                }
                guard delta.isFinite else { return event }
                self.distance = min(90, max(-90, self.distance + delta / (event.hasPreciseScrollingDeltas ? 10 : 1)))
                let count = Int(self.distance.rounded(.towardZero))
                if count != self.frames {
                    self.frames = count
                    (self.session ?? self.change)?(count, false)
                }
                self.pending?.cancel()
                self.pending = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                    guard let self else { return }
                    if let session = self.session {
                        session(self.window?.isKeyWindow == true && self.window?.attachedSheet == nil ? self.frames : 0, true)
                    } else if self.frames != 0 && self.window?.isKeyWindow == true {
                        self.change?(self.frames, true)
                    }
                    self.reset()
                }
                return nil
            }
        }

        private func reset() {
            pending?.cancel()
            pending = nil
            if Self.wheelOwner === self { Self.wheelOwner = nil }
            session = nil
            distance = 0
            frames = 0
        }
    }
}

private struct TimelineScrollMonitor: NSViewRepresentable {
    let pan: (CGFloat) -> Bool

    func makeNSView(context: Context) -> ScrollView { ScrollView() }
    func updateNSView(_ view: ScrollView, context: Context) { view.pan = pan }

    final class ScrollView: NSView {
        var pan: ((CGFloat) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.window === event.window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                guard let offset = Self.panOffset(horizontal: event.scrollingDeltaX, vertical: event.scrollingDeltaY,
                                                  precise: event.hasPreciseScrollingDeltas, modifiers: event.modifierFlags)
                else { return event }
                return self.pan?(offset) == true ? nil : event
            }
        }

        static func panOffset(horizontal: CGFloat, vertical: CGFloat, precise: Bool,
                              modifiers: NSEvent.ModifierFlags) -> CGFloat? {
            guard modifiers.intersection([.control, .command, .option]).isEmpty else { return nil }
            let delta: CGFloat
            if abs(horizontal) > abs(vertical) { delta = horizontal }
            else if modifiers.contains(.shift) { delta = vertical }
            else { return nil }
            guard delta.isFinite, delta != 0 else { return nil }
            return -delta * (precise ? 1 : 12)
        }
    }
}

private enum TrimShortcut {
    case pan(Double), zoom(Double), locate(Bool), whole

    init?(_ key: UInt16, modifiers: NSEvent.ModifierFlags) {
        switch (key, modifiers) {
        case (123, .option): self = .pan(-1)
        case (124, .option): self = .pan(1)
        case (24, []), (24, .shift), (69, []): self = .zoom(0.5)
        case (27, []), (78, []): self = .zoom(2)
        case (33, []): self = .locate(true)
        case (30, []): self = .locate(false)
        case (29, []), (82, []): self = .whole
        default: return nil
        }
    }

    var repeats: Bool {
        if case .pan = self { return true }
        if case .zoom = self { return true }
        return false
    }
}

private struct TrimViewport {
    var window: AnalysisRange?
    var followsPlayhead = true

    func visible(duration: Double) -> AnalysisRange {
        window ?? AnalysisRange(start: 0, end: duration)
    }

    func anchor(at position: Double, duration: Double) -> Double {
        let visible = visible(duration: duration)
        return (visible.start...visible.end).contains(position) ? position : (visible.start + visible.end) / 2
    }

    mutating func show(span: Double, anchor: Double, fraction: Double = 0.5, duration: Double) {
        guard duration.isFinite, duration > 0, span.isFinite, anchor.isFinite else { return }
        let length = min(duration, max(min(duration, 2), span))
        let start = min(max(0, anchor - length * min(1, max(0, fraction))), duration - length)
        window = length < duration ? AnalysisRange(start: start, end: start + length) : nil
    }

    @discardableResult
    mutating func pan(by seconds: Double, duration: Double) -> Bool {
        guard let old = window, seconds.isFinite, seconds != 0 else { return false }
        show(span: old.duration, anchor: old.start + seconds, fraction: 0, duration: duration)
        guard window != old else { return false }
        followsPlayhead = false
        return true
    }

    mutating func follow(_ position: Double, duration: Double) {
        guard followsPlayhead, let window, !(window.start...window.end).contains(position) else { return }
        show(span: window.duration, anchor: position, duration: duration)
    }
}

// Both views operate on the concatenated selection clock. Only the final seek
// is converted to source time, including when a drag crosses an omitted span.
private struct GameMarkerRail: View {
    @ObservedObject var model: StudioModel
    let trackHeight: CGFloat
    var draft: Double?
    let seek: (Double) -> Void
    private var editing: Bool { draft != nil }

    @State private var viewport = TrimViewport()
    @GestureState private var pinching = false
    @State private var reference: AnalysisRange?
    private var length: Double { max(0.001, model.navigationDuration) }
    private var cursor: Double { model.navigationOffset(at: draft ?? model.position) }
    private var visible: AnalysisRange { viewport.visible(duration: length) }

    private func zoom(_ span: Double) {
        viewport.show(span: span, anchor: viewport.anchor(at: cursor, duration: length), duration: length)
    }

    private func move(_ offset: Double) {
        viewport.followsPlayhead = true
        seek(model.sourceTime(atOffset: min(length, max(0, offset))))
    }

    private var controls: some View {
        let ratio = max(1, length / 2)
        let value = ratio > 1 ? min(1, max(0, log(length / visible.duration) / log(ratio))) : 0
        return HStack(spacing: 5) {
            if !editing {
                Text(model.scoreboard.unit == "段" ? "分段时间轴" : "分局时间轴").font(.callout.bold())
                Text("原片 " + formatTime(model.position, precise: true)).foregroundStyle(steel).monospacedDigit()
                Spacer(minLength: 2)
            }
            Button { move(cursor - 0.1) } label: { Image(systemName: "chevron.left") }
                .help("前移 0.1 秒").disabled(cursor <= 0)
            Button { move(cursor + 0.1) } label: { Image(systemName: "chevron.right") }
                .help("后移 0.1 秒").disabled(cursor >= length)
            Button { zoom(visible.duration * 2) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(viewport.window == nil).help("缩小时间轴")
            Slider(value: Binding(get: { value }, set: { zoom(length / pow(ratio, $0)) }), in: 0...1)
                .frame(minWidth: 48, maxWidth: 132)
                .accessibilityLabel("分局时间轴缩放").help("拖动缩放，或在时间轴上双指捏合、横滑")
            Button { zoom(visible.duration / 2) } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(visible.duration <= 2).help("放大时间轴")
            Button("精调") { viewport.show(span: 10, anchor: cursor, duration: length) }
                .help("放大到播放位置前后各 5 秒")
            Button("全段") { viewport = TrimViewport() }.disabled(viewport.window == nil)
        }.font(.caption).controlSize(.small)
    }

    private func rail(width: CGFloat) -> some View {
        let window = visible
        let span = window.duration
        let marks = model.selectedGames.enumerated().compactMap { i, game -> (Int, CGFloat)? in
            guard let start = model.selectedSpans(for: game).first?.start else { return nil }
            let offset = model.navigationOffset(at: start)
            guard window.start <= offset && offset <= window.end else { return nil }
            return (i + 1, width * (offset - window.start) / span)
        }
        let steps = max(1, Int(width / 90))
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7).fill(canvas)
            ForEach(0...steps, id: \.self) { i in
                let x = width * CGFloat(i) / CGFloat(steps)
                Text(formatTime(window.start + span * Double(i) / Double(steps)))
                    .font(.caption2.monospacedDigit()).foregroundStyle(steel)
                    .position(x: min(width - 30, max(30, x)), y: 9)
            }
            ForEach(marks, id: \.0) { mark in
                Rectangle().fill(studioBlue).frame(width: 2, height: trackHeight)
                    .offset(x: mark.1, y: 17)
                Label("\(mark.0)", systemImage: "flag.fill")
                    .font(.caption.bold()).foregroundStyle(accent)
                    .offset(x: min(width - 36, mark.1 + 4), y: 17 + trackHeight / 2 - 7)
            }
            if cursor >= window.start && cursor <= window.end {
                let x = width * (cursor - window.start) / span
                Rectangle().fill(accent).frame(width: 2).offset(x: min(width-2, x))
                Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(accent).frame(width: 20, height: 16)
                    .background(gold, in: RoundedRectangle(cornerRadius: 4))
                    .offset(x: min(width - 20, max(0, x - 10)), y: 17 + trackHeight / 2 - 8)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            guard !pinching else { return }
            move(window.start + span * min(1, max(0, drag.location.x / width)))
        })
        .background(TimelineScrollMonitor { delta in
            guard !pinching, viewport.pan(by: Double(delta / width) * span, duration: length) else { return false }
            if model.isPlaying { model.pausePlayback() }
            return true
        })
        .simultaneousGesture(MagnifyGesture().updating($pinching) { _, state, _ in state = true }
            .onChanged { event in
                if reference == nil { reference = window }
                guard let origin = reference, event.magnification > 0 else { return }
                let fraction = Double(event.startAnchor.x)
                viewport.show(span: origin.duration / Double(event.magnification),
                              anchor: origin.start + origin.duration * fraction, fraction: fraction, duration: length)
            })
        .accessibilityElement(children: .ignore).accessibilityLabel("拖动播放线")
        .accessibilityValue(formatTime(cursor, precise: true))
        .accessibilityAdjustableAction { move(cursor + ($0 == .increment ? 0.1 : -0.1)) }
    }

    var body: some View {
        VStack(spacing: 5) {
            controls
            GeometryReader { geometry in rail(width: max(1, geometry.size.width)) }
                .frame(height: trackHeight + 17)
        }
        .onAppear { if editing { zoom(10) } }
        .onChange(of: pinching) { if !pinching { reference = nil } }
        .onChange(of: cursor) {
            viewport.followsPlayhead = true
            viewport.follow(cursor, duration: length)
        }
        .onChange(of: length) { viewport = TrimViewport() }
        .disabled(!model.playbackReady || model.operation != nil)
    }
}

private struct TrimBoundaryButtons: View {
    let pending: Bool
    let fromBeginning: Bool
    let canSetStart: Bool
    let canSetEnd: Bool
    var expanded = false
    let setBoundary: (Bool) -> Void

    var body: some View {
        HStack(spacing: 6) {
            boundary(start: true, title: pending ? "重设起点" : "设为起点", enabled: canSetStart)
                .help("把当前播放位置设为起点（I）")
            boundary(start: false, title: "设为终点", enabled: canSetEnd)
                .help(fromBeginning && !pending ? "从原片开头截到当前播放位置（O）" : "把当前播放位置设为终点（O）")
        }
    }

    private func boundary(start: Bool, title: String, enabled: Bool) -> some View {
        Button { setBoundary(start) } label: {
            HStack(spacing: 6) {
                Text(start ? "I" : "O").font(.caption.monospaced().bold())
                    .frame(width: 16, height: 16)
                    .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                Text(title).font(.callout.weight(.semibold))
            }
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: expanded ? 32 : 27)
            .foregroundStyle(enabled ? (start ? accent : .white) : steel)
            .background(enabled ? (start ? gold : accent) : canvas, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }
}

private struct RangeTrimTimeline: View {
    @ObservedObject var model: StudioModel
    let trackHeight: CGFloat
    @Binding var viewport: TrimViewport
    let choosingNewRange: Bool
    let canSetStart: Bool
    let canSetEnd: Bool
    let setBoundary: (Bool) -> Void
    let perform: (TrimShortcut) -> Void

    @GestureState private var pinchActive = false
    @State private var pinchReference: AnalysisRange?
    @State private var showsShortcuts = false

    private var minimumSpan: Double { min(model.duration, 2) }

    private func zoomSlider(visible: AnalysisRange) -> some View {
        let length = model.duration
        let ratio = length > minimumSpan && minimumSpan > 0 ? length / minimumSpan : 1
        let zoomFraction = ratio > 1 && visible.duration > 0
            ? min(1, max(0, log(length / visible.duration) / log(ratio))) : 0
        return HStack(spacing: 4) {
            Button { perform(.zoom(2)) } label: { Image(systemName: "minus.magnifyingglass") }
                .accessibilityLabel("缩小时间轴").help("缩小时间轴（−）")
                .disabled(visible.duration >= length)
            Slider(value: Binding(get: { zoomFraction }, set: { zoom(to: length / pow(ratio, $0)) }),
                   in: 0...1)
                .frame(minWidth: 64, idealWidth: 110, maxWidth: 146)
                .accessibilityLabel("选段时间轴缩放")
            Button { perform(.zoom(0.5)) } label: { Image(systemName: "plus.magnifyingglass") }
                .accessibilityLabel("放大时间轴").help("放大时间轴（+）")
                .disabled(visible.duration <= minimumSpan)
        }
        .foregroundStyle(steel)
        .disabled(ratio <= 1)
        .help("拖滑块或在时间轴上捏合")
    }

    private func zoom(to span: Double) {
        let anchor = viewport.anchor(at: model.position, duration: model.duration)
        viewport.show(span: span, anchor: anchor, duration: model.duration)
    }

    private func pan(by seconds: Double) -> Bool {
        guard model.playbackReady, model.operation == nil, pinchReference == nil,
              viewport.pan(by: seconds, duration: model.duration) else { return false }
        if model.isPlaying { model.pausePlayback() }
        return true
    }

    private func seek(_ position: Double) {
        viewport.followsPlayhead = true
        model.seek(to: position)
    }

    var body: some View {
        let focused = model.focusedAnalysisRange
        let whole = AnalysisRange(start: 0, end: model.duration)
        let visible = viewport.visible(duration: model.duration)
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                TrimBoundaryButtons(pending: model.rangeStart != nil,
                                    fromBeginning: focused == nil && !choosingNewRange,
                                    canSetStart: canSetStart, canSetEnd: canSetEnd, setBoundary: setBoundary)
                ViewThatFits(in: .horizontal) {
                    Label(formatTime(model.position, precise: true), systemImage: "playhead")
                        .monospacedDigit().foregroundStyle(steel).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 0)
                zoomSlider(visible: visible)
                Button("全片") { perform(.whole) }
                    .disabled(viewport.window == nil).help("查看全片（0）")
                Button { showsShortcuts.toggle() } label: { Image(systemName: "keyboard") }
                    .accessibilityLabel("选段手势与快捷键").help("选段手势与快捷键")
                    .popover(isPresented: $showsShortcuts) { shortcutHelp }
            }
            .font(.caption).controlSize(.small)
            .disabled(!model.playbackReady || model.operation != nil)
            TrimTimeline(range: focused ?? whole, visible: visible, position: model.position,
                         nearby: model.analysisRanges.filter { $0.id != focused?.id },
                         pendingStart: model.rangeStart, canEdit: model.canDragRange && !choosingNewRange,
                         minimumLength: AnalysisRange.minimumLength, trackHeight: trackHeight, showsRuler: true,
                         pan: { pan(by: $0) }, seek: { seek($0) }) { result in
                model.trimRange(result, replacing: focused)
            }
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinchActive) { _, active, _ in active = true }
                    .onChanged { gesture in
                        guard model.playbackReady, model.operation == nil else { return }
                        if pinchReference == nil {
                            pinchReference = visible
                            if model.isPlaying { model.pausePlayback() }
                        }
                        guard let reference = pinchReference, gesture.magnification > 0 else { return }
                        let fraction = Double(gesture.startAnchor.x)
                        viewport.followsPlayhead = false
                        viewport.show(span: reference.duration / Double(gesture.magnification),
                                      anchor: reference.start + fraction * reference.duration,
                                      fraction: fraction, duration: model.duration)
                    }
            )
            HStack(spacing: 8) {
                Label("双指横滑", systemImage: "arrow.left.and.right").font(.caption).foregroundStyle(steel)
                    .help("放大后在刻度或选段条上双指左右滑动，也可以用 ⇧ 加鼠标滚轮。")
                Slider(value: Binding(get: { visible.start }, set: { start in
                    let current = viewport.visible(duration: model.duration).start
                    _ = pan(by: start - current)
                }),
                       in: 0...max(0.001, model.duration - visible.duration))
                    .accessibilityLabel("平移选段时间轴")
                    .disabled(viewport.window == nil || model.operation != nil)
                    .help("拖动平移时间轴（⌥← / ⌥→）")
                Button("定位起点") { perform(.locate(true)) }
                    .disabled(choosingNewRange)
                    .help("跳到起点并放大时间轴（[）")
                Button("定位终点") { perform(.locate(false)) }
                    .disabled(choosingNewRange || model.rangeStart != nil)
                    .help("跳到终点并放大时间轴（]）")
            }
            .controlSize(.small)
            .disabled(!model.playbackReady || model.operation != nil)
        }
        .onChange(of: pinchActive) { _, active in if !active { pinchReference = nil } }
        .onChange(of: model.isPlaying) { _, playing in
            guard playing else { return }
            viewport.followsPlayhead = true
            viewport.follow(model.position, duration: model.duration)
        }
        .onChange(of: model.position) { _, position in
            viewport.follow(position, duration: model.duration)
        }
        .onChange(of: focused) { previous, current in
            guard let previous, let current, let window = viewport.window else { return }
            let endpoint = previous.start != current.start ? current.start : current.end
            if !(window.start...window.end).contains(endpoint) {
                viewport.show(span: window.duration, anchor: endpoint, duration: model.duration)
            }
        }
    }

    private var shortcutHelp: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            shortcut("平移时间轴", "双指横滑 · ⇧滚轮 · ⌥← / ⌥→")
            shortcut("缩放时间轴", "捏合 · + / −")
            shortcut("定位起点 / 终点", "[ / ]")
            shortcut("查看全片", "0")
            Divider()
            shortcut("逐帧 / 跳一秒", "← → / ⇧← ⇧→")
            shortcut("设置起点 / 终点", "I / O")
            shortcut("播放 / 暂停", "空格")
        }
        .font(.caption).padding(12)
    }

    private func shortcut(_ action: String, _ keys: String) -> some View {
        GridRow {
            Text(action)
            Text(keys).fontWeight(.semibold).foregroundStyle(accent)
        }
    }
}

private struct TrimTimeline: View {
    private enum Edge { case start, end }

    private struct TrimDrag {
        let original: AnalysisRange
        var displayed: AnalysisRange
    }

    let range: AnalysisRange
    let visible: AnalysisRange
    let position: Double
    let nearby: [AnalysisRange]
    var pendingStart: Double?
    let canEdit: Bool
    let minimumLength: Double
    let trackHeight: CGFloat
    var film: ClipCropDraft?
    var frames: MontageFrames?
    var showsRuler = false
    var pan: ((Double) -> Bool)?
    let seek: (Double) -> Void
    let commit: (AnalysisRange) -> Void
    @State private var drag: TrimDrag?
    private var handleWidth: CGFloat { showsRuler ? 23 : 19 }

    private let startLabel = "起点"
    private let endLabel = "终点"

    var body: some View {
        let bounds = drag?.displayed ?? range
        VStack(spacing: 4) {
            if showsRuler { ruler }
            GeometryReader { geometry in
                let available = max(1, geometry.size.width - 2 * handleWidth)
                let length = max(0.001, visible.duration)
                let x: (Double) -> CGFloat = {
                    handleWidth + min(1, max(0, ($0 - visible.start) / length)) * available
                }
                let startX = x(bounds.start)
                let endX = x(bounds.end)
                ZStack(alignment: .topLeading) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5).fill(canvas)
                        if let film, let frames {
                            MontageStrip(clip: film, frames: frames, range: visible,
                                         count: min(16, max(4, Int(available / 95))))
                            HStack(spacing: 0) {
                                Color.black.opacity(0.65).frame(width: max(0, startX - handleWidth))
                                Color.clear.frame(width: max(0, endX - startX))
                                Color.black.opacity(0.65)
                            }
                        }
                    }
                        .contentShape(Rectangle())
                        .frame(width: available, height: trackHeight)
                        .position(x: handleWidth + available / 2, y: trackHeight / 2)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimRail"))
                            .onChanged { seek(visible.start + Double(($0.location.x - handleWidth) / available) * length) })
                        .accessibilityHidden(true)
                    ForEach(Array(nearby.enumerated()), id: \.offset) { _, range in
                        band(x(range.start), x(range.end), fill: accent.opacity(0.23))
                    }
                    if let start = pendingStart {
                        band(x(start), x(max(start, position)), fill: accent.opacity(0.36))
                    } else {
                        band(startX, endX, fill: film == nil ? accent.opacity(0.20) : .clear)
                        ForEach([1.0, trackHeight - 1], id: \.self) { y in
                            Rectangle().fill(film == nil ? accent : gold)
                                .frame(width: max(1, endX - startX), height: 2)
                                .position(x: (startX + endX) / 2, y: y)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    Rectangle().fill(film == nil ? Color.primary : .white)
                        .frame(width: 2, height: trackHeight - 6)
                        .position(x: x(position), y: trackHeight / 2)
                        .opacity((visible.start...visible.end).contains(position) ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if pendingStart == nil, (visible.start...visible.end).contains(bounds.start) {
                        handle(.start, center: startX - handleWidth / 2, available: available, bounds: bounds)
                    }
                    if pendingStart == nil, (visible.start...visible.end).contains(bounds.end) {
                        handle(.end, center: endX + handleWidth / 2, available: available, bounds: bounds)
                    }
                }
                .coordinateSpace(name: "trimRail")
                .frame(height: trackHeight)
            }
            .frame(height: trackHeight)
            HStack {
                Text("\(startLabel) \(formatTime(pendingStart ?? bounds.start, precise: showsRuler || film != nil))")
                Spacer()
                if film != nil {
                    Text(String(format: "保留 %.2f 秒", bounds.duration))
                    Spacer()
                } else if showsRuler {
                    if let start = pendingStart {
                        Text(position - start < minimumLength ? "向后移动播放线" : "按 O 设为终点")
                            .foregroundStyle(stepInk)
                    } else {
                        Text("时长 " + formatTime(bounds.duration, precise: true)).foregroundStyle(steel)
                    }
                    Spacer()
                }
                Text(pendingStart == nil ? "\(endLabel) \(formatTime(bounds.end, precise: showsRuler || film != nil))" : "终点待定")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .background {
            if let pan {
                GeometryReader { geometry in
                    TimelineScrollMonitor { delta in
                        guard drag == nil else { return false }
                        let width = max(1, geometry.size.width - 2 * handleWidth)
                        return pan(Double(delta / width) * visible.duration)
                    }
                }
            }
        }
    }

    private var ruler: some View {
        GeometryReader { geometry in
            let usable = max(1, geometry.size.width - 2 * handleWidth)
            let span = max(0.001, visible.duration)
            let intervals = [0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1_800, 3_600, 7_200, 10_800]
            let minimumStep = span * Double(86 / usable)
            let step = intervals.first { $0 >= minimumStep } ?? max(10_800, minimumStep)
            let first = ceil(visible.start / step) * step
            let ticks = Array(stride(from: first, through: visible.end, by: step))
            ForEach(ticks, id: \.self) { time in
                let x = handleWidth + usable * (time - visible.start) / span
                let label = formatTime(time)
                VStack(spacing: 1) {
                    Text(step < 1 ? label : String(label.dropLast(2))).font(.caption2.monospacedDigit())
                    Rectangle().frame(width: 1, height: 4)
                }
                .position(x: x, y: 8)
            }
        }
        .frame(height: 17)
        .foregroundStyle(steel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func band(_ start: CGFloat, _ end: CGFloat, fill: Color) -> some View {
        Rectangle().fill(fill)
            .frame(width: max(1, end - start), height: trackHeight)
            .position(x: (start + end) / 2, y: trackHeight / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func handle(_ edge: Edge, center: CGFloat, available: CGFloat, bounds: AnalysisRange) -> some View {
        let title = (edge == .start ? startLabel : endLabel) + "把手"
        return RoundedRectangle(cornerRadius: 4)
            .fill(film == nil ? accent : gold)
            .overlay {
                HStack(spacing: 2) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule().fill(film == nil ? Color.white : accent).frame(width: 1.5, height: 12)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(width: handleWidth, height: trackHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("trimRail"))
                .onChanged { value in
                    guard canEdit else { return }
                    var session = drag ?? TrimDrag(original: range, displayed: range)
                    session.displayed = adjusted(session.original, edge: edge,
                                                 delta: Double(value.translation.width / available) * visible.duration)
                    drag = session
                    seek(edge == .start ? session.displayed.start : session.displayed.end)
                }
                .onEnded { value in
                    guard let session = drag else { return }
                    drag = nil
                    let result = adjusted(session.original, edge: edge,
                                          delta: Double(value.translation.width / available) * visible.duration)
                    commit(result)
                    seek(edge == .start ? result.start : result.end)
                })
            .position(x: center, y: trackHeight / 2)
            .disabled(!canEdit)
            .help("拖动调整" + title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(formatTime(edge == .start ? bounds.start : bounds.end, precise: showsRuler || film != nil))
            .accessibilityAdjustableAction { direction in
                guard canEdit else { return }
                let delta = direction == .increment ? 0.2 : -0.2
                let result = adjusted(range, edge: edge, delta: delta)
                commit(result)
                seek(edge == .start ? result.start : result.end)
            }
    }

    private func adjusted(_ range: AnalysisRange, edge: Edge, delta: Double) -> AnalysisRange {
        let minimum = min(minimumLength, visible.duration)
        switch edge {
        case .start:
            return AnalysisRange(start: max(visible.start, min(visible.end, range.end - minimum, range.start + delta)), end: range.end)
        case .end:
            return AnalysisRange(start: range.start, end: min(visible.end, max(visible.start, range.start + minimum, range.end + delta)))
        }
    }
}

private struct PlayerNamesEditor: View {
    @ObservedObject var model: StudioModel
    @FocusState private var activeField: MatchSide?

    var body: some View {
        HStack(spacing: 6) {
            TextField("选手 A", text: name(.left))
                .accessibilityLabel("选手 A 姓名")
                .focused($activeField, equals: .left)
            TextField("选手 B", text: name(.right))
                .accessibilityLabel("选手 B 姓名")
                .focused($activeField, equals: .right)
        }
        .controlSize(.small)
        .onSubmit { model.commitPlayerNames(); activeField = nil }
        .onChange(of: activeField) { _, field in
            if field == nil { model.commitPlayerNames() }
        }
        .onDisappear { model.commitPlayerNames() }
    }

    private func name(_ side: MatchSide) -> Binding<String> {
        Binding(get: { model.playerNameInput(side) }, set: { model.setPlayerNameInput($0, for: side) })
    }
}

private struct MatchSetupControls: View {
    @ObservedObject var model: StudioModel
    var showRaceDefault = true
    @State private var showingRoster = false

    var body: some View {
        let board = model.scoreboard
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Picker("参赛形式", selection: Binding(
                    get: { model.scoreboard.kind }, set: { model.setMatchKind($0) }
                )) {
                    ForEach(MatchKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
                Picker("计分", selection: Binding(
                    get: { model.scoreboard.format }, set: { model.setMatchFormat($0) }
                )) {
                    ForEach(MatchFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if board.format == .friendly {
                Label("不限局数 · 每局从 0 开始 · 不计大比分", systemImage: "infinity")
                    .font(.caption).foregroundStyle(steel)
            }
            if board.kind == .singles {
                PlayerNamesEditor(model: model)
            } else {
                HStack(spacing: 6) {
                    Label(board.leftName + " 对 " + board.rightName, systemImage: "person.2")
                        .font(.caption.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    Button(board.kind == .team ? "填队员" : "填选手") { showingRoster.toggle() }
                        .popover(isPresented: $showingRoster) {
                            MatchRosterEditor(board: board) { roster, left, right in
                                model.setRoster(roster, leftTeam: left, rightTeam: right)
                                showingRoster = false
                            }
                        }
                }
            }
            if showRaceDefault, let target = board.format.pointTarget {
                HStack {
                    Text("比分接续 · 先到 \(target) 分").font(.caption).foregroundStyle(steel)
                    Spacer(minLength: 4)
                    Picker("换发", selection: Binding(
                        get: { model.scoreboard.raceService ?? .everyTwo }, set: { model.setRaceService($0) }
                    )) {
                        ForEach(RaceService.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize().accessibilityLabel("分段内换发规则")
                }
            }
        }
        .controlSize(.small)
    }
}

private struct MatchRosterEditor: View {
    let kind: MatchKind
    let save: (MatchRoster, String, String) -> Void
    @State private var leftTeam: String
    @State private var rightTeam: String
    @State private var left: [String]
    @State private var right: [String]

    init(board: Scoreboard, save: @escaping (MatchRoster, String, String) -> Void) {
        kind = board.kind
        self.save = save
        _leftTeam = State(initialValue: board.leftName)
        _rightTeam = State(initialValue: board.rightName)
        func fields(_ names: [String]) -> [String] {
            (0..<3).map { names.indices.contains($0) ? names[$0] : "" }
        }
        _left = State(initialValue: fields(board.roster?.left ?? []))
        _right = State(initialValue: fields(board.roster?.right ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kind == .team ? "双方名单" : "双打选手").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                GridRow {
                    if kind == .team {
                        TextField("A 队", text: $leftTeam).accessibilityLabel("A 队队名")
                        TextField("B 队", text: $rightTeam).accessibilityLabel("B 队队名")
                    } else {
                        Text("A 组").font(.callout.bold())
                        Text("B 组").font(.callout.bold())
                    }
                }
                ForEach(0..<kind.rosterSize, id: \.self) { index in
                    let slot = ["A", "B", "C"][index]
                    GridRow {
                        TextField(slot, text: $left[index]).accessibilityLabel("第一方队员 " + slot)
                        TextField(slot, text: $right[index]).accessibilityLabel("第二方队员 " + slot)
                    }
                }
            }
            Button("保存名单") { save(MatchRoster(left: left, right: right), leftTeam, rightTeam) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(12).frame(width: 270)
    }
}

private struct GameSetupExtras: View {
    @ObservedObject var model: StudioModel
    let game: GameMark
    @State private var showingLineup = false
    @State private var showingScore = false

    var body: some View {
        let board = model.scoreboard
        if board.kind == .team {
            let matchup = board.matchup(in: game)
            Button {
                showingLineup.toggle()
            } label: {
                Text(matchup ?? "选出场").lineLimit(1).truncationMode(.tail)
            }
            .popover(isPresented: $showingLineup) {
                GameLineupEditor(board: board, game: game) { lineup in
                    model.setGameLineup(lineup, for: game)
                    showingLineup = false
                }
            }
            .help(matchup ?? "选择本局或本段出场的单打、双打队员")
        }
        if board.format.pointTarget != nil {
            let score = game.start == 0 ? GamePoints(left: board.openingScore.left, right: board.openingScore.right) : game.resumePoints
            Button(score.map { "起分 \($0.left):\($0.right)" } ?? "接续比分") {
                showingScore.toggle()
            }
            .fixedSize()
            .popover(isPresented: $showingScore) {
                RaceOpeningEditor(board: board, game: game) { points in
                    model.setRaceOpening(points, for: game)
                    showingScore = false
                }
            }
        }
        Menu {
            Button("沿用首局设置") { model.setGameLeftEnd(nil, for: game) }
            ForEach([MatchSide.left, .right], id: \.self) { side in
                Button(board.name(side) + " 在画面左侧") { model.setGameLeftEnd(side, for: game) }
            }
        } label: {
            Image(systemName: "arrow.left.and.right")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("画面左侧")
        .help(game.leftEndOverride.map { board.name($0) + " 在画面左侧" } ?? "设置本段画面左侧")
    }
}

private struct ServiceRuleOptions: View {
    @ObservedObject var model: StudioModel
    let game: GameMark

    var body: some View {
        ForEach([RaceService.everyTwo, .eachPoint, .everyFive, .manual], id: \.self) { rule in
            Button { model.setServiceRule(rule, for: game) } label: {
                if model.scoreboard.serviceRule(for: game) == rule {
                    Label(rule.label, systemImage: "checkmark")
                } else { Text(rule.label) }
            }
        }
        if game.serviceRule != nil {
            Button("恢复默认换发") { model.setServiceRule(nil, for: game) }
        }
    }
}

private struct ScoreboardGameControls: View {
    @ObservedObject var model: StudioModel
    @State private var selectedID: Double?
    @State private var editing = false

    var body: some View {
        let board = model.scoreboard
        let games = model.selectedGames
        let playingID = board.gameID(at: model.position)
        if let game = games.first(where: { $0.id == (selectedID ?? playingID) }) ?? games.first {
            let matchup = board.matchup(in: game)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Picker("场次", selection: Binding(get: { game.id }, set: { selectedID = $0 })) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { index, item in
                            Text("第\(index + 1)\(board.unit)").tag(item.id)
                        }
                    }
                    .labelsHidden().fixedSize()
                    let rule = board.serviceRule(for: game)
                    ForEach([RaceService.everyTwo, .eachPoint], id: \.self) { choice in
                        Button(choice.label) { model.setServiceRule(choice, for: game) }
                            .buttonStyle(RallyReviewButtonStyle(emphasized: rule == choice))
                            .accessibilityAddTraits(rule == choice ? .isSelected : [])
                    }
                    Menu {
                        ServiceRuleOptions(model: model, game: game)
                    } label: {
                        if rule == .manual || rule == .everyFive {
                            Text(rule == .manual ? "手动" : "5 球")
                        } else {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .fixedSize().accessibilityLabel("本" + board.unit + "换发规则")
                }
                .controlSize(.small)
                if board.format.pointTarget == nil && board.serviceRule(for: game) == .everyTwo {
                    Text("10 平后每分换发").font(.caption2).foregroundStyle(steel)
                }
                if board.kind == .team {
                    Button {
                        selectedID = game.id
                        editing.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            if game.lineup?.isDoubles == true {
                                Text("双打").foregroundStyle(gold)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(board.lineupName(.left, in: game))
                                    Text(board.lineupName(.right, in: game))
                                }
                                .lineLimit(1).minimumScaleFactor(0.85)
                            } else {
                                Text(matchup ?? "选人 · 单打 / 双打").lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: editing ? "chevron.up" : "chevron.down").foregroundStyle(gold)
                        }
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(accent, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(matchup ?? "选择本场出场队员")
                }
                HStack(spacing: 5) {
                    let opener = board.opener(for: game)
                    Text(game.openingServer == nil && opener != nil ? "自动首发" : "谁先发")
                        .font(.caption.weight(.semibold)).foregroundStyle(steel)
                    ForEach([MatchSide.left, .right], id: \.self) { side in
                        let name = board.lineupName(side, in: game)
                        Button {
                            model.setOpeningServer(game.openingServer == side ? nil : side, for: game)
                        } label: {
                            HStack(spacing: 3) {
                                if opener == side { Image(systemName: "checkmark").foregroundStyle(gold) }
                                Text(name).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .foregroundStyle(opener == side ? Color.white : accent)
                            .background(opener == side ? accent : canvas, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help(game.openingServer == side ? "再次点击恢复自动首发" : name + "先发")
                        .accessibilityAddTraits(opener == side ? .isSelected : [])
                    }
                }
                if board.enabled {
                    StripOrderControls(model: model, game: game)
                }
                if editing && board.kind == .team {
                    GameLineupEditor(board: board, game: game) { lineup in
                        model.setGameLineup(lineup, for: game)
                        editing = false
                    }
                    .id(game.id)
                    .frame(maxWidth: .infinity)
                    .background(canvas, in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .onChange(of: playingID) { _, _ in
                if !editing { selectedID = nil }
            }
        }
    }
}

private struct StripOrderControls: View {
    @ObservedObject var model: StudioModel
    let game: GameMark

    var body: some View {
        let board = model.scoreboard
        let current = board.gameID(at: model.position) == game.id
        let changes = game.stripSwitches ?? []
        let time = current ? model.position : game.start
        let reversed = board.stripIsSwapped(at: time, score: board.displayScore(at: time))
        let left = board.lineupName(reversed ? .right : .left, in: game)
        let right = board.lineupName(reversed ? .left : .right, in: game)
        HStack(spacing: 6) {
            Text("记分条").font(.caption.weight(.semibold)).foregroundStyle(steel)
            Button {
                model.toggleStripOrder(in: game, at: game.start)
            } label: {
                Label("交换本" + board.unit, systemImage: "arrow.left.arrow.right")
            }
            .buttonStyle(.borderedProminent).tint(accent)
            .help("整" + board.unit + "左右互换，得分、发球和记分时间保持不变")
            Button(changes.contains(model.position) ? "取消此处换边" : "从此处换边") {
                model.toggleStripOrder(in: game, at: model.position)
            }
            .disabled(!current || time <= game.start || time >= model.duration)
            .help(current ? "从播放点起交换记分条，下一" + board.unit + "自动恢复" : "请先将播放点移到所选场次")
            Spacer(minLength: 0)
            Menu {
                Text("左　" + left + "　｜　右　" + right)
                if !changes.isEmpty {
                    Divider()
                    ForEach(changes, id: \.self) { t in
                        Button(t == game.start ? "取消整" + board.unit + "交换" :
                               "移除换边　" + formatTime(model.navigationOffset(at: t), precise: true)) {
                            model.toggleStripOrder(in: game, at: t)
                        }
                    }
                    Divider()
                    Button("恢复本" + board.unit + "默认顺序") { model.resetStripOrder(in: game) }
                }
            } label: {
                Image(systemName: changes.isEmpty ? "ellipsis.circle" : "arrow.triangle.2.circlepath.circle.fill")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("记分条换边记录")
            .help("左　" + left + "　｜　右　" + right + "。仅改变预览和成片的显示顺序")
        }
        .controlSize(.small)
    }
}

private struct GameLineupEditor: View {
    let board: Scoreboard
    let save: (GameLineup?) -> Void
    @State private var doubles: Bool
    @State private var left: Set<Int>
    @State private var right: Set<Int>

    init(board: Scoreboard, game: GameMark, save: @escaping (GameLineup?) -> Void) {
        self.board = board
        self.save = save
        _doubles = State(initialValue: game.lineup?.isDoubles ?? false)
        _left = State(initialValue: Set(game.lineup?.left ?? []))
        _right = State(initialValue: Set(game.lineup?.right ?? []))
    }

    var body: some View {
        let count = doubles ? 2 : 1
        let lineup = left.count == count && right.count == count
            ? GameLineup(left: Array(left), right: Array(right)) : nil
        VStack(alignment: .leading, spacing: 8) {
            Picker("出场形式", selection: $doubles) {
                Text("单打").tag(false)
                Text("双打").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            .onChange(of: doubles) { _, value in
                if !value && left.count > 1 { left.removeAll() }
                if !value && right.count > 1 { right.removeAll() }
            }
            Text(doubles ? "每队选 2 人" : "每队选 1 人").font(.caption).foregroundStyle(steel)
            choices(.left, selection: $left)
            choices(.right, selection: $right)
            HStack {
                Button("恢复队名") { save(nil) }
                Spacer()
                Button("保存出场") { if let lineup { save(lineup) } }
                    .buttonStyle(.borderedProminent).disabled(lineup == nil)
            }
        }
        .controlSize(.small)
        .padding(12).frame(width: 280)
    }

    private func choices(_ side: MatchSide, selection: Binding<Set<Int>>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(board.name(side)).font(.caption.bold()).lineLimit(1)
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let label = board.roster?.name(at: index, side: side) ?? ["A", "B", "C"][index]
                    let chosen = selection.wrappedValue.contains(index)
                    Button {
                        var slots = selection.wrappedValue
                        if chosen { slots.remove(index) }
                        else if !doubles { slots = [index] }
                        else if slots.count < 2 { slots.insert(index) }
                        selection.wrappedValue = slots
                    } label: {
                        Text(label).lineLimit(1).padding(5).frame(maxWidth: .infinity)
                            .foregroundStyle(chosen ? gold : accent)
                            .background(chosen ? accent : canvas, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }
}

private struct RaceOpeningEditor: View {
    let first: Bool
    let save: (GamePoints?) -> Void
    @State private var left: Int
    @State private var right: Int
    let leftName: String
    let rightName: String

    init(board: Scoreboard, game: GameMark, save: @escaping (GamePoints?) -> Void) {
        first = game.start == 0
        self.save = save
        leftName = board.leftName
        rightName = board.rightName
        let opening = game.start == 0 ? board.initialScore : board.score(at: game.start)
        _left = State(initialValue: opening.left)
        _right = State(initialValue: opening.right)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本段起始比分").font(.headline)
            HStack(spacing: 8) {
                side(leftName, points: $left)
                side(rightName, points: $right)
            }
            HStack {
                Button(first ? "从 0:0 开始" : "接续上段") { save(nil) }
                Spacer(minLength: 4)
                Button("保存比分") { save(GamePoints(left: left, right: right)) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.small)
        .padding(12).frame(width: 230)
    }

    private func side(_ name: String, points: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).lineLimit(1).font(.caption)
            TextField(name, value: points, format: .number).accessibilityLabel(name + "起始比分")
        }
    }
}

private struct ScoreboardPane: View {
    @ObservedObject var model: StudioModel
    @State private var openingLeft = 0
    @State private var openingRight = 0
    @State private var openingLeftGames = 0
    @State private var openingRightGames = 0

    var body: some View {
        let score = model.liveScore
        let format = model.scoreboard.format
        let manualScores = model.scoreboard.displayCues
        ScrollView {
            scorePanel(score: score, format: format, manualScores: manualScores)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PanelStyle())
        .disabled(model.operation != nil)
        .onAppear(perform: syncOpeningScore)
        .onChange(of: model.scoreboard.openingScore) { _, _ in syncOpeningScore() }
    }

    private func scorePanel(score: MatchScore, format: MatchFormat, manualScores: [ScoreCue]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                MatchSetupControls(model: model, showRaceDefault: false)
                ScoreboardGameControls(model: model)
                let showOverlay = Binding(
                    get: { model.scoreboard.enabled }, set: { model.showScoreboard($0) }
                )
                if model.scoreboard.sourceRegion != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("记分牌显示", selection: showOverlay) {
                            Text("原片画面").tag(false)
                            Text("叠加复盘台").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Text("仍可读取框选区域的原片比分。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Toggle("在预览和成片中显示记分牌", isOn: showOverlay)
                        .font(.subheadline.weight(.semibold))
                }
                if model.scoreboard.enabled || model.scoreboard.sourceRegion != nil {
                    Picker("画面位置", selection: Binding(
                        get: { model.scoreboard.position }, set: { placement in model.setScoreboardPosition(placement) }
                    )) {
                        ForEach(ScoreboardPosition.allCases, id: \.self) { placement in
                            Text(placement.rawValue).tag(placement)
                        }
                    }
                    .controlSize(.small)
                    Picker("首局画面左侧", selection: Binding(
                        get: { model.scoreboard.firstGameLeftPlayer ?? .left }, set: { model.setFirstGameLeftPlayer($0) }
                    )) {
                        Text(model.scoreboard.leftName).tag(MatchSide.left)
                        Text(model.scoreboard.rightName).tag(MatchSide.right)
                    }
                    .controlSize(.small)
                    Picker("得分标记", selection: Binding(get: { model.scoreboard.featuredPlayer }, set: { model.setFeaturedPlayer($0) })) {
                        Text("按姓名识别小八").tag(nil as MatchSide?)
                        Text(model.scoreboard.leftName).tag(Optional(MatchSide.left))
                        Text(model.scoreboard.rightName).tag(Optional(MatchSide.right))
                    }
                    .controlSize(.small)
                    Picker("比分动画", selection: Binding(get: { model.scoreboard.fadesScoreChanges ?? true }, set: { model.setScoreFade($0) })) {
                        Text("直接切换").tag(false)
                        Text("轻柔淡变").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Toggle("比分变化时显示得失分原因", isOn: Binding(
                        get: { model.scoreboard.showsPointReasons == true }, set: { model.showPointReasons($0) }
                    ))
                    .controlSize(.small)
                    .disabled(!model.scoreboard.enabled)
                    .help("叠加复盘台记分牌时，在预览和成片中短暂显示已记录的原因。")
                    Stepper(value: Binding(get: { model.scoreboard.sizeFactor }, set: { model.setScoreboardSize($0) }),
                            in: Scoreboard.sizes, step: 0.05) {
                        Text("记分牌大小 \(Int((model.scoreboard.sizeFactor * 100).rounded()))%")
                            .monospacedDigit()
                    }
                    .controlSize(.small)
                }
                Text("确认回合完整后，选得分方，再记录得失分的拍次和原因。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    model.requestTableCalibration()
                } label: {
                    Label("从比赛画面生成得分建议", systemImage: "scope")
                }
                .disabled(model.rallies.isEmpty)
                .help("适合固定机位，整张球台和白球清晰可见。")
                DisclosureGroup("起始比分") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("如果从比赛中途开始剪，把这段开打前的比分填在这里。")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            TextField("左方起始分", value: $openingLeft, format: .number)
                                .accessibilityLabel("左方起始分")
                            TextField("右方起始分", value: $openingRight, format: .number)
                                .accessibilityLabel("右方起始分")
                        }
                        if format.showsGames {
                            HStack {
                                Text("已赢局数")
                                TextField("左方已赢局数", value: $openingLeftGames, format: .number)
                                    .accessibilityLabel("左方已赢局数")
                                TextField("右方已赢局数", value: $openingRightGames, format: .number)
                                    .accessibilityLabel("右方已赢局数")
                            }
                        }
                        Button("应用起始比分") { applyOpeningScore() }
                    }
                    .padding(.top, 5)
                    .onSubmit { applyOpeningScore() }
                }
                .font(.caption)
                let winner = model.scoreboard.score(at: model.position).matchWinner(in: format)
                counter(model.scoreboard.leftName, score: score, left: true, format: format, finished: winner != nil)
                counter(model.scoreboard.rightName, score: score, left: false, format: format, finished: winner != nil)
                if let winner {
                    Text("\(winner == .left ? model.scoreboard.leftName : model.scoreboard.rightName)获胜")
                        .font(.caption.weight(.semibold)).foregroundStyle(accent)
                }
                HStack {
                    Text("当前时间 \(formatTime(model.navigationOffset(at:model.position)))").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    if format.pointTarget == nil {
                        Button(format.showsGames ? "本局分归零" : "比分归零") { model.resetScore() }
                            .disabled(score.matchWinner(in: format) != nil || (score.left == 0 && score.right == 0))
                    }
                }
                .font(.caption)
            }
            .padding(14)
            Divider().overlay(line)
            VStack(alignment: .leading, spacing: 8) {
                let remaining = model.rallies.count { model.reviewStep(for: $0) == .winner }
                HStack {
                    Text("回合判分").font(.subheadline.weight(.semibold))
                    Spacer()
                    if !model.rallies.isEmpty {
                        Text("\(remaining) 待确认").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.rallies.isEmpty && manualScores.isEmpty && model.scoreboard.awards.isEmpty {
                    Text("先用「自动剪辑」找出回合。").font(.callout).foregroundStyle(.secondary)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(model.rallies) { rally in
                            pointRow(rally)
                        }
                        ForEach(manualScores) { cue in
                            HStack {
                                Button { model.seek(to: cue.time) } label: {
                                    HStack {
                                        Text(formatTime(model.navigationOffset(at:cue.time)))
                                        Spacer()
                                        if format.showsGames {
                                            Text("局 \(cue.score.leftGames):\(cue.score.rightGames)")
                                        }
                                        Text("分 \(cue.score.left):\(cue.score.right)")
                                    }
                                    .font(.system(.callout, design: .monospaced))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button { model.removeScore(cue) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("移除此比分记录")
                            }
                            .padding(8)
                            .background(canvas, in: RoundedRectangle(cornerRadius: 6))
                        }
                        ForEach(model.scoreboard.awards.filter { point in
                            !model.rallies.contains { model.scoreboard.award(for: $0)?.id == point.id }
                        }) { point in
                            HStack {
                                Button {
                                    model.seek(to: point.time)
                                } label: {
                                    Text("\(formatTime(model.navigationOffset(at:point.time))) · \(point.winner == .left ? "左方" : "右方")得分")
                                        .font(.caption)
                                }.buttonStyle(.plain)
                                Spacer()
                                Button { model.removeAward(point) } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("移除此得分")
                            }
                            .padding(8)
                            .background(canvas, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func pointRow(_ rally: Rally) -> some View {
        HStack {
            Text(formatTime(model.navigationOffset(at:rally.start)) + " – " + formatTime(model.navigationOffset(at:rally.end)))
                .font(.caption.monospacedDigit())
            Spacer()
            Text(model.reviewStep(for: rally).rawValue).font(.caption2).foregroundStyle(.secondary)
            Button("打开") {
                model.editorPane = .rallies
                model.select(rally)
            }
            .controlSize(.small)
            .accessibilityLabel("打开这一球的核对面板")
        }
        .padding(8)
        .background(canvas, in: RoundedRectangle(cornerRadius: 6))
    }

    private func counter(_ name: String, score: MatchScore, left: Bool, format: MatchFormat, finished: Bool) -> some View {
        let points = left ? score.left : score.right
        let games = left ? score.leftGames : score.rightGames
        return HStack {
            Text(name).lineLimit(1)
            Spacer()
            if format.showsGames {
                Text("\(games) 局").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text("\(points) 分").font(.headline.monospacedDigit())
            } else {
                Text(String(points)).font(.headline.monospacedDigit())
            }
            Button("−1") { model.adjustScore(left: left, by: -1) }
                .disabled(points == 0)
                .accessibilityLabel("\(name)减一分")
            Button("+1") { model.adjustScore(left: left, by: 1) }
                .disabled(finished || points == 999)
                .accessibilityLabel("\(name)加一分")
        }
    }

    private func syncOpeningScore() {
        openingLeft = model.scoreboard.openingScore.left
        openingRight = model.scoreboard.openingScore.right
        openingLeftGames = model.scoreboard.openingScore.leftGames
        openingRightGames = model.scoreboard.openingScore.rightGames
    }

    private func applyOpeningScore() {
        model.setOpeningScore(left: openingLeft, right: openingRight,
                              leftGames: openingLeftGames, rightGames: openingRightGames)
        syncOpeningScore()
    }
}

private struct TableCalibrationSheet: View {
    let source: URL
    let turns: Int
    let clock: VideoRangeClock
    let action: CalibrationAction
    let scopeLabel: String
    let start: (TableCorners) -> Void
    @State private var position: Double
    @State private var corners: [CGPoint]
    @State private var ends: TableEnds?
    @State private var frame: CGImage?
    @State private var failure = false
    @State private var refresh = 0
    @State private var zoom = FrameZoom()
    @State private var tool = FrameTool.mark
    @State private var panOrigin: CGPoint?

    private enum FrameTool { case mark, zoom, pan }
    @Environment(\.dismiss) private var dismiss

    init(source: URL, clock: VideoRangeClock, position: Double, previous: TableCorners?, turns: Int,
         action: CalibrationAction, scopeLabel: String, start: @escaping (TableCorners) -> Void) {
        self.turns = turns
        self.source = source
        self.clock = clock
        self.action = action
        self.scopeLabel = scopeLabel
        self.start = start
        _position = State(initialValue: clock.offset(at: position))
        _corners = State(initialValue: previous?.rotated(turns).points ?? [])
        _ends = State(initialValue: previous?.ends)
    }

    var body: some View {
        let aspect = frame.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1
        let table = TableCorners(points: corners, frameAspect: aspect, ends: ends)
        let layout = table.layout
        VStack(alignment: .leading, spacing: 12) {
            Text("标记球台四角").font(.title2.weight(.semibold))
            HStack {
                Text("沿球台边缘依次点四个角。").foregroundStyle(.secondary)
                Spacer()
                zoomControls
            }
            GeometryReader { geometry in
                if let frame {
                    let ratio = min(geometry.size.width / Double(frame.width),
                                    geometry.size.height / Double(frame.height))
                    let size = CGSize(width: Double(frame.width) * ratio, height: Double(frame.height) * ratio)
                    let width = size.width * zoom.scale
                    let height = size.height * zoom.scale
                    let visible = zoom.viewport
                    ZStack(alignment: .topLeading) {
                        Image(decorative: frame, scale: 1).resizable()
                        Path { path in
                            if let first = corners.first {
                                path.move(to: CGPoint(x: first.x * width, y: first.y * height))
                                for corner in corners.dropFirst() {
                                    path.addLine(to: CGPoint(x: corner.x * width, y: corner.y * height))
                                }
                                if corners.count == 4 { path.closeSubpath() }
                            }
                        }
                        .stroke(gold, lineWidth: 2)
                        .allowsHitTesting(false)
                        if let layout {
                            Path { path in
                                path.move(to: CGPoint(x: layout.net.0.x * width, y: layout.net.0.y * height))
                                path.addLine(to: CGPoint(x: layout.net.1.x * width, y: layout.net.1.y * height))
                            }
                            .stroke(.white, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                            .shadow(color: .black, radius: 1.5)
                            .allowsHitTesting(false)
                        }
                        ForEach(corners.indices, id: \.self) { index in
                            Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.black)
                                .frame(width: 19, height: 19)
                                .background(gold, in: Circle())
                                .position(x: corners[index].x * width, y: corners[index].y * height)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: width, height: height)
                    .offset(x: -visible.minX * width, y: -visible.minY * height)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipped()
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        let original = zoom.sourcePoint(point, in: size)
                        if tool == .zoom {
                            zoom.setScale(max(2.5, zoom.scale * 1.5), around: original)
                            tool = .mark
                        } else if tool == .mark && corners.count < 4 {
                            corners.append(original)
                        }
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { drag in
                        guard tool == .pan, zoom.scale > 1 else { return }
                        if panOrigin == nil { panOrigin = zoom.center }
                        guard let origin = panOrigin else { return }
                        zoom.moveCenter(to: CGPoint(x: origin.x - drag.translation.width / width,
                                                    y: origin.y - drag.translation.height / height))
                    }.onEnded { _ in panOrigin = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failure {
                    Text("这帧无法读取，试试移动到其他时间。")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 430)
            .background(canvas, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(scopeLabel + "  " + formatTime(position)).monospacedDigit().font(.callout)
                Slider(value: $position, in: 0...max(0.001, clock.duration), onEditingChanged: {
                    if !$0 { refresh += 1 }
                })
                .accessibilityLabel("选择能看清球台的画面")
                Button("显示此帧") { refresh += 1 }
            }
            HStack {
                Text("已标 \(corners.count) / 4").monospacedDigit()
                Button("撤销一点") {
                    corners.removeLast()
                    ends = nil
                }
                .disabled(corners.isEmpty)
                Button("重标球台") {
                    corners.removeAll()
                    ends = nil
                }
                .disabled(corners.isEmpty)
                if let layout {
                    Button("切换球网方向") { ends = layout.ends.other }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(startTitle) {
                    start(table.rotated(-turns))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(frame == nil || layout == nil)
            }
            if corners.count == 4 && layout == nil {
                Text("这四点没有围成有效的球台轮廓。请撤销错点，沿桌面边缘依次标记。")
                    .font(.caption).foregroundStyle(amberInk)
            } else {
                Text(layout == nil ? "适合固定机位和清晰白球。轨迹看不清的回合会留待确认。"
                     : "白色虚线表示球网。若方向不对，请切换后再继续。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 850)
        .task(id: refresh) {
            do {
                failure = false
                let image = try await PointDetector.calibrationFrame(source, at: clock.frameTime(at: position), turns: turns)
                if !Task.isCancelled { frame = image }
            } catch {
                if !Task.isCancelled { frame = nil; failure = true }
            }
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            Button {
                tool = tool == .zoom ? .mark : .zoom
            } label: {
                Label(tool == .zoom ? "点画面放大" : "点一下放大", systemImage: "plus.magnifyingglass")
                    .foregroundStyle(tool == .zoom ? amberInk : accent)
            }
            .help("先点球台角附近放大，再标记角点")
            Slider(value: Binding(get: { zoom.scale }, set: { scale in
                zoom.setScale(scale)
                if scale == 1 && tool == .pan { tool = .mark }
            }), in: 1...6)
            .frame(width: 91)
            .accessibilityLabel("球台画面放大倍数")
            if zoom.scale > 1 {
                Button(tool == .pan ? "继续标角" : "拖动画面") {
                    tool = tool == .pan ? .mark : .pan
                }
                Button("全图") { zoom = FrameZoom(); tool = .mark }
            }
        }
        .controlSize(.small)
        .disabled(frame == nil)
    }

    private var startTitle: String {
        switch action {
        case .cutRallies: "开始分析画面"
        case .quickHighlights: "快速找精彩"
        case .supplementOpening: "开始补查"
        case .scorePoints: "开始判分"
        case .reviewRallies: "生成复盘建议"
        case .reviewCoverage: "开始补查本局"
        case .indexFullHighlights: "开始预扫"
        case .matchReview: "开始\(MatchVideoReview.title)"
        case .timelineEvents: "标记关键事件"
        }
    }
}

// Host the AppKit player directly so imported media doesn't use the SwiftUI AVKit bridge.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let scoreboard: Scoreboard?
    let score: MatchScore
    var sourceTime = 0.0
    var rallies: [Rally] = []
    var showControls = true

    func makeCoordinator() -> PlaybackScoreOverlay { PlaybackScoreOverlay() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = showControls ? .inline : .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        context.coordinator.update(player: view, board: scoreboard, score: score, time: sourceTime, rallies: rallies)
    }
}

@MainActor
private final class PlaybackScoreOverlay: NSView {
    private struct Artwork: Equatable {
        let left: String
        let right: String
        let score: MatchScore
        let format: MatchFormat
        let placement: ScoreboardPosition
        let segmentStart: Double?
        let server: MatchSide?
    }

    private weak var playerView: AVPlayerView?
    private var artwork: Artwork?
    private var serviceBoard: Scoreboard?
    private var serviceRallies: [Rally] = []
    private var service: [Scoreboard.ServiceSpan] = []
    private var pointReasons: [Scoreboard.PointReasonCue] = []
    private var displayedReason: String?
    private var reasonWidth: CGFloat = 0
    private let badge = NSView()
    private let reasonLabel = NSView()
    private var placement: ScoreboardPosition = .defaultPosition
    private var sizeFactor = Scoreboard.defaultSize

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(player: AVPlayerView, board: Scoreboard?, score: MatchScore, time: Double, rallies: [Rally]) {
        playerView = player
        if let host = player.contentOverlayView, superview !== host {
            removeFromSuperview()
            frame = host.bounds
            autoresizingMask = [.width, .height]
            host.addSubview(self)
            if badge.superview == nil {
                badge.layer = CALayer()
                badge.wantsLayer = true
                badge.layer?.masksToBounds = true
                addSubview(badge)
                reasonLabel.layer = CALayer()
                reasonLabel.wantsLayer = true
                reasonLabel.isHidden = true
                addSubview(reasonLabel)
            }
        }
        isHidden = board == nil
        guard let board else { return }
        if serviceBoard != board || serviceRallies != rallies {
            serviceBoard = board
            serviceRallies = rallies
            service = board.serviceSpans(for: rallies)
            pointReasons = board.pointReasonCues()
        }
        let title = pointReasons.last { $0.start <= time && time < $0.end }?.title
        let reasonChanged = title != displayedReason
        if reasonChanged {
            displayedReason = title
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let reason = title.flatMap { ScoreboardRendering.reasonImage($0) }
            reasonWidth = reason?.width ?? 0
            reasonLabel.layer?.contents = reason?.image
            reasonLabel.isHidden = reason == nil
            CATransaction.commit()
        }
        let server = service.last { $0.start <= time && time < $0.end }?.player
        sizeFactor = board.sizeFactor
        placement = board.position
        let swapped = board.stripIsSwapped(at: time, score: score)
        let lineup = board.lineup(at: time)
        let next = Artwork(left: board.lineupName(swapped ? .right : .left, lineup: lineup),
                           right: board.lineupName(swapped ? .left : .right, lineup: lineup),
                           score: swapped ? MatchScore(left: score.right, right: score.left, leftGames: score.rightGames, rightGames: score.leftGames) : score,
                           format: board.format, placement: board.position,
                           segmentStart: board.format.pointTarget == nil ? nil : board.gameID(at: time), server: swapped ? server?.opposite : server)
        let artworkChanged = artwork != next
        if artworkChanged {
            let previous = artwork
            artwork = next
            badge.frame = displayedScoreRect
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let layer = badge.layer {
                layer.sublayers?.filter { $0.name == "previousDigits" }.forEach { $0.removeFromSuperlayer() }
                layer.contents = board.badge(score: score, swapped: swapped, server: server, lineup: lineup)
                if let previous, previous.score != next.score, previous.left == next.left, previous.right == next.right,
                   previous.format == next.format, previous.placement == next.placement, previous.segmentStart == next.segmentStart,
                   !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    ScoreboardRendering.fadeDigits(on: layer, board: board, previous: previous.score, swapped: false, start: 0)
                }
            }
            CATransaction.commit()
        }
        if artworkChanged || reasonChanged {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            let leftGames = next.format.showsGames ? "\(next.score.leftGames) 局，" : ""
            let rightGames = next.format.showsGames ? "\(next.score.rightGames) 局，" : ""
            let scoreLabel = "记分牌，\(next.left) \(leftGames)\(next.score.left) 分，\(next.right) \(rightGames)\(next.score.right) 分"
            setAccessibilityLabel(scoreLabel + (title.map { "，" + $0 } ?? ""))
        }
        layoutBadge()
    }

    private var displayedScoreRect: CGRect {
        guard let playerView else { return .zero }
        let video = convert(playerView.videoBounds, from: playerView)
        return placement.rect(in: video.size, format: artwork?.format ?? .singleGame, sizeFactor: sizeFactor)
            .offsetBy(dx: video.minX, dy: video.minY)
    }

    private func layoutBadge() {
        badge.frame = displayedScoreRect
        reasonLabel.frame = ScoreboardRendering.reasonRect(
            attachedTo: badge.frame, position: placement, format: artwork?.format ?? .singleGame,
            artworkWidth: reasonWidth
        )
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutBadge()
    }
}

private enum WorkspaceSizing {
    static let dividerThickness: CGFloat = 12

    static func clamp(_ size: CGFloat, to limits: ClosedRange<CGFloat>) -> CGFloat {
        guard size.isFinite else { return limits.lowerBound }
        return min(limits.upperBound, max(limits.lowerBound, size))
    }

    static func sidebarLimits(for width: CGFloat) -> ClosedRange<CGFloat> {
        284...max(284, min(680, width - 495 - dividerThickness))
    }

    static func timelineLimits(for height: CGFloat, minimum: CGFloat) -> ClosedRange<CGFloat> {
        minimum...max(minimum, min(minimum + 150, height * 0.47 - 36))
    }

    static func listLimits(for height: CGFloat, rowHeight: CGFloat, count: Int, editorHeight: CGFloat) -> ClosedRange<CGFloat> {
        rowHeight...max(rowHeight, min(rowHeight * CGFloat(count), height - editorHeight - dividerThickness))
    }
}

private struct WorkspaceDivider: View {
    let axis: Axis
    let label: String
    let size: CGFloat
    let limits: ClosedRange<CGFloat>
    var reversed = false
    let change: (CGFloat) -> Void
    let reset: () -> Void
    @State private var initialSize: CGFloat?
    @State private var hovering = false

    private var alongWidth: Bool { axis == .horizontal }
    private var active: Bool { hovering || initialSize != nil }
    private var cursor: NSCursor { alongWidth ? .resizeLeftRight : .resizeUpDown }

    var body: some View {
        ZStack {
            Rectangle().fill(line)
                .frame(width: alongWidth ? 1 : nil, height: alongWidth ? nil : 1)
            Capsule().fill(active ? gold : steel.opacity(0.56))
                .frame(width: alongWidth ? 4 : 28, height: alongWidth ? 28 : 4)
        }
        .frame(width: alongWidth ? WorkspaceSizing.dividerThickness : nil,
               height: alongWidth ? nil : WorkspaceSizing.dividerThickness)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            updateCursor()
        }
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                if initialSize == nil {
                    initialSize = size
                    updateCursor()
                }
                let delta = alongWidth ? value.translation.width : value.translation.height
                update((initialSize ?? size) + (reversed ? -delta : delta))
            }
            .onEnded { _ in
                initialSize = nil
                updateCursor()
            })
        .simultaneousGesture(TapGesture(count: 2).onEnded { reset() })
        .onDisappear {
            if active { NSCursor.arrow.set() }
        }
        .help("拖动调整" + label + "，双击恢复")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(size.rounded())) 点")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(size + 20)
            case .decrement: update(size - 20)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("恢复默认尺寸"), reset)
    }

    private func update(_ value: CGFloat) {
        let next = WorkspaceSizing.clamp(value, to: limits)
        if next != size { change(next) }
    }

    private func updateCursor() {
        (active ? cursor : .arrow).set()
    }
}

private struct PanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(panel, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(line).allowsHitTesting(false) }
    }
}

private func formatTime(_ value: Double, precise: Bool = false) -> String {
    let units = precise ? 100 : 10
    let elapsed = Int(max(0, value) * Double(units))
    let seconds = elapsed / units
    let hours = seconds / 3600
    let fraction = String(format: precise ? "%02d" : "%d", elapsed % units)
    if hours > 0 {
        return String(format: "%d:%02d:%02d.%@", hours, (seconds / 60) % 60, seconds % 60, fraction)
    }
    return String(format: "%02d:%02d.%@", seconds / 60, seconds % 60, fraction)
}

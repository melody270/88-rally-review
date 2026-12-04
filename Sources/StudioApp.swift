import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

private let accent = Color(red: 0.08, green: 0.38, blue: 0.75)
private let canvas = Color(red: 0.93, green: 0.95, blue: 0.98)
private let panel = Color.white
private let line = Color(red: 0.80, green: 0.84, blue: 0.90)

@main
struct RallyStudioApp: App {
    @StateObject private var model = StudioModel()
    @State private var importer = false

    var body: some Scene {
        WindowGroup("88复盘台", id: "studio") {
            StudioView(model: model, importer: $importer)
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.light)
                .onOpenURL { url in
                    model.requestImport(url)
                }
        }
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入录像…") { importer = true }
                    .keyboardShortcut("o")
                    .disabled(model.operation != nil)
                Button("返回导入页") { model.returnToImport() }
                    .disabled(model.page == .importVideo || model.operation != nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { model.undoEdit() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
                Button("重做") { model.redoEdit() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
        }
    }
}

private struct StudioView: View {
    @ObservedObject var model: StudioModel
    @Binding var importer: Bool
    @State private var confirmReanalysis = false
    @State private var dropTargeted = false
    @State private var showingCalibration = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(line)
            StudioStepStrip(current: model.page)
            Divider().overlay(line)
            Group {
                if model.page == .importVideo {
                    importPane
                } else {
                    HStack(spacing: 14) {
                        previewPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                        switch model.page {
                        case .selectRanges:
                            selectionSidebar.frame(width: 330)
                        case .cropFrame:
                            cropSidebar.frame(width: 330)
                        case .editor, .importVideo:
                            editorSidebar.frame(width: 330)
                        }
                    }
                }
            }
            .padding(16)
            Divider().overlay(line)
            footer
        }
        .background(canvas)
        .contentShape(Rectangle())
        .tint(accent)
        .fileImporter(isPresented: $importer, allowedContentTypes: [.movie]) { result in
            switch result {
            case .success(let url): model.requestImport(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onDrop(of: [FileDrop.type], isTargeted: $dropTargeted, perform: importDrop)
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
        .alert("打开另一段录像？", isPresented: Binding(
            get: { model.pendingReplacement != nil },
            set: { if !$0 { model.dismissReplacement() } }
        ), presenting: model.pendingReplacement) { url in
            Button("保留当前录像", role: .cancel) {
                model.dismissReplacement()
                model.continueEditing()
            }
            Button("打开新录像", role: .destructive) { model.replaceVideo(with: url) }
        } message: { url in
            Text("打开「\(url.lastPathComponent)」会清除当前选段、裁剪、剪点和比分记录。原录像及已导出的 MP4 会保留。")
        }
        .confirmationDialog("重新分析会替换自动检测的候选回合", isPresented: $confirmReanalysis) {
            Button("重新分析") { model.analyze() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("手动添加、调整过剪点、拆分或合并的片段会保留。")
        }
        .onChange(of: model.calibrationRequest) { _, request in
            if request != nil { showingCalibration = true }
        }
        .sheet(isPresented: $showingCalibration) {
            if let source = model.source {
                TableCalibrationSheet(source: source, duration: model.duration, position: model.position,
                                      previous: model.scoringTable, action: model.calibrationAction,
                                      start: model.completeCalibration)
            }
        }
    }

    private func importDrop(_ providers: [NSItemProvider]) -> Bool {
        guard model.operation == nil,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(FileDrop.type) })
        else { return false }

        Task {
            do {
                let file = try await FileDrop.resolve(provider)
                model.requestImport(file)
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
        return true
    }

    private var toolbar: some View {
        HStack(spacing: 13) {
            if model.page != .importVideo {
                Button { model.goBack() } label: {
                    Label(backTitle, systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.operation != nil)
            }
            Image(systemName: "film.stack")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 40, height: 40)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            Text("88复盘台").font(.system(size: 19, weight: .semibold))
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
            Button { importer = true } label: {
                Label(model.page == .importVideo ? "导入录像" : "更换录像", systemImage: "folder")
            }
            .disabled(model.operation != nil)
            if model.showingEditor {
                Button {
                    if model.rallies.contains(where: \.isAutomatic) {
                        confirmReanalysis = true
                    } else {
                        model.analyze()
                    }
                } label: {
                    Label("开始自动剪辑", systemImage: "waveform")
                }
                .disabled(model.operation != nil || model.rangeStart != nil)
                .help(model.rangeStart == nil ? "分析当前选择的录像范围" : "请先设终点，或取消未完成的选段。")
                Menu {
                    Button("合成一个 MP4…") { model.requestExport(.combined) }
                    Button("每个回合一个 MP4…") { model.requestExport(.separate) }
                } label: {
                    Label("导出 MP4", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(model.includedCount == 0 || model.operation != nil)
                .alert("还有 \(model.unconfirmedScores) 个回合待确认", isPresented: Binding(
                    get: { model.pendingScoreExport != nil },
                    set: { if !$0 { model.dismissScoreExport() } }
                ), presenting: model.pendingScoreExport) { mode in
                    Button("先核对比分", role: .cancel) { model.reviewScoresBeforeExport() }
                    Button("按已记分导出") { model.chooseExportDestination(mode) }
                } message: { _ in
                    Text("先核对得分方，或将发球练习、误检等片段标为「不计分」，避免成片比分少计。")
                }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 19)
        .padding(.vertical, 12)
    }

    private var backTitle: String {
        switch model.page {
        case .importVideo, .selectRanges: "返回导入"
        case .cropFrame: "返回选段"
        case .editor: "返回裁剪"
        }
    }

    private var resumeTitle: String {
        switch model.resumePage {
        case .importVideo, .selectRanges: "继续选段"
        case .cropFrame: "继续裁剪"
        case .editor: "继续剪辑"
        }
    }

    private var importPane: some View {
        VStack(spacing: 18) {
            Image(systemName: "play.rectangle")
                .font(.system(size: 48, weight: .ultraLight))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("导入一场比赛").font(.system(size: 25, weight: .semibold))
            Text(dropTargeted ? "松开鼠标即可导入" : "从访达拖入 MP4 / MOV，或选择录像。")
                .font(.callout).foregroundStyle(.secondary)
            Button("选择录像…") { importer = true }
                .controlSize(.large)
                .disabled(model.operation != nil)
            if let source = model.source {
                Divider().frame(width: 340)
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.lastPathComponent).font(.headline)
                            .lineLimit(1).truncationMode(.middle)
                        Text(model.resumePage != .editor
                             ? "已选 \(model.analysisRanges.count) 个片段"
                             : "当前剪辑 · \(model.rallies.count) 段")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Button(resumeTitle) {
                        model.continueEditing()
                    }
                        .buttonStyle(.borderedProminent)
                }
                .padding(15)
                .frame(width: 340)
                .modifier(PanelStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
        .background(Color(red: 0.87, green: 0.91, blue: 0.96), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(line).allowsHitTesting(false) }
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.source?.lastPathComponent ?? "比赛录像")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if model.source != nil {
                    Text(formatTime(model.duration)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            ZStack(alignment: .topLeading) {
                Color(red: 0.87, green: 0.91, blue: 0.96)
                if model.page == .cropFrame {
                    ZStack {
                        PlayerSurface(player: model.player, scoreboard: nil, score: model.liveScore, showControls: false)
                        if model.playbackReady {
                            CropGuide(source: model.sourceSize, crop: model.crop, commit: model.setCrop)
                        }
                    }
                    .padding(16)
                } else {
                    PlayerSurface(player: model.player,
                                  scoreboard: model.showingEditor && model.scoreboard.enabled ? model.scoreboard : nil,
                                  score: model.liveScore)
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
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(line).allowsHitTesting(false) }
            .frame(maxHeight: .infinity)
            if model.source != nil {
                if model.page == .selectRanges || (model.showingEditor && model.editorPane == .scope) {
                    RangeTrimTimeline(model: model)
                } else if model.showingEditor, model.editorPane == .rallies, let rally = model.selection {
                    rallyTrimTimeline(rally)
                } else if model.showingEditor {
                    timeline
                }
                HStack {
                    Button { model.togglePlayback() } label: {
                        Label(model.isPlaying ? "暂停" : "播放",
                              systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.playbackReady)
                    Text(formatTime(model.position))
                        .monospacedDigit()
                        .frame(minWidth: 72, alignment: .leading)
                    Slider(value: Binding(get: { model.position }, set: { seconds in model.seek(to: seconds) }),
                           in: 0...max(0.001, model.duration))
                        .accessibilityLabel("播放位置")
                    Text(formatTime(model.duration))
                        .monospacedDigit().foregroundStyle(.secondary)
                    if model.showingEditor {
                        Button { model.addManual() } label: {
                            Label("添加片段", systemImage: "plus")
                        }
                        .disabled(model.operation != nil)
                    }
                }
            }
        }
        .padding(14)
        .modifier(PanelStyle())
    }

    private func rallyTrimTimeline(_ rally: Rally) -> some View {
        let visible = AnalysisRange(start: max(0, rally.start - 3), end: min(model.duration, rally.end + 3))
        let clips = model.rallies.filter { $0.id != rally.id && $0.start < visible.end && $0.end > visible.start }
        return VStack(alignment: .leading, spacing: 5) {
            Text("拖动回合两端的把手调整剪点")
                .font(.caption).foregroundStyle(.secondary)
            TrimTimeline(range: AnalysisRange(start: rally.start, end: rally.end), visible: visible,
                         position: model.position, nearby: clips.map { AnalysisRange(start: $0.start, end: $0.end) },
                         canEdit: model.operation == nil, minimumLength: Rally.minimumLength,
                         fineTiming: true, nudge: model.frameStep, seek: model.seek) { bounds in
                model.trimRally(rally.id, to: bounds)
            }
            .id(rally.id)
        }
    }

    private var timeline: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let length = max(0.001, model.duration)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(canvas)
                if model.editorPane == .scoreboard {
                    ForEach(Array(model.scoreboard.allChanges.enumerated()), id: \.offset) { _, cue in
                        Rectangle().fill(accent)
                            .frame(width: 2, height: 11)
                            .offset(x: min(max(0, width - 2), width * cue.time / length))
                    }
                } else {
                    ForEach(model.rallies) { rally in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(rally.included ? accent.opacity(0.80) : line)
                            .frame(width: max(2, width * rally.duration / length), height: 11)
                            .offset(x: width * rally.start / length)
                    }
                }
                Rectangle().fill(.primary)
                    .frame(width: 2, height: 15)
                    .offset(x: max(0, min(width - 2, width * model.position / length)))
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                model.seek(to: length * $0.location.x / max(1, width))
            })
            .accessibilityHidden(true)
        }
        .frame(height: 15)
    }

    private var selectionSidebar: some View {
        VStack(spacing: 10) {
            rangePane
            VStack(alignment: .leading, spacing: 8) {
                if model.rangeStart != nil {
                    Text("请先设终点并加入，或取消这次选段。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    model.openCrop()
                } label: {
                    HStack {
                        Text(model.analysisRanges.isEmpty ? "使用全片，去裁剪视野" : "确认片段，去裁剪视野")
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canContinueToCrop)
            }
            .padding(12)
            .modifier(PanelStyle())
        }
    }

    private var cropSidebar: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                Text("裁剪视野").font(.title3.weight(.semibold))
                Text("拖动四角调整大小，拖动框内移动位置。框内是成片保留的画面。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("画面比例", selection: Binding(
                    get: { model.crop.aspect },
                    set: { model.setCrop(model.crop.changingAspect(to: $0, in: model.sourceSize)) }
                )) {
                    ForEach(CropAspect.allCases, id: \.self) { aspect in
                        Text(aspect.rawValue).tag(aspect)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text(model.crop.isFullFrame
                         ? "原画面 · \(Int(model.sourceSize.width.rounded())) × \(Int(model.sourceSize.height.rounded()))"
                         : "成片 · \(Int(model.cropSize.width)) × \(Int(model.cropSize.height))")
                        .font(.callout.monospacedDigit())
                    Spacer()
                    Button("恢复原画面") { model.setCrop(.full) }
                        .disabled(model.crop == .full)
                }
            }
            .padding(14)
            .modifier(PanelStyle())
            Spacer()
            VStack(alignment: .leading, spacing: 9) {
                Text(model.rangeStart != nil ? "请返回选段，设好终点或取消这次选段。"
                     : model.analysisRanges.isEmpty ? "应用到整段录像" : "应用到已选的 \(model.analysisRanges.count) 个片段")
                    .font(.caption).foregroundStyle(.secondary)
                Button { model.enterEditor() } label: {
                    HStack {
                        Text(model.crop.isFullFrame ? "保留原画面，进入剪辑" : "确认裁剪，进入剪辑")
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canEnterEditor)
            }
            .padding(12)
            .modifier(PanelStyle())
        }
    }

    private var editorSidebar: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("剪辑模式").font(.caption.weight(.semibold))
                Picker("剪辑模式", selection: Binding(
                    get: { model.clipMode }, set: { mode in model.setClipMode(mode) }
                )) {
                    Text(ClipMode.highlights.rawValue).tag(ClipMode.highlights)
                    Text(ClipMode.allRallies.rawValue).tag(ClipMode.allRallies)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(model.operation != nil)
                Text(model.clipMode == .highlights
                     ? "默认勾选评分最高的最多 10 段。"
                     : "默认勾选全部候选，包括很短的回合。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Toggle("结合画面识别回合", isOn: $model.useVideoForRallies)
                        .font(.callout)
                        .help("第一次需标记球台四角，用球的轨迹辅助识别发球和回合结束。")
                    if model.useVideoForRallies && model.scoringTable != nil {
                        Spacer()
                        Button("重标球台") { model.requestCutCalibration() }
                            .controlSize(.small)
                    }
                }
                .disabled(model.operation != nil)
                Toggle("给无比分录像补记分", isOn: Binding(
                    get: { model.supplementsScore }, set: { enabled in model.setSupplementScoring(enabled) }
                ))
                .font(.callout)
                .disabled(model.operation != nil)
                .help("剪完回合后进入判分，并把累计比分写入成片。")
            }
            .padding(10)
            .modifier(PanelStyle())
            Picker("剪辑工具", selection: $model.editorPane) {
                Text("分析范围").tag(EditorPane.scope)
                Text("回合").tag(EditorPane.rallies)
                Text("记分牌").tag(EditorPane.scoreboard)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            switch model.editorPane {
            case .scope:
                rangePane
            case .rallies:
                sidebar
            case .scoreboard:
                ScoreboardPane(model: model)
            }
        }
    }

    private var rangePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                Text(model.page == .selectRanges ? "选段" : "只分析选中的录像").font(.headline)
                Text("拖动时间轴两边的蓝色把手，调整片段起点和终点。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("当前播放位置").foregroundStyle(.secondary)
                    Spacer()
                    Text(formatTime(model.position)).monospacedDigit()
                }
                .font(.caption)
                DisclosureGroup("用播放位置精确选段") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button(model.rangeStart == nil ? "设起点" : "重设起点") { model.markRangeStart() }
                                .disabled(model.position > model.duration - AnalysisRange.minimumLength)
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
                    Text(model.page == .selectRanges ? "已选片段" : "待分析范围")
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
                    Label(model.page == .selectRanges ? "还没有选段，可直接使用全片。" : "未选范围时分析全片",
                          systemImage: "film")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(model.analysisRanges) { range in
                                HStack {
                                    Button {
                                        model.focusRange(range)
                                    } label: {
                                        Text("\(formatTime(range.start)) – \(formatTime(range.end))")
                                            .font(.system(.callout, design: .monospaced))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(formatTime(range.start)) 至 \(formatTime(range.end))")
                                    .accessibilityAddTraits(model.focusedAnalysisRange?.id == range.id ? .isSelected : [])
                                    .help("选择此片段，用时间轴把手调整")
                                    Button { model.previewRange(range) } label: {
                                        Image(systemName: "play.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(!model.playbackReady)
                                    .accessibilityLabel("预览此片段")
                                    Button { model.removeRange(range) } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("移除此分析范围")
                                }
                                .padding(8)
                                .background(model.focusedAnalysisRange?.id == range.id ? accent.opacity(0.13) : canvas,
                                            in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    Text("共 \(model.analysisRanges.count) 段 · \(formatTime(model.analysisDuration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(PanelStyle())
        .disabled(model.operation != nil)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("回合").font(.headline)
                    Spacer()
                    Text("\(model.rallies.count) 段").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Text("检测灵敏度").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $model.sensitivity, in: 0...1)
                        .accessibilityLabel("检测灵敏度")
                    Text("\(Int(model.sensitivity * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
                .help("录音较弱时可以提高灵敏度，球馆嘈杂时可以降低。")
                .disabled(model.operation != nil)
                HStack(spacing: 10) {
                    Text("回合间隔").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $model.rallyGap, in: RallyDetector.rallyGaps, step: 0.1)
                        .accessibilityLabel("回合间隔")
                    Text(String(format: "%.1f 秒", model.rallyGap))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
                .help("同一回合被切碎时调长，两球被连在一起时调短，再点「开始自动剪辑」。")
                .disabled(model.operation != nil)
                if !model.rallies.isEmpty {
                    HStack {
                        Button(model.includedCount == model.rallies.count ? "取消全选" : "全选") { model.selectAll() }
                        Button("按模式勾选") { model.resetModeSelection() }
                            .disabled(!model.rallies.contains(where: \.isAutomatic))
                    }
                    .controlSize(.small)
                    .disabled(model.operation != nil)
                }
            }
            .padding(14)
            Divider().overlay(line)
            if model.rallies.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 29, weight: .light)).foregroundStyle(.tertiary)
                    Text(model.source == nil ? "暂无回合" : "还没有回合")
                        .font(.callout.weight(.medium))
                    if model.source != nil {
                        Text("点「开始自动剪辑」分析录像，\n也可以从播放位置添加片段。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(Array(model.rallies.enumerated()), id: \.element.id) { index, rally in
                            row(rally, number: index + 1)
                        }
                    }
                    .padding(9)
                }
                .disabled(model.operation != nil)
            }
            if let rally = model.selection {
                Divider().overlay(line)
                editor(rally)
                    .disabled(model.operation != nil)
            }
        }
        .frame(maxHeight: .infinity)
        .modifier(PanelStyle())
    }

    private func row(_ rally: Rally, number: Int) -> some View {
        HStack(spacing: 8) {
            Button { model.toggle(rally.id) } label: {
                Image(systemName: rally.included ? "checkmark.square.fill" : "square")
                    .foregroundStyle(rally.included ? accent : .secondary)
                    .frame(width: 22, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rally.included ? "从成片移除" : "加入成片")
            Button { model.select(rally) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(number). \(formatTime(rally.start))  –  \(formatTime(rally.end))")
                        .font(.system(.callout, design: .monospaced))
                    if rally.timingEdited {
                        Text("已调整剪点").font(.caption2).foregroundStyle(.secondary)
                    } else if rally.visualVerified {
                        Text("画面已识别发球和结束").font(.caption2).foregroundStyle(accent)
                    } else if !rally.isAutomatic {
                        Text("手动片段").font(.caption2).foregroundStyle(.secondary)
                    } else if model.useVideoForRallies {
                        Text("声音候选 · 待核对").font(.caption2).foregroundStyle(.secondary)
                    } else if !rally.isHighlightCandidate {
                        Text(rally.impulseCount == 1 ? "单次击球声 · 建议预览" : "短回合")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text("推荐分 \(Int(rally.score.rounded()))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { model.preview(rally) } label: {
                Image(systemName: "play.circle").font(.system(size: 19))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览回合")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(model.selectedID == rally.id ? accent.opacity(0.12) : canvas,
                    in: RoundedRectangle(cornerRadius: 6))
    }

    private func editor(_ rally: Rally) -> some View {
        let previous = model.adjacentRally(offset: -1)
        let next = model.adjacentRally(offset: 1)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button {
                    if let previous { model.select(previous) }
                } label: { Image(systemName: "chevron.left") }
                    .disabled(previous == nil)
                    .accessibilityLabel("上一段")
                Button("预览整段") { model.preview(rally) }
                    .disabled(!model.playbackReady)
                Button {
                    if let next { model.select(next) }
                } label: { Image(systemName: "chevron.right") }
                    .disabled(next == nil)
                    .accessibilityLabel("下一段")
                Spacer()
                Button { model.deleteSelection() } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("删除片段")
                    .accessibilityLabel("删除片段")
            }
            boundary("入点", seconds: rally.start, start: true)
            boundary("出点", seconds: rally.end, start: false)
            HStack {
                Button("从播放点拆分") { model.splitSelection() }
                    .disabled(!model.canSplitSelection)
                Button("合并下一段") { model.mergeSelectionWithNext() }
                    .disabled(next == nil)
                    .help("将两段合成一个回合，保留后一段的判分。")
            }
            .controlSize(.small)
        }
        .padding(14)
    }

    private func boundary(_ label: String, seconds: Double, start: Bool) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Text(formatTime(seconds, precise: true)).monospacedDigit()
            Spacer()
            Button { nudgeBoundary(start: start, to: seconds - model.frameStep) } label: {
                Image(systemName: "minus")
            }
            .help("提前一帧")
            .accessibilityLabel("\(label)提前一帧")
            Button { nudgeBoundary(start: start, to: seconds + model.frameStep) } label: {
                Image(systemName: "plus")
            }
            .help("推后一帧")
            .accessibilityLabel("\(label)推后一帧")
            Button("设为播放位置") { model.setBoundary(start: start, to: model.position) }
        }
        .controlSize(.small)
        .font(.caption)
    }

    private func nudgeBoundary(start: Bool, to seconds: Double) {
        model.setBoundary(start: start, to: seconds)
        if let rally = model.selection { model.seek(to: start ? rally.start : rally.end) }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let operation = model.operation {
                Text(operation).font(.callout)
                if ["分析击球声", "分析画面与声音", "追踪回合末尾的球", "逐回合导出"].contains(operation) {
                    ProgressView(value: model.progress).frame(maxWidth: 180)
                } else {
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
            if model.page == .selectRanges || model.page == .cropFrame {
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

private struct StudioStepStrip: View {
    let current: StudioPage

    var body: some View {
        HStack(spacing: 10) {
            ForEach(StudioPage.allCases, id: \.self) { step in
                if step != .importVideo {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                stepLabel(step)
            }
        }
        .padding(.horizontal, 19)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(panel)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudioPage.allCases.map { "\($0.rawValue) \(title(for: $0))" }.joined(separator: "，"))
        .accessibilityValue("当前第 \(current.rawValue) 步，\(title(for: current))")
    }

    private func stepLabel(_ step: StudioPage) -> some View {
        let active = step == current
        let completed = step.rawValue < current.rawValue
        let numberColor = completed ? accent : Color.secondary

        return HStack(spacing: 8) {
            Text("\(step.rawValue)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(active ? Color.white : numberColor)
                .frame(width: 24, height: 24)
                .background(active ? accent : canvas, in: Circle())
            Text(title(for: step))
                .font(.callout.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? accent : .secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(accent.opacity(active ? 0.12 : 0), in: Capsule())
    }

    private func title(for step: StudioPage) -> String {
        switch step {
        case .importVideo: "选择视频"
        case .selectRanges: "选择片段"
        case .cropFrame: "裁剪视野"
        case .editor: "分析与剪辑"
        }
    }
}

private struct CropGuide: View {
    let source: CGSize
    let crop: FrameCrop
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

                    Rectangle()
                        .strokeBorder(.white, lineWidth: 2)
                        .contentShape(Rectangle())
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .gesture(drag(in: size, corner: nil))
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coordinateSpace(name: "cropPreview")
            }
        }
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
        let minimum = 0.12
        if let ratio = crop.aspect.ratio {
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

private struct RangeTrimTimeline: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        let focused = model.focusedAnalysisRange
        let whole = AnalysisRange(start: 0, end: model.duration)
        TrimTimeline(range: focused ?? whole, visible: whole, position: model.position,
                     nearby: model.analysisRanges.filter { $0.id != focused?.id },
                     pendingStart: model.rangeStart, canEdit: model.canDragRange,
                     minimumLength: AnalysisRange.minimumLength, seek: model.seek) { result in
            model.trimRange(result, replacing: focused)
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
    var fineTiming = false
    var nudge = 0.2
    let seek: (Double) -> Void
    let commit: (AnalysisRange) -> Void
    @State private var drag: TrimDrag?
    private let handleWidth: CGFloat = 19
    private let trackHeight: CGFloat = 33

    private var startLabel: String { fineTiming ? "入点" : "起点" }
    private var endLabel: String { fineTiming ? "出点" : "终点" }

    var body: some View {
        let bounds = drag?.displayed ?? range
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let available = max(1, geometry.size.width - 2 * handleWidth)
                let length = max(0.001, visible.duration)
                let x: (Double) -> CGFloat = {
                    handleWidth + min(1, max(0, ($0 - visible.start) / length)) * available
                }
                let startX = x(bounds.start)
                let endX = x(bounds.end)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5).fill(canvas)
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
                        band(startX, endX, fill: accent.opacity(0.20))
                        ForEach([1.0, trackHeight - 1], id: \.self) { y in
                            Rectangle().fill(accent)
                                .frame(width: max(1, endX - startX), height: 2)
                                .position(x: (startX + endX) / 2, y: y)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    Rectangle().fill(Color.primary)
                        .frame(width: 2, height: trackHeight - 6)
                        .position(x: x(position), y: trackHeight / 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if pendingStart == nil {
                        handle(.start, center: startX - handleWidth / 2, available: available, bounds: bounds)
                        handle(.end, center: endX + handleWidth / 2, available: available, bounds: bounds)
                    }
                }
                .coordinateSpace(name: "trimRail")
                .frame(height: trackHeight)
            }
            .frame(height: trackHeight)
            HStack {
                Text("\(startLabel) \(formatTime(pendingStart ?? bounds.start, precise: fineTiming))")
                Spacer()
                Text("\(endLabel) \(formatTime(pendingStart == nil ? bounds.end : position, precise: fineTiming))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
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
            .fill(accent)
            .overlay {
                HStack(spacing: 2) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule().fill(.white).frame(width: 1.5, height: 12)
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
            .accessibilityValue(formatTime(edge == .start ? bounds.start : bounds.end, precise: fineTiming))
            .accessibilityAdjustableAction { direction in
                guard canEdit else { return }
                let delta = direction == .increment ? nudge : -nudge
                let result = adjusted(range, edge: edge, delta: delta)
                commit(result)
                seek(edge == .start ? result.start : result.end)
            }
    }

    private func adjusted(_ range: AnalysisRange, edge: Edge, delta: Double) -> AnalysisRange {
        let minimum = min(minimumLength, visible.duration)
        switch edge {
        case .start:
            return AnalysisRange(start: max(visible.start, min(range.end - minimum, range.start + delta)), end: range.end)
        case .end:
            return AnalysisRange(start: range.start, end: min(visible.end, max(range.start + minimum, range.end + delta)))
        }
    }
}

private struct ScoreboardPane: View {
    @ObservedObject var model: StudioModel
    @State private var leftName = ""
    @State private var rightName = ""
    @State private var openingLeft = 0
    @State private var openingRight = 0
    @State private var openingLeftGames = 0
    @State private var openingRightGames = 0

    var body: some View {
        let score = model.liveScore
        let format = model.scoreboard.format
        let manualScores = model.scoreboard.cues
        ScrollView {
            scorePanel(score: score, format: format, manualScores: manualScores)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PanelStyle())
        .disabled(model.operation != nil)
        .onAppear { syncNames(); syncOpeningScore() }
        .onChange(of: model.scoreboard.leftName) { _, _ in syncNames() }
        .onChange(of: model.scoreboard.rightName) { _, _ in syncNames() }
        .onChange(of: model.scoreboard.openingScore) { _, _ in syncOpeningScore() }
    }

    private func scorePanel(score: MatchScore, format: MatchFormat, manualScores: [ScoreCue]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                Toggle("在预览和成片中显示记分牌", isOn: Binding(
                    get: { model.scoreboard.enabled }, set: { model.showScoreboard($0) }
                ))
                .font(.subheadline.weight(.semibold))
                Picker("赛制", selection: Binding(
                    get: { model.scoreboard.format }, set: { model.setMatchFormat($0) }
                )) {
                    ForEach(MatchFormat.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                if model.scoreboard.enabled {
                    Picker("画面位置", selection: Binding(
                        get: { model.scoreboard.position }, set: { placement in model.setScoreboardPosition(placement) }
                    )) {
                        ForEach(ScoreboardPosition.allCases, id: \.self) { placement in
                            Text(placement.rawValue).tag(placement)
                        }
                    }
                    .controlSize(.small)
                }
                Text("先剪出回合，再追踪球的轨迹判分。待确认回合可手动标记。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    model.requestTableCalibration()
                } label: {
                    Label("从比赛画面自动判分", systemImage: "scope")
                }
                .disabled(model.rallies.isEmpty)
                .help("适合固定机位，整张球台和白球清晰可见。")
                HStack {
                    TextField("左方选手", text: $leftName)
                        .accessibilityLabel("左方选手姓名")
                    TextField("右方选手", text: $rightName)
                        .accessibilityLabel("右方选手姓名")
                }
                .onSubmit(applyNames)
                Button("应用姓名", action: applyNames)
                    .controlSize(.small)
                    .disabled(leftName == model.scoreboard.leftName && rightName == model.scoreboard.rightName)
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
                counter(model.scoreboard.leftName, score: score, left: true, format: format)
                counter(model.scoreboard.rightName, score: score, left: false, format: format)
                if let winner = score.matchWinner {
                    Text("\(winner == .left ? model.scoreboard.leftName : model.scoreboard.rightName)获胜")
                        .font(.caption.weight(.semibold)).foregroundStyle(accent)
                }
                HStack {
                    Text("当前时间 \(formatTime(model.position))").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button(format.showsGames ? "本局分归零" : "比分归零") { model.resetScore() }
                        .disabled(score.matchWinner != nil || (score.left == 0 && score.right == 0))
                }
                .font(.caption)
            }
            .padding(14)
            Divider().overlay(line)
            VStack(alignment: .leading, spacing: 8) {
                let remaining = model.rallies.count { !model.scoreboard.isReviewed($0) }
                HStack {
                    Text("回合判分").font(.subheadline.weight(.semibold))
                    Spacer()
                    if !model.rallies.isEmpty {
                        Text("\(remaining) 待确认").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.rallies.isEmpty && manualScores.isEmpty && model.scoreboard.awards.isEmpty {
                    Text("先用「开始自动剪辑」找出回合。").font(.callout).foregroundStyle(.secondary)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(model.rallies) { rally in
                            pointRow(rally)
                        }
                        ForEach(manualScores) { cue in
                            HStack {
                                Button { model.seek(to: cue.time) } label: {
                                    HStack {
                                        Text(formatTime(cue.time))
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
                                    Text("\(formatTime(point.time)) · \(point.winner == .left ? "左方" : "右方")得分")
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
        let award = model.scoreboard.award(for: rally)
        let ignored = model.scoreboard.isNonPoint(rally)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { model.preview(rally) } label: {
                    Label(formatTime(rally.start) + " – " + formatTime(rally.end), systemImage: "play.circle")
                        .font(.caption.monospacedDigit())
                }
                .buttonStyle(.plain)
                Spacer()
                Text(ignored ? "不计分" : (award.map { $0.automatic ? "自动推断" : "已确认" } ?? "待确认"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Button("左方得分") { model.markWinner(.left, for: rally) }
                    .tint(award?.winner == .left ? accent : nil)
                    .disabled(award?.winner == .left && award?.automatic == false)
                Button("右方得分") { model.markWinner(.right, for: rally) }
                    .tint(award?.winner == .right ? accent : nil)
                    .disabled(award?.winner == .right && award?.automatic == false)
                Spacer()
                Button(ignored ? "取消不计分" : "不计分") { model.setNonPoint(rally, ignored: !ignored) }
                if let award {
                    Button { model.removeAward(award) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("取消这个回合的判分")
                }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(canvas, in: RoundedRectangle(cornerRadius: 6))
    }

    private func counter(_ name: String, score: MatchScore, left: Bool, format: MatchFormat) -> some View {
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
                .disabled(score.matchWinner != nil || points == 999)
                .accessibilityLabel("\(name)加一分")
        }
    }

    private func syncNames() {
        leftName = model.scoreboard.leftName
        rightName = model.scoreboard.rightName
    }

    private func applyNames() {
        model.setScoreboardNames(left: leftName, right: rightName)
        syncNames()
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
    let duration: Double
    let action: CalibrationAction
    let start: (TableCorners) -> Void
    @State private var position: Double
    @State private var corners: [CGPoint]
    @State private var ends: TableEnds?
    @State private var frame: CGImage?
    @State private var failure = false
    @State private var refresh = 0
    @Environment(\.dismiss) private var dismiss

    init(source: URL, duration: Double, position: Double, previous: TableCorners?,
         action: CalibrationAction, start: @escaping (TableCorners) -> Void) {
        self.source = source
        self.duration = duration
        self.action = action
        self.start = start
        _position = State(initialValue: min(position, max(0, duration - 0.05)))
        _corners = State(initialValue: previous?.points ?? [])
        _ends = State(initialValue: previous?.ends)
    }

    var body: some View {
        let aspect = frame.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1
        let table = TableCorners(points: corners, frameAspect: aspect, ends: ends)
        let layout = table.layout
        VStack(alignment: .leading, spacing: 12) {
            Text("标记球台四角").font(.title2.weight(.semibold))
            Text("从任意一角开始，沿球台边缘依次点击四个角。")
                .foregroundStyle(.secondary)
            GeometryReader { geometry in
                if let frame {
                    let ratio = min(geometry.size.width / Double(frame.width),
                                    geometry.size.height / Double(frame.height))
                    let width = Double(frame.width) * ratio
                    let height = Double(frame.height) * ratio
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
                        .stroke(.yellow, lineWidth: 2)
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
                                .background(.yellow, in: Circle())
                                .position(x: corners[index].x * width, y: corners[index].y * height)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        guard corners.count < 4 else { return }
                        corners.append(CGPoint(x: min(1, max(0, point.x / width)),
                                               y: min(1, max(0, point.y / height))))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failure {
                    Text("这帧无法读取，试试移动到其他时间。")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 350)
            .background(canvas, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(formatTime(position)).monospacedDigit()
                Slider(value: $position, in: 0...max(0.001, duration - 0.05), onEditingChanged: {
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
                Button(action == .cutRallies ? "开始分析画面" : "开始判分") {
                    start(table)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(frame == nil || layout == nil)
            }
            if corners.count == 4 && layout == nil {
                Text("这四点没有围成有效的球台轮廓。请撤销错点，沿桌面边缘依次标记。")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text(layout == nil ? "适合固定机位和清晰白球。轨迹看不清的回合会留待确认。"
                     : "白色虚线表示球网。若方向不对，请切换后再继续。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 700)
        .task(id: refresh) {
            do {
                failure = false
                let image = try await PointDetector.calibrationFrame(source, at: position)
                if !Task.isCancelled { frame = image }
            } catch {
                if !Task.isCancelled { frame = nil; failure = true }
            }
        }
    }

}

// Host the AppKit player directly so imported media doesn't use the SwiftUI AVKit bridge.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let scoreboard: Scoreboard?
    let score: MatchScore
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
        context.coordinator.update(player: view, board: scoreboard, score: score)
    }
}

@MainActor
private final class PlaybackScoreOverlay: NSView {
    private struct Artwork: Equatable {
        let left: String
        let right: String
        let score: MatchScore
        let format: MatchFormat
    }

    private weak var playerView: AVPlayerView?
    private var artwork: Artwork?
    private var image: NSImage?
    private var lastDrawRect = CGRect.zero
    private var placement: ScoreboardPosition = .defaultPosition

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(player: AVPlayerView, board: Scoreboard?, score: MatchScore) {
        playerView = player
        if let host = player.contentOverlayView, superview !== host {
            removeFromSuperview()
            frame = host.bounds
            autoresizingMask = [.width, .height]
            host.addSubview(self)
            needsDisplay = true
        }
        isHidden = board == nil
        guard let board else { return }
        if placement != board.position {
            placement = board.position
            needsDisplay = true
        }
        let next = Artwork(left: board.leftName, right: board.rightName, score: score, format: board.format)
        if artwork != next {
            artwork = next
            image = ScoreboardRendering.image(left: next.left, right: next.right, score: next.score, format: next.format)
                .map { NSImage(cgImage: $0, size: ScoreboardRendering.artboard(for: next.format)) }
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            let leftGames = next.format.showsGames ? "\(score.leftGames) 局，" : ""
            let rightGames = next.format.showsGames ? "\(score.rightGames) 局，" : ""
            setAccessibilityLabel("记分牌，\(next.left) \(leftGames)\(score.left) 分，\(next.right) \(rightGames)\(score.right) 分")
            needsDisplay = true
        }
        if displayedScoreRect != lastDrawRect { needsDisplay = true }
    }

    private var displayedScoreRect: CGRect {
        guard let playerView else { return .zero }
        let video = convert(playerView.videoBounds, from: playerView)
        return placement.rect(in: video.size, format: artwork?.format ?? .singleGame)
            .offsetBy(dx: video.minX, dy: video.minY)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = displayedScoreRect
        lastDrawRect = rect
        guard !rect.isEmpty else { return }
        image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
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

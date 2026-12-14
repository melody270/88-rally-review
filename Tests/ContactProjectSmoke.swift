import Foundation

/// 在现有带台角的项目副本上跑指定回合，参数为项目路径、从 1 开始的回合序号。
@main @MainActor
struct ContactProjectSmoke {
    static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 3)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent("test.rallyproject")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: args[1]), to: copy)
        let model = StudioModel(recoveryURL: dir.appendingPathComponent("temporary.rallyproject"))
        model.openProject(copy)
        try await idle(model)
        if model.page == .selectRanges { model.openCrop() }
        if model.page == .cropFrame { model.openGameSetup() }
        if model.page == .markGames { model.enterEditor() }
        precondition(model.showingEditor && model.scoringTable != nil)
        let clips = model.rallies, board = model.scoreboard, tracks = model.hasBallTracks
        if args[2] == "--check-boundaries" {
            let hints = (model.timelineEvents ?? []).filter { $0.kind == .boundaryCheck }
            precondition(!hints.isEmpty)
            var tested = 0
            for hint in hints {
                guard let edit = model.contactEdit(for: hint) else { continue }
                model.applyContactEdit(hint)
                precondition(model.rallies.count == clips.count + 1 && model.scoreboard == board)
                precondition(model.contactEdit(for: hint) == nil)
                model.undoEdit()
                precondition(model.rallies == clips && model.scoreboard == board)
                print(edit.title, hint.time)
                tested += 1
            }
            precondition(tested > 0)
            print("PASS: 回合边界建议、手动应用与撤销",tested,"/",hints.count)
            return
        }
        let clip = clips[Int(args[2])! - 1]
        model.select(clip)
        let prior = model.timelineEvents
        model.requestContactReview(currentRally: true)
        precondition(model.operation == StudioModel.contactOperation)
        model.cancel()
        try await idle(model)
        precondition(model.timelineEvents == prior)
        let start = Date()
        model.requestContactReview(currentRally: true)
        try await idle(model)
        precondition(model.hasContactReview && model.rallies == clips && model.scoreboard == board && model.hasBallTracks == tracks)
        let events = model.timelineEvents!.filter { $0.kind.contactCue }
        print(model.status, "耗时", Date().timeIntervalSince(start), "回合范围", clip.start, clip.end)
        for event in events {
            print(String(format: "%.3f",event.time),event.side?.rawValue ?? "-",event.title,event.reason)
            precondition(event.time >= clip.start - 1 && event.time < clip.end + 1)
        }
        let selected = events.first { $0.kind == .swing }!
        model.reviewEvent(selected, decision: .exclude)
        precondition(model.timelineEvents!.contains { $0.id == selected.id && $0.status == .excluded })
        let file = dir.appendingPathComponent("contacts.rallyproject")
        try model.saveProject(to: file)
        let reopened = StudioModel(recoveryURL: dir.appendingPathComponent("restored.rallyproject"))
        reopened.openProject(file)
        try await idle(reopened)
        precondition(reopened.timelineEvents!.contains { $0.id == selected.id && $0.status == .excluded })
        reopened.reviewEvent(selected, decision: nil)
        precondition(reopened.timelineEvents!.filter { $0.kind.contactCue } == events)
        precondition(reopened.rallies == clips && reopened.scoreboard == board && reopened.hasBallTracks == tracks)
        reopened.seek(to: selected.time)
        try reopened.saveProject(to: file)
        print("PASS: 取消、选回合扫描、排除、恢复、存盘重开、白球轨迹和比分剪点保护", file.path)
    }
    static func idle(_ model: StudioModel) async throws {
        let deadline = Date().addingTimeInterval(600)
        while model.operation != nil {
            precondition(Date() < deadline)
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(model.errorMessage == nil, model.errorMessage ?? "")
    }
}

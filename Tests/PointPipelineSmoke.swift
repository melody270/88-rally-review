import Foundation

/// 用原项目的临时副本走编辑器真实入口。参数为路径以及 game / match / cut。
@main @MainActor
struct PointPipelineSmoke {
    static func wait(_ model: StudioModel) async throws {
        let deadline = Date().addingTimeInterval(1200)
        while model.operation != nil || !model.playbackReady {
            precondition(model.errorMessage == nil, model.errorMessage ?? "")
            precondition(Date() < deadline, "分析超时")
            try await Task.sleep(for: .milliseconds(80))
        }
        precondition(model.errorMessage == nil, model.errorMessage ?? "")
    }

    static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 3)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent("input.rallyproject")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: args[1]), to: copy)
        let model = StudioModel(recoveryURL: dir.appendingPathComponent("recovery.rallyproject"))
        model.openProject(copy)
        try await wait(model)
        let clips = model.rallies, board = model.scoreboard
        let fixed = clips.filter { $0.keepsTimingOnAnalysis || board.isConfirmed($0) || $0.serverOverride != nil }
        let path = dir.appendingPathComponent("output.rallyproject")
        print("OUTPUT", path.path)
        func run() {
            switch args[2] {
            case "game": model.requestTableCalibration(game: model.reviewGame)
            case "match": model.requestMatchReview()
            case "cut": model.analyze(quickHighlights: false)
            default: preconditionFailure("未知分析模式")
            }
        }
        run()
        precondition(model.operation != nil)
        model.cancel()
        try await wait(model)
        precondition(clips == model.rallies && board == model.scoreboard)
        run()
        let start = Date()
        try await wait(model)
        print("FINISH", model.status, Date().timeIntervalSince(start))
        for original in fixed {
            guard let result = model.rallies.first(where: { $0.id == original.id }) else { fatalError("丢失已保留回合") }
            precondition(original.start == result.start && original.end == result.end &&
                         original.serverOverride == result.serverOverride && original.included == result.included)
        }
        precondition(board.awards.filter { !$0.automatic }.allSatisfy { model.scoreboard.awards.contains($0) })
        let suggestions = model.rallies.compactMap { clip -> String? in
            guard let side = model.suggestedRallyWinner(clip) else { return nil }
            return String(format: "%.2f",clip.start) + " " + side.rawValue
        }
        print("SUGGESTIONS", suggestions, "protected", fixed.count)
        try model.saveProject(to: path)
        let restored = StudioModel(recoveryURL: dir.appendingPathComponent("read.rallyproject"))
        restored.openProject(path)
        try await wait(restored)
        precondition(model.rallies == restored.rallies && model.scoreboard == restored.scoreboard)
        for clip in model.rallies {
            precondition(model.suggestedRallyWinner(clip) == restored.suggestedRallyWinner(clip))
            precondition(model.pointSequence(for: clip)?.shots == restored.pointSequence(for: clip)?.shots)
        }
        if args[2] == "game" { precondition(model.rallies == clips) }
        if let candidate = restored.rallies.first(where: { restored.suggestedRallyWinner($0) != nil }),
           let winner = restored.suggestedRallyWinner(candidate) {
            if !candidate.isBoundaryConfirmed {
                restored.markWinner(winner, for: candidate)
                precondition(!restored.scoreboard.isConfirmed(candidate))
                restored.confirmBoundaries(for: candidate)
            }
            let previous = restored.scoreboard
            restored.markWinner(winner, for: candidate)
            precondition(restored.scoreboard.isConfirmed(candidate))
            restored.undoEdit()
            precondition(previous == restored.scoreboard)
        }
        print("PASS: 取消、剪点与比分保护、保存重开、逐板序列和得分建议")
    }
}

import Foundation

/// 传入已有球台标定的项目。只在副本中执行，第二参数可选 partial。
@main @MainActor
struct SelectedScoringSmoke {
    static func idle(_ model: StudioModel) async throws {
        let deadline = Date().addingTimeInterval(1200)
        while model.operation != nil || !model.playbackReady {
            precondition(Date() < deadline && model.errorMessage == nil,model.errorMessage ?? "超时")
            try await Task.sleep(for:.milliseconds(50))
        }
        precondition(model.errorMessage == nil,model.errorMessage ?? "")
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("input.rallyproject")
        try FileManager.default.copyItem(at: URL(fileURLWithPath:args[1]), to:url)
        let model = StudioModel(recoveryURL:dir.appendingPathComponent("recovery.rallyproject"))
        model.openProject(url)
        try await idle(model)
        if args.dropFirst(2).contains("partial") {
            let remove = Set(model.scoringQueue.pending.dropFirst(3).map(\.id))
            model.setIncluded(false,ids:remove)
        }
        let before = model.rallies, board = model.scoreboard, pending = model.scoringQueue.pending
        precondition(!pending.isEmpty && model.canStartSelectedScoring)
        model.scoreSelectedRallies()
        precondition(model.operation == StudioModel.scoringOperation)
        model.cancel()
        try await idle(model)
        precondition(model.rallies == before && model.scoreboard == board && model.scorePassFinished == nil)
        let start = Date()
        model.scoreSelectedRallies()
        try await idle(model)
        precondition(model.scorePassFinished != nil && model.rallies.count == before.count)
        precondition(model.scoringQueue.toConfirm == 0)
        print("FINISH",model.status,"用时",Date().timeIntervalSince(start))
        for (i,c) in model.rallies.enumerated() {
            let old = before[i]
            precondition(c.start == old.start && c.end == old.end && c.id == old.id && c.included == old.included)
            if !pending.contains(where: { $0.id == c.id }) {
                precondition(c == old && board.award(for:c) == model.scoreboard.award(for:c))
                continue
            }
            let hint = model.scoreAdvice(for:c)!
            let player = model.suggestedRallyWinner(c)
            print(i+1, player?.rawValue ?? "-", hint.visual?.rawValue ?? "-", hint.corroborated, hint.reason)
        }
        let output = dir.appendingPathComponent("result.rallyproject")
        try model.saveProject(to:output)
        print("OUTPUT",output.path)
        let restored = StudioModel(recoveryURL:dir.appendingPathComponent("other.rallyproject"))
        restored.openProject(output)
        try await idle(restored)
        precondition(restored.rallies == model.rallies && restored.scoreboard == model.scoreboard)
        for clip in restored.scoringQueue.pending { precondition(restored.scoreAdvice(for:clip) != nil) }
        let originalBoard = restored.scoreboard
        let trusted = restored.eligibleScoreSuggestions
        print("BATCH",trusted.map { restored.scoringQueue.number(for:$0.id) })
        let labels = restored.reviewedScoreLabels
        restored.acceptScoreSuggestions(Set(restored.rallies.map(\.id)))
        precondition(restored.scoringQueue.pending.count == pending.count - trusted.count)
        precondition(restored.reviewedScoreLabels == labels)
        if !trusted.isEmpty {
            restored.undoEdit()
            precondition(restored.scoreboard == originalBoard)
        }
        if let clip = restored.scoringQueue.next(after:nil) {
            let previous = restored.suggestedRallyWinner(clip)
            let chosen = previous?.opposite ?? .left
            restored.previewEnding(clip)
            restored.pausePlayback()
            restored.markWinner(chosen,for:clip)
            precondition(restored.scoringQueue.pending.count == pending.count-1)
            precondition(restored.reviewedScoreLabels.count == labels.count + 1)
            let sampleFile = dir.appendingPathComponent("samples.json")
            try restored.saveScoreSamples(to: sampleFile)
            let data = try Data(contentsOf: sampleFile)
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let rows = json["rows"] as! [[String: Any]]
            precondition(rows.count == labels.count + 1)
            precondition(!String(decoding:data, as:UTF8.self).contains(restored.source!.lastPathComponent))
            let label = ScoreFeedback.confirmed(clip,board:restored.scoreboard)!
            precondition(previous == nil ? label.predicted == nil : label.predicted == label.reviewed.opposite)
            print("SAMPLES",json["sourceGroup"]!,rows.count)
            let marked = dir.appendingPathComponent("reviewed.rallyproject")
            try restored.saveProject(to:marked)
            let reloaded = StudioModel(recoveryURL:dir.appendingPathComponent("third.rallyproject"))
            reloaded.openProject(marked)
            try await idle(reloaded)
            precondition(reloaded.reviewedScoreLabels == restored.reviewedScoreLabels)
            restored.undoEdit()
            precondition(restored.scoreboard == originalBoard)
        }
        precondition(restored.reviewedScoreLabels == labels)
        for item in restored.scoringQueue.pending { restored.markWinner(.left, for:item) }
        precondition(restored.scoringQueue.pending.isEmpty)
        precondition(restored.scoringQueue.confirmed.count == model.scoringQueue.confirmed.count + pending.count)
        precondition(restored.exportReviewNotice?.contains("得失分原因待确认") != true)
        print("PASS: 逐球标注可导出并重开，排除批量确认，完成比分不要求先填技术标签")
        print("PASS: 取消、已勾选范围、剪点与比分保护、重开、批量确认、单球确认和撤销")
    }
}

import AVFoundation
import Foundation

// Supply a recording at least six seconds long. Only temporary projects are changed.
@main @MainActor
struct GameFramingSmoke {
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recovery = folder.appending(path: "recovery.rallyproject")
        let project = folder.appending(path: "game.rallyproject")
        let model = StudioModel(recoveryURL: recovery)
        model.importMode = .allRallies
        model.requestImport(source)
        try await ready(model)
        precondition(model.duration >= 6)
        model.openCrop()
        model.openGameSetup()
        model.setMatchFormat(.bestOfFive)
        for time in [1.5, 3, 5.5] {
            model.seek(to: time)
            model.addGameMark()
        }
        model.enterEditor()
        model.showReviewGame(3)
        precondition(model.reviewGame.id == 3 && model.selection == nil)
        let box = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let original = model.scoreboard
        model.setGameFraming(box, for: 3)
        precondition(model.rallies.isEmpty && model.reviewGame.framing == box)
        precondition(model.player.currentItem?.videoComposition?.instructions.count == 3)
        precondition(model.timelineClipDraft(for: AnalysisRange(start: 3, end: 5.5))?.crop.rect == box)
        precondition(model.timelineClipDraft(for: AnalysisRange(start: 4, end: 6))?.crop == .full)
        precondition(model.timelineClipDraft(for: AnalysisRange(start: 1.5, end: 3))?.crop == .full)
        model.undoEdit()
        precondition(model.scoreboard == original)
        model.redoEdit()
        precondition(model.reviewGame.framing == box)
        precondition(model.addManual(in: AnalysisRange(start: 3.2, end: 5)))
        let rally = model.selection!
        model.confirmBoundaries(for: rally)
        model.scrubTimeline(to: 4.75)
        model.scoreAtPlayhead(.right)
        let awards = model.scoreboard.awards
        precondition(model.scoreboard.award(for: rally)?.time == 4.75)
        precondition(model.rallyClipDraft(for: rally)?.crop.rect == box)
        let custom = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        model.setRallyFraming(custom, for: rally.id)
        let clips = model.rallies
        model.setGameFraming(nil, for: 3)
        precondition(!model.scoreboard.hasGameFraming && model.rallies == clips)
        model.undoEdit()
        precondition(model.scoreboard.awards == awards && model.rallies == clips)
        let available = CMTimeRange(start: .zero, duration: CMTime(value: 6, timescale: 1))
        let spans = ClipExporter.framingSpans(clips, within: available, crop: .full, sourceScore: nil,
                                              games: model.scoreboard.games)
        precondition(spans.map { $0.range.start.seconds } == [0, 3, 3.2, 5, 5.5])
        precondition(spans.map { $0.crop.rect } == [FrameCrop.full.rect, box, custom, box, FrameCrop.full.rect])
        try model.saveProject(to: project)
        model.closeProjectWindow()
        let reopened = StudioModel(recoveryURL: recovery)
        reopened.openProject(project)
        try await ready(reopened)
        precondition(reopened.scoreboard.games.map(\.framing) == [nil, nil, box, nil])
        precondition(reopened.scoreboard.awards == awards && reopened.rallies == clips)
        let secondBox = CGRect(x: 0, y: 0.25, width: 0.75, height: 0.75)
        reopened.setGameFraming(secondBox, for: 1.5)
        reopened.showReviewGame(1.5)
        precondition(reopened.addManual(in: AnalysisRange(start: 1.6, end: 2.9)))
        reopened.confirmBoundaries(for: reopened.selection!)
        reopened.scrubTimeline(to: 2.6)
        reopened.scoreAtPlayhead(.left)
        let before = reopened.scoreboard
        let beforeClips = reopened.rallies
        precondition(before.awards.count == 2)
        reopened.showReviewGame(3)
        reopened.setGameFraming(nil, for: 3)
        var expected = before
        expected.games[2].framing = nil
        precondition(reopened.scoreboard == expected && reopened.rallies == beforeClips)
        reopened.undoEdit()
        precondition(reopened.scoreboard == before && reopened.rallies == beforeClips)
        print("PASS: game crop before detection, preview, inheritance, per-rally priority, reset, undo, save, scores")
    }

    private static func ready(_ model: StudioModel) async throws {
        for _ in 0..<300 {
            if model.operation == nil && model.playbackReady { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        preconditionFailure(model.errorMessage ?? "Player did not load")
    }
}

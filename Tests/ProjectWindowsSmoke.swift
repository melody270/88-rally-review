import AppKit
import Foundation

// Run with a short local recording containing audio. Only temporary projects are edited.
@main @MainActor
struct ProjectWindowsSmoke {
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let video = URL(fileURLWithPath: CommandLine.arguments[1])
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recovery = dir.appending(path: "LastReview.rallyproject")
        let a = dir.appending(path: "A.rallyproject")
        let b = dir.appending(path: "B.rallyproject")
        let first = StudioModel(recoveryURL: recovery)
        let second = StudioModel(recoveryURL: recovery)
        let windows = [NSWindow(), NSWindow()]
        defer { withExtendedLifetime(windows) {} }
        first.attachProjectWindow(windows[0])
        second.attachProjectWindow(windows[1])
        for (model, url) in [(first, a), (second, b)] {
            model.importMode = .allRallies
            model.requestImport(video)
            try await ready(model)
            model.openCrop()
            model.openGameSetup()
            model.enterEditor()
            model.setScoreboardNames(left: url.lastPathComponent, right: "对手")
            try model.saveProject(to: url)
            model.saveRecovery()
        }
        let originalBoard = first.scoreboard
        let firstHistory = first.currentProjectHistoryID!
        let secondHistory = second.currentProjectHistoryID!
        precondition(firstHistory != secondHistory && first.player !== second.player)
        second.closeProjectWindow()
        let editor = StudioModel(recoveryURL: recovery)
        editor.attachProjectWindow(windows[1])
        first.analyze(quickHighlights: false)
        if first.calibrationRequest != nil {
            first.completeCalibration(TableCorners(points: [
                CGPoint(x: 0.22, y: 0.44), CGPoint(x: 0.77, y: 0.44),
                CGPoint(x: 0.77, y: 0.66), CGPoint(x: 0.22, y: 0.66)
            ]))
        }
        precondition(first.operation == "分析画面与声音")
        editor.openProject(firstHistory, recovering: true)
        editor.openProject(a)
        precondition(editor.source == nil && editor.operation == nil)
        editor.openProject(secondHistory, recovering: true)
        try await ready(editor)
        precondition(first.operation != nil && editor.scoreboard.leftName == "B.rallyproject")
        precondition(editor.addManual(in: AnalysisRange(start: 0.3, end: 2.2)))
        let rally = editor.rallies[0]
        editor.confirmBoundaries(for: rally)
        editor.scrubTimeline(to: 1.9)
        editor.scoreAtPlayhead(.right)
        let point = editor.scoreboard.award(for: rally)
        precondition(point?.winner == .right && point?.time == 1.9)
        editor.undoEdit()
        precondition(editor.scoreboard.award(for: rally) == nil)
        editor.redoEdit()
        precondition(editor.scoreboard.award(for: rally) == point)
        do {
            try editor.saveProject(to: a)
            preconditionFailure("Another window owns A")
        } catch { precondition(editor.projectURL == b) }
        editor.saveRecovery()
        let data = try Data(contentsOf: b)
        try await ready(first)
        first.saveRecovery()
        let saved = try Data(contentsOf: b)
        precondition(saved == data && first.scoreboard.leftName == originalBoard.leftName)
        precondition(first.scoreboard.awards == originalBoard.awards)
        precondition(editor.scoreboard.award(for: rally) == point)
        let title = "周末乒乓球团体赛 · 第一阶段小组赛 · 甲队对乙队第三场单打正反手分析与精彩回合剪辑 🏓"
        let originalClips = editor.rallies
        try editor.renameProject(title, historyID: secondHistory)
        precondition(editor.projectTitle == title && editor.projectURL == b)
        precondition(editor.recentProjects.first { $0.id == secondHistory }?.title == title)
        editor.closeProjectWindow()
        first.closeProjectWindow()
        let reopened = StudioModel(recoveryURL: recovery)
        let renamed = title + " · 复盘版"
        try reopened.renameProject(renamed, historyID: secondHistory)
        precondition(reopened.recentProjects.first { $0.id == secondHistory }?.title == renamed)
        reopened.openProject(b)
        try await ready(reopened)
        precondition(reopened.projectTitle == renamed && reopened.rallies == originalClips)
        print("PASS: long titles survive editor and home renames, save and reopen")
        precondition(reopened.scoreboard.award(for: rally) == point)
        precondition(reopened.addManual(in: AnalysisRange(start: 2.4, end: 3.0)))
        precondition(reopened.addManual(in: AnalysisRange(start: 3.2, end: 4.0)))
        precondition(reopened.addManual(in: AnalysisRange(start: 4.2, end: 5.0)))
        let clips = reopened.rallies
        reopened.select(clips[0])
        let before = reopened.scoreboard
        precondition(clips.allSatisfy(\.isBoundaryConfirmed))
        precondition(!reopened.addManual(in: AnalysisRange(start: 2.3, end: 2.6)))
        precondition(reopened.addManual())
        precondition(reopened.selection?.start == clips[0].end && reopened.selection?.end == clips[1].start)
        precondition(!reopened.selection!.isBoundaryConfirmed)
        reopened.undoEdit()
        reopened.select(clips[0])
        reopened.seek(to: 4.01)
        precondition(reopened.addManual())
        precondition(reopened.selection?.start == 4.01 && reopened.selection?.end == clips[3].start)
        reopened.undoEdit()
        precondition(reopened.rallies == clips && reopened.scoreboard == before)
        reopened.select(clips[0])
        print("PASS: quick add follows playhead or current cut, respects next cut and preserves scores on undo")
        let step = reopened.reviewStep(for: clips[0])
        let edge = reopened.editRallyBoundary(start: false, to: 2.3)
        precondition(edge?.end == 2.3 && reopened.reviewStep(for: reopened.selection!) == step)
        precondition(reopened.scoreboard == before && reopened.selectedID == clips[0].id)
        reopened.undoEdit()
        precondition(reopened.rallies == clips)
        let shortened = reopened.editRallyBoundary(start: false, to: 1)
        precondition(shortened!.end > point!.time && reopened.scoreboard == before)
        reopened.undoEdit()
        reopened.select(clips[1])
        precondition(reopened.editRallyBoundary(start: true, to: clips[1].start) == nil)
        precondition(reopened.selection!.isBoundaryConfirmed)
        _ = reopened.editRallyBoundary(start: true, to: 2.5)
        precondition(reopened.reviewStep(for: reopened.selection!) == .winner)
        reopened.undoEdit()
        precondition(reopened.rallies == clips && reopened.scoreboard == before)
        print("PASS: trim accepts the cut without advancing or moving a saved point")
        let enclosed = reopened.rallyIDs(inside: AnalysisRange(start: 1.0, end: 4.3))
        precondition(enclosed == [clips[1].id, clips[2].id])
        reopened.deleteRallies(enclosed)
        precondition(reopened.rallies == [clips[0], clips[3]] && reopened.scoreboard.awards == before.awards)
        reopened.undoEdit()
        precondition(reopened.rallies == clips && reopened.scoreboard == before)
        reopened.deleteRallies([clips[0].id, clips[3].id])
        precondition(reopened.rallies == [clips[1], clips[2]] && reopened.scoreboard.awards.isEmpty)
        reopened.undoEdit()
        precondition(reopened.rallies == clips && reopened.scoreboard == before)
        reopened.redoEdit()
        precondition(reopened.rallies.count == 2 && reopened.scoreboard.awards.isEmpty)
        print("PASS: enclosed and nonconsecutive deletion, protected edges, atomic undo and redo")
        print("PASS: background analysis, concurrent editing, undo, redo, duplicate prevention, save and reopen")

        reopened.undoEdit()
        precondition(reopened.scoreboard == before)
        for format in [MatchFormat.raceTo60, .raceTo100] {
            reopened.setMatchFormat(format)
            reopened.setOpeningScore(left: 2, right: 10)
            let review = reopened.audit(for: reopened.reviewGame)
            precondition(review.confirmed == GamePoints(left: 2, right: 11))
            precondition(review.roundListScore == GamePoints(right: 1))
            precondition(reopened.scoreboard.awards == before.awards)
        }
        reopened.setMatchFormat(.bestOfThree)
        let regular = reopened.audit(for: reopened.reviewGame)
        precondition(regular.roundListScore == regular.confirmed)
        print("PASS: rally header isolates race points without changing regular games or award times")
    }

    static func ready(_ model: StudioModel) async throws {
        for _ in 0..<1200 {
            if model.operation == nil && model.playbackReady { break }
            if model.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        precondition(model.errorMessage == nil && model.operation == nil && model.playbackReady,
                     model.errorMessage ?? model.status)
    }
}

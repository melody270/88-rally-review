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
        editor.closeProjectWindow()
        first.closeProjectWindow()
        let reopened = StudioModel(recoveryURL: recovery)
        reopened.openProject(b)
        try await ready(reopened)
        precondition(reopened.scoreboard.award(for: rally) == point)
        print("PASS: background analysis, concurrent editing, undo, redo, duplicate prevention, save and reopen")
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

import AVFoundation
import Foundation

@main @MainActor
struct RallyPreviewSmoke {
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try checkFoldedClock()
        try await checkRallyPreview(source, in: directory)
        try await checkRangeReplacement(source, in: directory)
        print("PASS: folded clock, bounded in-rally playback, original timeline/context, selected-rally sequence, and range replacement")
    }

    private static func checkFoldedClock() throws {
        guard let clock = FoldedRallyClock([
            AnalysisRange(start: 2, end: 3), AnalysisRange(start: 3, end: 4),
            AnalysisRange(start: 6, end: 7), AnalysisRange(start: 6.25, end: 7.5)
        ]), clock.duration == 3.5, clock.seams == [2],
            clock.offset(at: 5) == 2, !clock.contains(5),
            clock.sourceTime(at: 2, preferPreviousEnd: true) == 4,
            clock.sourceTime(at: 2) == 6, clock.sourceTime(at: 2.25) == 6.25 else {
            throw StateError("folded clock must skip gaps, count overlapping footage once, and map both sides of a join")
        }
    }

    private static func checkRangeReplacement(_ source: URL, in directory: URL) async throws {
        let model = StudioModel(recoveryURL: directory.appendingPathComponent("range-recovery.rallyproject"))
        model.importMode = .allRallies
        model.requestImport(source)
        try await waitForIdle(model)
        let original = AnalysisRange(start: 1, end: 4)
        model.trimRange(original, replacing: nil)
        model.openCrop()
        model.openGameSetup()
        model.enterEditor()
        guard model.addManual(in: AnalysisRange(start: 1.5, end: 3)), let clip = model.selection else {
            throw StateError("fixture rally was not added")
        }
        model.confirmBoundaries(for: clip)
        model.markWinner(.left, for: clip)
        let cuts = model.rallies
        let awards = model.scoreboard.awards
        guard awards.count == 1 else { throw StateError("fixture score was not recorded") }

        let replacement = AnalysisRange(start: 4.5, end: 5.8)
        model.editorPane = .scope
        model.trimRange(replacement, replacing: original)
        guard model.rallies.isEmpty, model.selection == nil, model.scoreboard.awards.isEmpty,
              model.exportClips(ids: [clip.id]).isEmpty else {
            throw StateError("old cuts or scores leaked into the new range")
        }
        model.undoEdit()
        guard model.rallies == cuts, model.scoreboard.awards == awards else {
            throw StateError("undo did not recover the confirmed cut and score")
        }
        model.redoEdit()
        let file = directory.appendingPathComponent("range-replacement.rallyproject")
        try model.saveProject(to: file)
        let reopened = StudioModel(recoveryURL: directory.appendingPathComponent("range-reopened.rallyproject"))
        reopened.openProject(file)
        try await waitForIdle(reopened)
        guard reopened.analysisRanges == [replacement], reopened.rallies.isEmpty,
              reopened.scoreboard.awards.isEmpty else { throw StateError("reopened project used the wrong range") }
        reopened.trimRange(original, replacing: replacement)
        guard reopened.rallies == cuts, reopened.scoreboard.awards == awards else {
            throw StateError("reselecting the old range after reopening lost its confirmed data")
        }
    }

    private static func checkRallyPreview(_ source: URL, in directory: URL) async throws {
        for scoped in [false, true] {
            let recovery = directory.appendingPathComponent("preview-\(scoped).rallyproject")
            let model = StudioModel(recoveryURL: recovery)
            model.importMode = .allRallies
            model.requestImport(source)
            try await waitForIdle(model)
            if scoped {
                model.trimRange(AnalysisRange(start: 1, end: 6), replacing: nil)
            }
            model.openCrop()
            model.openGameSetup()
            model.setPlayerNameInput(" 小明 ", for: .left)
            model.setPlayerNameInput("小李", for: .right)
            model.enterEditor()
            guard model.scoreboard.leftName == "小明", model.scoreboard.rightName == "小李" else {
                throw StateError("entering the editor saves the setup names for the scoreboard")
            }
            try await waitForPlayback("editor ready, scoped: \(scoped)") { model.showingEditor && model.playbackReady }
            model.seek(to: 2)
            model.addManual()
            model.setBoundary(start: false, to: 3)
            model.seek(to: 3)
            model.addManual()
            model.setBoundary(start: false, to: 4)
            guard model.rallies.count == 2 else { throw StateError("expected two adjacent rallies") }
            let first = model.rallies[0]
            let next = model.rallies[1]
            guard first.end == next.start, model.usesSelectionClock == scoped else {
                throw StateError("preview fixture should place two rallies at the same cut")
            }

            model.setPlaybackRate(2)
            model.preview(first)
            try await verifyBoundedPreview(model, first: first, next: next)

            let finding = CoverageFinding(kind: .preparation, range: AnalysisRange(start: first.start, end: first.end),
                                          rally: first.id)
            model.previewCoverage(finding, in: model.reviewGame, focused: true, rate: 2)
            try await verifyBoundedPreview(model, first: first, next: next)
            model.previewCoverage(finding, in: model.reviewGame, context: true)
            try await waitForPlayback("coverage context crosses the cut") { model.player.currentTime().seconds > next.start + 0.15 }
            model.pausePlayback()

            model.scrubTimeline(to: first.end - 0.15)
            model.togglePlayback()
            try await waitForPlayback("timeline playback crosses the cut") { model.player.currentTime().seconds > next.start + 0.15 }
            model.pausePlayback()

            model.confirmBoundaries(for: first)
            model.markWinner(.left, for: first)
            let cuts = model.rallies
            let awards = model.scoreboard.awards
            guard awards.count == 1 else { throw StateError("folded preview fixture requires a confirmed score") }
            model.setPlaybackRate(1)
            model.seek(to: 2.6)
            model.setFoldedRallyTimeline(true)
            guard model.foldedRallyClock?.duration == 2, model.selectedID == first.id else {
                throw StateError("folded mode must cover the selected rally")
            }
            try await waitForPlayback("seek inside first rally") { abs(model.player.currentTime().seconds - 2.6) < 0.02 }
            model.togglePlayback()
            do {
                try await waitForPlayback("play from inside the rally") { model.player.rate > 0 }
            } catch {
                throw StateError("folded playback did not start at \(model.player.currentTime().seconds); editor position \(model.position), limit \(String(describing: model.player.currentItem?.forwardPlaybackEndTime))")
            }
            guard model.player.currentTime().seconds >= 2.59 else {
                throw StateError("the folded preview restarted at the rally's in point")
            }
            try await verifyBoundedPreview(model, first: first, next: next)
            model.togglePlayback()
            try await waitForPlayback("replay the current rally from its in point") {
                model.player.rate > 0 && model.player.currentTime().seconds < 2.35
            }
            model.pausePlayback()
            model.setFoldedRallyTimeline(false)
            guard model.rallies == cuts, model.scoreboard.awards == awards else {
                throw StateError("folding changed cut or score data")
            }

            model.trimRally(next.id, to: AnalysisRange(start: 3.5, end: next.end))
            model.seek(to: 2.8)
            model.setFoldedRallyTimeline(true)
            try await waitForPlayback("seek before the omitted gap") { abs(model.player.currentTime().seconds - 2.8) < 0.02 }
            model.movePlayhead(by: 0.4)
            guard model.selectedID == next.id, abs(model.position - 3.7) < 0.001 else {
                throw StateError("stepping the folded clock must skip the omitted gap")
            }
            model.setFoldedRallyTimeline(false)
            model.setPlaybackRate(0.5)
            model.toggleRallyPreview(ids: [first.id, next.id])
            model.toggleRallyPreview()
            try await Task.sleep(for: .milliseconds(120))
            guard model.isRallyPreviewPaused, model.player.rate == 0 else {
                throw StateError("pausing while the first clip is loading must hold playback")
            }
            model.togglePlayback()
            try await waitForPlayback("play first selected rally") {
                let seconds = model.player.currentTime().seconds
                return model.player.rate > 0 && seconds >= 2.25 && seconds < first.end
            }
            model.toggleRallyPreview()
            let pausedAt = model.player.currentTime().seconds
            try await Task.sleep(for: .milliseconds(200))
            guard model.isPreviewingRallies, model.isRallyPreviewPaused, model.selectedID == first.id,
                  pausedAt < first.end, abs(model.player.currentTime().seconds - pausedAt) < 0.04 else {
                throw StateError("pause must keep the current rally and position")
            }
            model.togglePlayback()
            try await waitForPlayback("resume inside the first rally") {
                model.player.currentTime().seconds >= pausedAt + 0.08 && model.selectedID == first.id
            }
            try await waitForPlayback("play second selected rally") {
                model.player.currentTime().seconds >= 3.6 && model.selectedID == next.id
            }
            model.togglePlayback()
            let secondPause = model.player.currentTime().seconds
            guard model.isRallyPreviewPaused else { throw StateError("space must also pause the sequence") }
            model.toggleRallyPreview()
            guard model.selectedID == next.id, model.player.currentTime().seconds >= secondPause - 0.04 else {
                throw StateError("toolbar must continue from the second rally")
            }
            try await waitForPlayback("selected-rally sequence finishes") { !model.isPreviewingRallies }
            guard model.selectedID == next.id, model.position > 3.9, model.position < next.end else {
                throw StateError("sequence should continue to the next clip and stop within its out point")
            }
        }
    }

    private static func verifyBoundedPreview(_ model: StudioModel, first: Rally, next: Rally) async throws {
        try await waitForPlayback("start rally preview") { model.player.rate > 0 }
        guard let limit = model.player.currentItem?.forwardPlaybackEndTime, limit.isNumeric,
              limit.seconds < next.start, next.start - limit.seconds < 0.001 else {
            throw StateError("rally playback must stop inside its own out point")
        }
        do {
            try await waitForPlayback("reach the rally out point") {
                model.player.rate == 0 && model.player.currentItem?.forwardPlaybackEndTime.isValid == false
            }
        } catch {
            throw StateError("stopped at \(model.player.currentTime().seconds), expected \(limit.seconds), rate \(model.player.rate)")
        }
        guard model.player.currentTime().seconds < next.start, model.selectedID == first.id else {
            throw StateError("preview stopped on the next rally")
        }
    }

    private static func waitForPlayback(_ phase: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw StateError("preview playback timed out: \(phase)")
    }

    private static func waitForIdle(_ model: StudioModel) async throws {
        for _ in 0..<200 {
            if model.operation == nil {
                if let error = model.errorMessage { throw StateError(error) }
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw StateError("editor timed out")
    }
}

private struct StateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

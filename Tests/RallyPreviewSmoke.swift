import AVFoundation
import Foundation

@main @MainActor
struct RallyPreviewSmoke {
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try checkFoldedClock()
        try checkTrimWindow()
        try checkCalibrationZoom()
        try await checkRallyPreview(source, in: directory)
        try await checkRangeReplacement(source, in: directory)
        try await checkTimelineEndpoints(source, in: directory)
        try await checkScopeAfterEditing(source, in: directory)
        print("PASS: folded score timing, trim, cutoff and clip tools, bounded playback, folded and selected-rally sequences, calibration zoom, and confirmed scope")
    }

    private static func checkFoldedClock() throws {
        guard let clock = VideoRangeClock([
            AnalysisRange(start: 2, end: 3), AnalysisRange(start: 3, end: 4),
            AnalysisRange(start: 6, end: 7), AnalysisRange(start: 6.25, end: 7.5)
        ]), clock.duration == 3.5, clock.seams == [2],
            clock.offset(at: 5) == 2, !clock.contains(5),
            clock.sourceTime(at: 2, preferPreviousEnd: true) == 4,
            clock.sourceTime(at: 2) == 6, clock.sourceTime(at: 2.25) == 6.25 else {
            throw StateError("folded clock must skip gaps, count overlapping footage once, and map both sides of a join")
        }
    }

    private static func checkTrimWindow() throws {
        let first = AnalysisRange(start: 2, end: 3)
        let second = AnalysisRange(start: 3.5, end: 4.5)
        let limits = RallyTrimLimits(original: second, available: AnalysisRange(start: 3, end: 5))
        guard let before = VideoRangeClock([first, second]),
              let after = VideoRangeClock([first, limits.moving(start: true, to: 3.2)]) else {
            throw StateError("expected the folded trims to produce two visible clips")
        }
        let visible = AnalysisRange(start: 0.3, end: 1.9)
        let anchored = after.window(visible, keeping: second.end, at: before.offset(at: second.end))
        guard abs((after.offset(at: second.end) - anchored.start) - (before.offset(at: second.end) - visible.start)) < 0.0001,
              abs(after.offset(at: second.end) - after.offset(at: 3.2) - 1.3) < 0.0001,
              limits.moving(start: true, to: 1).start == 3,
              limits.moving(start: false, to: 7).end == 5 else {
            throw StateError("folded editing must hold the opposite edge and stop at neighboring footage")
        }
    }

    private static func checkCalibrationZoom() throws {
        let display = CGSize(width: 700, height: 350)
        var zoom = FrameZoom()
        let before = zoom.sourcePoint(CGPoint(x: 525, y: 87.5), in: display)
        zoom.setScale(4, around: before)
        let center = zoom.sourcePoint(CGPoint(x: 350, y: 175), in: display)
        guard abs(center.x - 0.75) < 0.0001, abs(center.y - 0.25) < 0.0001 else {
            throw StateError("zoomed table clicks must map back to the original frame")
        }
        zoom.moveCenter(to: CGPoint(x: -1, y: 3))
        guard zoom.viewport.minX == 0, zoom.viewport.maxY == 1 else {
            throw StateError("zoomed calibration view must stay inside the frame")
        }
    }

    private static func checkScopeAfterEditing(_ source: URL, in directory: URL) async throws {
        let model = StudioModel(recoveryURL: directory.appendingPathComponent("scope-recovery.rallyproject"))
        model.importMode = .allRallies
        model.requestImport(source)
        try await waitForIdle(model)
        model.trimRange(AnalysisRange(start: 1.5, end: 3), replacing: nil)
        model.trimRange(AnalysisRange(start: 5, end: 7), replacing: nil)
        model.openCrop()
        model.openGameSetup()
        model.enterEditor()
        try await waitForPlayback("two-scope editor ready") { model.showingEditor && model.playbackReady }
        model.requestCutCalibration()
        guard let clock = model.frameSelectionClock,
              model.calibrationFrameRanges == model.analysisRanges,
              clock.duration == 3.5, clock.frameTime(at: 1.5) == 5, clock.frameTime(at: 3.5) < 7,
              !model.canExportRally(Rally(start: 2.5, end: 5.5, score: 0, impulseCount: 0)) else {
            throw StateError("selected frame and export scope must skip the source gap")
        }
        _ = try await PointDetector.calibrationFrame(source, at: clock.frameTime(at: 1.5))
        model.playPreview(from: 2.2, to: 5.5, rate: 2)
        try await waitForPlayback("bounded preview starts") { model.player.rate > 0 }
        let stop = model.player.currentItem!.forwardPlaybackEndTime.seconds
        guard 2.99 < stop, stop < 3 else {
            throw StateError("contextual preview must stop before an unselected gap")
        }
        try await waitForPlayback("bounded preview finishes") {
            model.player.rate == 0 && model.player.currentItem?.forwardPlaybackEndTime.isValid == false
        }
    }

    private static func checkTimelineEndpoints(_ source: URL, in directory: URL) async throws {
        let model = StudioModel(recoveryURL: directory.appendingPathComponent("endpoints-recovery.rallyproject"))
        model.importMode = .allRallies
        model.requestImport(source)
        try await waitForIdle(model)
        model.seek(to: 0.1)
        guard model.rangeAdjustedToPlayhead(start: false) == nil else {
            throw StateError("end-first selection must respect the minimum clip length")
        }
        model.seek(to: 3.25)
        model.setAnalysisRangeBoundaryAtPlayhead(start: false)
        guard model.analysisRanges == [AnalysisRange(start: 0, end: 3.25)] else {
            throw StateError("setting the end first must preserve the implicit start of the video")
        }
        model.seek(to: 1.5)
        model.setAnalysisRangeBoundaryAtPlayhead(start: true)
        guard model.analysisRanges == [AnalysisRange(start: 1.5, end: 3.25)] else {
            throw StateError("changing the start must not move the chosen end")
        }
        model.undoEdit()
        guard model.analysisRanges == [AnalysisRange(start: 0, end: 3.25)] else {
            throw StateError("undo must restore the previous start only")
        }
        model.useFullVideo()
        model.seek(to: 1.25)
        model.markRangeStart()
        model.seek(to: 3.5)
        guard model.canFinishRange else { throw StateError("playhead must be available as the new end") }
        model.finishRange()
        model.seek(to: 2.5)
        guard model.rangeAdjustedToPlayhead(start: false)?.end == 2.5 else {
            throw StateError("the selected range must accept a new end from the playhead")
        }
        model.setAnalysisRangeBoundaryAtPlayhead(start: false)
        guard model.rangeStart == nil, model.analysisRanges == [AnalysisRange(start: 1.25, end: 2.5)] else {
            throw StateError("setting the end must preserve the start and finish the selection")
        }
        model.openCrop()
        model.openGameSetup()
        model.enterEditor()
        model.editorPane = .scope
        model.seek(to: 4)
        model.markRangeStart()
        model.seek(to: 5)
        model.finishRange()
        guard model.analysisRanges == [AnalysisRange(start: 1.25, end: 2.5), AnalysisRange(start: 4, end: 5)] else {
            throw StateError("the editor scope must be able to finish a second selection at the playhead")
        }
        model.seek(to: 2)
        model.setAnalysisRangeBoundaryAtPlayhead(start: true)
        guard model.analysisRanges == [AnalysisRange(start: 1.25, end: 2.5), AnalysisRange(start: 4, end: 5)] else {
            throw StateError("setting an overlapping boundary must not merge neighboring selections")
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
        try await waitForPlayback("range editor ready") { model.playbackReady }
        guard model.addManual(in: AnalysisRange(start: 1.5, end: 3)), let clip = model.selection else {
            throw StateError("fixture rally was not added")
        }
        model.confirmBoundaries(for: clip)
        model.markWinner(.left, for: clip)
        let cuts = model.rallies
        let awards = model.scoreboard.awards
        guard awards.count == 1 else { throw StateError("fixture score was not recorded") }

        // Correct the point in place, including after a manual timing change.
        model.moveRallyScore(clip, to: 2.123)
        let stamp = model.position
        guard let edited = model.scoreboard.award(for: clip), edited.time == 2.123,
              edited.timingEdited, model.correctRallyWinner(edited),
              !model.correctRallyWinner(edited), model.scoreboard.awards.count == 1,
              let flipped = model.scoreboard.award(for: clip), flipped.winner == .right,
              flipped.time == edited.time, flipped.timingEdited, !flipped.automatic,
              model.rallies == cuts, model.position == stamp, model.selectedID == clip.id else {
            throw StateError("row correction must keep the exact marker and reject stale clicks")
        }
        model.undoEdit()
        guard model.scoreboard.award(for: clip) == edited else { throw StateError("undo correction") }
        model.undoEdit()
        guard model.scoreboard.awards == awards else { throw StateError("undo marker change") }

        // A highlight is independent of export inclusion, scoring and selection.
        let playhead = model.position
        model.reviewHighlight(clip.id, as: true)
        var marked = cuts
        marked[0].highlightReview = true
        let highlights = await model.highlightLibrary()
        guard model.rallies == marked, model.scoreboard.awards == awards,
              model.selection?.id == clip.id, model.position == playhead,
              highlights.contains(where: { $0.clip.id == clip.id }) else {
            throw StateError("highlight confirmation changed the edit or missed the library")
        }
        model.reviewHighlight(clip.id, as: nil)
        let cleared = await model.highlightLibrary()
        guard model.rallies == cuts, model.scoreboard.awards == awards,
              !cleared.contains(where: { $0.clip.id == clip.id }) else {
            throw StateError("clearing a highlight must restore an unrated manual rally")
        }
        model.undoEdit()
        guard model.rallies == marked else { throw StateError("undo lost highlight confirmation") }
        model.undoEdit()
        guard model.rallies == cuts else { throw StateError("undo did not restore original rally") }

        // The rally knife only commits after preview. An exact shared edge
        // is legal, but even one frame of overlap must leave the edit intact.
        let draft = AnalysisRange(start: clip.end, end: 3.8)
        model.player.isMuted = true
        guard !model.addManual(in: AnalysisRange(start: clip.end - model.frameStep, end: draft.end)),
              !model.canInsertRally(in: AnalysisRange(start: clip.end, end: 4.5)),
              model.canInsertRally(in: draft) else { throw StateError("invalid knife bounds") }
        model.previewTimelineRange(draft)
        try await waitForPlayback("knife preview starts") { model.player.rate > 0 }
        guard let out = model.player.currentItem?.forwardPlaybackEndTime, abs(out.seconds - draft.end) < 0.001 else {
            throw StateError("knife preview did not use the selected end")
        }
        try await waitForPlayback("knife preview stops") { model.player.rate == 0 }
        guard model.rallies == cuts, model.scoreboard.awards == awards,
              model.addManual(in: draft), model.rallies.count == cuts.count + 1,
              model.selection?.start == draft.start, model.selection?.end == draft.end,
              model.rallies.first == cuts.first, model.scoreboard.awards == awards else {
            throw StateError("preview or adding a rally affected a previously scored clip")
        }
        model.undoEdit()
        guard model.rallies == cuts, model.scoreboard.awards == awards else {
            throw StateError("one undo must remove only the inserted rally")
        }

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

            let saved = model.rallies
            model.setClipSpeed(.double, for: first.id)
            guard model.rallies[0].speed == .double, model.rallies[1] == next,
                  model.rallyClipDraft(for: model.rallies[0])?.clipSpeed == .double,
                  abs(model.exportDuration(for: model.rallies) - 1.5) < 0.01 else {
                throw StateError("a speed edit should only shorten the selected clip in the movie")
            }
            model.setPlaybackRate(1)
            model.toggleRallyPreview(ids: [first.id, next.id])
            try await waitForPlayback("first rally at double speed") { model.player.rate == 2 }
            model.toggleRallyPreview()
            model.toggleRallyPreview()
            try await waitForPlayback("resume at double speed") { model.player.rate == 2 }
            try await waitForPlayback("next rally restores normal speed") { model.selectedID == next.id && model.player.rate == 1 }
            model.pausePlayback()
            model.undoEdit()
            guard model.rallies == saved else { throw StateError("undo clip speed") }
            model.redoEdit()
            guard model.rallies[0].speed == .double else { throw StateError("redo clip speed") }
            model.setClipSpeed(.normal, for: first.id)
            guard model.rallies == saved else { throw StateError("restore normal speed") }

            model.setPlaybackRate(2)
            model.select(first, at: first.start + 0.7)
            model.preview(first)
            try await waitForPlayback("replay restarts from the in point") {
                model.player.rate > 0 && abs(model.player.currentTime().seconds - first.start) < 0.3
            }
            try await verifyBoundedPreview(model, first: first, next: next)
            guard model.rallies == saved, model.scoreboard.awards.isEmpty else {
                throw StateError("replay must not edit the rally or score")
            }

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
            let foldedCuts = model.rallies
            guard let clock = model.foldedRallyClock,
                  let target = model.rallyScoreTime(for: first.id, near: clock.sourceTime(at: 0.45)),
                  abs(target - 2.45) < 0.0001,
                  model.rallyScoreTime(for: next.id, near: 3.7) == nil else {
                throw StateError("the folded clock should resolve the confirmed score point only")
            }
            model.moveRallyScore(first, to: target)
            guard let moved = model.scoreboard.award(for: first), moved.time == target,
                  moved.winner == awards[0].winner, model.rallies == foldedCuts else {
                throw StateError("moving the score point must preserve the winner and cuts")
            }
            let acrossGap = clock.sourceTime(at: 1.1)
            guard let bounded = model.rallyScoreTime(for: first.id, near: acrossGap),
                  acrossGap > first.end, bounded < first.end else {
                throw StateError("dragging across a folded gap must leave the score inside its own rally")
            }
            model.moveRallyScore(first, to: acrossGap)
            guard model.scoreboard.award(for: first)?.time == bounded, model.rallies == foldedCuts else {
                throw StateError("the committed score point should use the bounded drag time")
            }
            model.undoEdit()
            model.undoEdit()
            guard model.scoreboard.awards == awards, model.rallies == foldedCuts else {
                throw StateError("undoing score-point edits must restore the original timing and cuts")
            }
            model.setPlaybackRate(0.5)
            model.scrubTimeline(to: 2.35)
            try await waitForPlayback("seek to the middle of the first rally") {
                abs(model.player.currentTime().seconds - 2.35) < 0.02
            }
            model.toggleAutoplay(.all)
            try await waitForPlayback("folded sequence starts at the playhead") {
                model.isAutoplaying && model.player.rate > 0
            }
            guard model.selectedID == first.id, model.player.currentTime().seconds >= 2.34 else {
                throw StateError("folded sequence restarted before the playhead")
            }
            model.toggleRallyPlayback(foldedCuts[0])
            let foldedPausedAt = model.player.currentTime().seconds
            try await Task.sleep(for: .milliseconds(120))
            guard model.autoplay == .all, model.isRallyPreviewPaused, abs(model.player.currentTime().seconds - foldedPausedAt) < 0.02 else {
                throw StateError("pausing folded playback moved its position")
            }
            model.togglePlayback()
            try await waitForPlayback("folded sequence resumes at the paused position") {
                model.selectedID == first.id && model.player.currentTime().seconds >= foldedPausedAt + 0.06
            }
            try await waitForPlayback("folded sequence skips the gap") {
                model.selectedID == next.id && model.player.currentTime().seconds >= 3.5
            }
            try await waitForPlayback("folded sequence stops at the final cut") { !model.isAutoplaying }
            guard model.autoplay == .all, !model.isPreviewingRallies, model.selectedID == next.id,
                  model.position > 3.9, model.position < next.end,
                  model.rallies == foldedCuts, model.scoreboard.awards == awards else {
                throw StateError("folded sequence wrapped at the final cut or changed reviewed data")
            }
            model.scrubTimeline(to: 2.35)
            model.togglePlayback()
            try await waitForPlayback("scrubbing keeps autoplay") {
                model.isPreviewingRallies && model.player.rate > 0 && model.player.currentTime().seconds >= 2.34
            }
            model.toggleAutoplay(.all)
            guard model.autoplay == nil, model.player.rate > 0 else {
                throw StateError("turning off autoplay must let the current rally finish")
            }
            try await waitForPlayback("autoplay off stops at first cut") {
                model.player.rate == 0 && model.selectedID == first.id && model.atRallyEnd(first)
            }
            try checkCutTools(model, first: first, next: next, awards: awards)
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
            model.select(first, at: 2.25)
            model.toggleAutoplay(.all)
            model.preview(first)
            try await waitForPlayback("manual playback keeps autoplay across gaps") {
                model.selectedID == next.id && model.player.rate > 0
            }
            model.togglePlayback()
            model.toggleAutoplay(.all)
            guard model.autoplay == nil, model.player.rate == 0, model.selectedID == next.id else {
                throw StateError("disabling autoplay while paused must not resume")
            }
            if !model.rallies[0].included { model.toggle(first.id) }
            if !model.rallies[1].included { model.toggle(next.id) }
            model.select(model.rallies[1], at: 3.65)
            model.toggleAutoplay(.checked)
            try await waitForPlayback("checked autoplay starts at current position") {
                model.selectedID == next.id && model.player.rate > 0 && model.player.currentTime().seconds >= 3.64
            }
            model.toggleAutoplay(.checked)
            model.pausePlayback()
            guard model.autoplay == nil, model.scoreboard.awards == awards,
                  model.rallies.map(\.start) == foldedCuts.map(\.start), model.rallies.map(\.end) == foldedCuts.map(\.end) else {
                throw StateError("autoplay changed edits")
            }
            try await checkHighlightAutoplay(model)
        }
    }

    private static func checkHighlightAutoplay(_ model: StudioModel) async throws {
        let first = model.rallies[0], next = model.rallies[1]
        model.toggleAutoplay(.highlights)
        guard model.autoplay == nil, model.highlightExport(.all).clips.isEmpty,
              model.highlightExport(.exceptional).clips.isEmpty else {
            throw StateError("empty highlights must not fall back to checked clips")
        }
        if first.included { model.toggle(first.id) }
        model.togglePictureHighlight(first.id, double: false)
        model.togglePictureHighlight(next.id, double: true)
        let cuts = model.rallies, points = model.scoreboard.awards
        guard model.autoplayCount(.highlights) == 2, model.autoplayCount(.exceptional) == 1,
              !cuts[0].included, cuts[0].doubleHighlight == nil else {
            throw StateError("legacy stars are independent of export checks")
        }
        let picks: Set<UUID> = [next.id]
        model.toggleListPreview(picks)
        try await waitForPlayback("filtered preview starts at the selected rally") {
            model.selectedID == next.id && model.player.rate > 0
        }
        model.toggleListPreview(picks)
        let stopped = model.player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(80))
        guard model.isRallyPreviewPaused, model.listPreviewIDs == picks,
              abs(model.player.currentTime().seconds - stopped) < 0.04 else {
            throw StateError("filtered playback lost its selection or position")
        }
        model.toggleListPreview(picks)
        try await waitForPlayback("filtered preview resumes") {
            model.selectedID == next.id && model.player.currentTime().seconds > stopped
        }
        try await waitForPlayback("filtered preview ends") { model.listPreviewIDs.isEmpty }
        let highlights = model.highlightExport(.all)
        let exceptional = model.highlightExport(.exceptional)
        guard model.highlightExport(.all, ids: []).clips.isEmpty,
              model.highlightExport(.all, ids: [next.id]).clips.map(\.id) == [next.id],
              model.highlightExport(.exceptional, ids: [first.id]).clips.isEmpty,
              model.highlightExport(.exceptional, ids: [first.id, next.id]).clips.map(\.id) == [next.id] else {
            throw StateError("explicit highlight picks must be intersected with the requested star level")
        }
        guard highlights.clips.map(\.id) == [first.id, next.id], exceptional.clips.map(\.id) == [next.id],
              highlights.clips.allSatisfy(\.included), exceptional.clips.allSatisfy(\.included),
              highlights.skipped == 0, exceptional.skipped == 0, model.rallies == cuts, model.scoreboard.awards == points else {
            throw StateError("highlight export must select stars in order without changing checks or scores")
        }
        model.togglePictureHighlight(next.id, double: true)
        guard model.highlightExport(.all).clips.map(\.id) == [first.id], model.highlightExport(.exceptional).clips.isEmpty else {
            throw StateError("a checked rally with its star removed must not be exported as a highlight")
        }
        model.undoEdit()
        model.select(cuts[0], at: first.start + 0.25)
        model.toggleAutoplay(.highlights)
        try await waitForPlayback("highlight resumes at playhead") {
            model.selectedID == first.id && model.player.rate > 0 && model.player.currentTime().seconds >= first.start + 0.25
        }
        model.toggleRallyPlayback(cuts[0])
        let paused = model.player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(100))
        guard model.isRallyPreviewPaused, abs(model.player.currentTime().seconds - paused) < 0.04,
              model.highlightNeighbor(of: first, previous: false)?.id == next.id else {
            throw StateError("paused highlight moved or lost its neighbor")
        }
        model.togglePlayback()
        try await waitForPlayback("next double star plays across the gap") { model.selectedID == next.id && model.player.rate > 0 }
        try await waitForPlayback("stop after last star") { !model.isPreviewingRallies }
        model.select(cuts[0])
        model.toggleAutoplay(.exceptional)
        try await waitForPlayback("only double stars") { model.selectedID == next.id && model.player.rate > 0 }
        guard model.highlightNeighbor(of: next, previous: true) == nil else { throw StateError("double-star navigation") }
        model.togglePlayback()
        model.toggleAutoplay(.exceptional)
        guard model.autoplay == nil, model.player.rate == 0, model.rallies == cuts, model.scoreboard.awards == points else {
            throw StateError("highlight playback modified the project or resumed on cancel")
        }
    }

    private static func checkCutTools(_ model: StudioModel, first: Rally, next: Rally, awards: [PointAward]) throws {
        model.select(first, at: 2.25)
        let original = model.rallies
        guard let extended = model.editRallyBoundary(start: false, to: 5), extended.end == 3.5,
              model.selection?.id == first.id, model.rallies.last?.id == next.id,
              model.scoreboard.awards.map(\.winner) == awards.map(\.winner) else {
            throw StateError("out point should extend into the gap and stop at the next clip without losing the checked score")
        }
        model.undoEdit()
        guard model.rallies == original, model.scoreboard.awards == awards else {
            throw StateError("one undo must restore the trim and scoreboard")
        }

        model.select(first, at: 2.25)
        model.setRallyEdgeAtPlayhead(start: true)
        guard model.selection?.start == 2.25 else { throw StateError("set in point must use source playhead time") }
        model.undoEdit()

        model.select(first, at: 2.5)
        model.splitSelection()
        guard model.rallies.count == original.count + 1, model.scoreboard.awards.count == awards.count else {
            throw StateError("splitting should add one clip and keep the recorded point")
        }
        model.undoEdit()
        guard model.rallies == original, model.scoreboard.awards == awards else {
            throw StateError("undo should restore the original split cut and score")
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

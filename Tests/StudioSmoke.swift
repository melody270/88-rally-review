import AVFoundation
import Foundation

@main @MainActor
struct StudioSmoke {
    static func main() async throws {
        let model = StudioModel()
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let match = directory.appendingPathComponent("match.mp4")
        let urlProvider = NSItemProvider(object: match as NSURL)
        let bytesProvider = NSItemProvider(item: match.dataRepresentation as NSData, typeIdentifier: FileDrop.type)
        let droppedURL = try await FileDrop.resolve(urlProvider)
        let droppedBytes = try await FileDrop.resolve(bytesProvider)
        guard droppedURL == match, droppedBytes == match else { throw StateError("file URL drag data") }
        guard !model.showingEditor else { throw StateError("initial import page") }
        model.requestImport(droppedURL)
        try await waitForIdle(model)
        guard model.page == .selectRanges, model.canContinueToCrop, abs(model.duration - 12) < 0.1 else {
            throw StateError("import opens range selection and loads duration")
        }
        model.analyze()
        guard model.operation == nil, model.rallies.isEmpty else { throw StateError("cannot analyze before confirming ranges") }
        for _ in 0..<120 where !model.playbackReady && model.playbackFailure == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard model.playbackReady else { throw StateError(model.playbackFailure ?? "preview did not load") }

        model.seek(to: 5.5)
        model.markRangeStart()
        model.openCrop()
        guard model.page == .selectRanges, !model.canContinueToCrop else {
            throw StateError("uncompleted range must stay on the selection page")
        }
        model.seek(to: 8.2)
        model.finishRange()
        model.seek(to: 7.5)
        model.markRangeStart()
        model.seek(to: 9.4)
        model.finishRange()
        guard model.analysisRanges == [AnalysisRange(start: 5.5, end: 9.4)] else {
            throw StateError("overlapping analysis scopes merge")
        }
        model.returnToImport()
        model.continueEditing()
        guard model.page == .selectRanges, model.analysisRanges.count == 1 else {
            throw StateError("return and resume keep the range selection")
        }
        model.openCrop()
        model.analyze()
        let portraitCrop = model.crop.changingAspect(to: .portrait, in: model.sourceSize)
        guard model.page == .cropFrame, model.rallies.isEmpty, model.operation == nil,
              model.canOpenGames, model.analysisRanges.count == 1 else {
            throw StateError("crop step follows selection and analysis waits for confirmation")
        }
        model.setCrop(portraitCrop)
        model.undoEdit()
        guard model.crop == .full else { throw StateError("undo restores original frame") }
        model.redoEdit()
        model.goBack()
        guard model.page == .selectRanges, model.crop == portraitCrop,
              model.player.currentItem?.videoComposition == nil else {
            throw StateError("going back preserves crop and plays the original frame")
        }
        model.openCrop()
        model.openGameSetup()
        guard abs(model.navigationDuration - 3.9) < 0.001, model.position == 5.5,
              model.sourceTime(atOffset: 1) == 6.5 else {
            throw StateError("game setup must use selected time span")
        }
        model.seek(to: model.duration)
        guard model.position == 9.4 else { throw StateError("cannot seek past selected footage during game setup") }
        model.enterEditor()
        guard model.showingEditor, model.usesSelectionClock, abs(model.navigationDuration - 3.9) < 0.001,
              model.navigationOffset(at:5.5) == 0, model.sourceTime(atOffset:1) == 6.5,
              model.analysisRanges.count == 1, model.rallies.isEmpty,
              model.player.currentItem?.videoComposition?.renderSize == CGSize(width: 108, height: 192) else {
            throw StateError("confirmed ranges are preserved entering the editor without auto-starting")
        }
        model.analyze()
        try await waitForIdle(model)
        guard model.editorPane == .rallies, model.rallies.count == 1, model.rallies[0].start >= 5.5 else {
            throw StateError("editor must use the chosen scope")
        }
        model.useFullVideo()
        model.analyze()
        try await waitForIdle(model)
        guard model.rallies.count == 2, model.includedCount == 2 else {
            throw StateError("auto analysis through editor")
        }
        model.goBack()
        guard model.page == .markGames else { throw StateError("returning from editing opens game setup") }
        model.goBack()
        guard model.page == .cropFrame, model.player.currentItem?.videoComposition == nil else {
            throw StateError("returning to crop shows the original frame")
        }
        model.setCrop(.full)
        model.openGameSetup()
        model.enterEditor()
        guard model.rallies.count == 2, model.player.currentItem?.videoComposition == nil else {
            throw StateError("reframing does not discard detected rallies")
        }
        model.undoEdit()
        guard model.crop == portraitCrop, model.player.currentItem?.videoComposition != nil else {
            throw StateError("undo updates the editor playback crop")
        }

        model.seek(to: 4.25)
        model.addManual()
        model.setBoundary(start: false, to: 5.5)
        guard let manual = model.selection, manual.impulseCount == 0,
              abs(manual.duration - 1.25) < 0.01 else { throw StateError("manual trim") }
        model.toggle(manual.id)
        guard model.rallies.count == 3, model.includedCount == 2 else { throw StateError("export selection") }
        model.undoEdit()
        guard model.includedCount == 3 else { throw StateError("undo restores inclusion") }
        model.redoEdit()
        guard model.includedCount == 2 else { throw StateError("redo restores edited inclusion") }
        model.deleteSelection()
        model.undoEdit()
        guard model.selection?.id == manual.id, model.rallies.count == 3 else {
            throw StateError("undo restores removed clip")
        }
        model.showScoreboard(true)
        model.setScoreboardNames(left: "小明", right: "小李")
        model.adjustScore(left: true, by: 1)
        guard model.liveScore.left == 1 else { throw StateError("live scoring") }
        model.undoEdit()
        guard model.liveScore.left == 0, model.scoreboard.enabled, model.scoreboard.leftName == "小明" else {
            throw StateError("undo last point without clearing names")
        }
        model.redoEdit()
        guard model.liveScore.left == 1 else { throw StateError("redo point") }
        let marked = model.rallies[0]
        model.confirmBoundaries(for: marked)
        model.markWinner(.right, for: marked)
        guard model.scoreboard.award(for: marked)?.winner == .right else { throw StateError("record point winner") }
        model.undoEdit()
        guard model.scoreboard.award(for: marked) == nil else { throw StateError("undo winner") }
        model.redoEdit()
        guard model.scoreboard.award(for: marked)?.winner == .right else { throw StateError("redo winner") }
        guard model.scoreboard.position == .topCenter else { throw StateError("broadcast placement defaults to top-center") }
        model.setScoreboardPosition(.bottomLeft)
        guard model.scoreboard.position == .bottomLeft else { throw StateError("position changes") }
        model.undoEdit()
        guard model.scoreboard.position == .topCenter else { throw StateError("undo restores position") }
        model.returnToImport()
        guard !model.showingEditor, model.source == match, model.rallies.count == 3 else {
            throw StateError("return must keep the current edit")
        }
        model.continueEditing()
        guard model.showingEditor, model.selection?.id == manual.id, model.includedCount == 2 else {
            throw StateError("resume keeps trim and export selection")
        }
        model.returnToImport()
        model.requestImport(match)
        guard model.showingEditor, model.rallies.count == 3 else {
            throw StateError("reopening the same source must resume")
        }
        let anotherVideo = directory.appendingPathComponent("silent.mov")
        model.requestImport(anotherVideo)
        guard model.pendingReplacement == anotherVideo, model.source == match else {
            throw StateError("a new source requires confirmation before clearing clips")
        }
        model.dismissReplacement()
        guard model.pendingReplacement == nil, model.rallies.count == 3 else {
            throw StateError("dismissing replacement keeps edit")
        }
        model.requestImport(anotherVideo)
        model.replaceVideo(with: anotherVideo)
        try await waitForIdle(model)
        guard model.page == .selectRanges, model.source == anotherVideo, model.rallies.isEmpty, model.crop == .full else {
            throw StateError("confirmed replacement starts at range selection")
        }
        let rawMatch = directory.appendingPathComponent("point-match.mp4")
        model.requestImport(rawMatch)
        try await waitForIdle(model)
        model.openCrop()
        model.openGameSetup()
        model.enterEditor()
        model.setSupplementScoring(true)
        model.setOpeningScore(left: 6, right: 4)
        model.analyze()
        try await waitForIdle(model)
        guard model.supplementsScore, model.scoreboard.enabled, model.editorPane == .rallies,
              model.calibrationRequest != nil, model.unconfirmedScores == 1 else {
            throw StateError("raw-video mode enters scoring setup after analysis")
        }
        model.requestExport(.combined)
        guard model.pendingScoreExport == .combined else { throw StateError("incomplete score prompts before export") }
        model.reviewScoresBeforeExport()
        guard model.pendingScoreExport == nil, model.editorPane == .rallies, model.selection != nil else {
            throw StateError("review prompt opens a rally to review")
        }
        let table = TableCorners(points: [
            CGPoint(x: 0.22, y: 0.44), CGPoint(x: 0.77, y: 0.44),
            CGPoint(x: 0.77, y: 0.66), CGPoint(x: 0.22, y: 0.66),
        ])
        model.detectWinners(table: table)
        try await waitForIdle(model)
        guard let detected = model.scoreboard.awards.first, detected.automatic,
              detected.winner == .left, model.scoreboard.enabled,
              model.scoreboard.score(at: 0) == MatchScore(left: 6, right: 4),
              model.scoreboard.score(at: 10) == MatchScore(left: 6, right: 4),
              model.unconfirmedScores == 1, model.scoreboard.onlyConfirmedPoints,
              let candidate = model.rallies.first else {
            throw StateError("automatic scoring in highlights stays a suggestion")
        }
        model.markWinner(.right, for: candidate)
        model.setLossStage(.receive, for: candidate)
        guard model.scoreboard.award(for: candidate)?.automatic == true, model.selection?.lossStage == nil,
              model.reviewStep(for: candidate) == .boundaries else {
            throw StateError("reviewing the boundaries comes before scoring or picking a stroke")
        }
        model.undoEdit()
        guard model.scoreboard.awards.isEmpty, model.unconfirmedScores == 1,
              let rawRally = model.rallies.first else { throw StateError("undo automatic scoring") }
        model.setNonPoint(rawRally, ignored: true)
        model.detectWinners(table: table)
        guard model.unconfirmedScores == 0, model.scoreboard.awards.isEmpty, model.operation == nil else {
            throw StateError("ignored practice or false-positive clip does not change score or block export")
        }
        model.setNonPoint(rawRally, ignored: false)
        model.confirmBoundaries(for: rawRally)
        model.markWinner(.right, for: rawRally)
        guard model.scoreboard.score(at: 10) == MatchScore(left: 6, right: 5),
              model.unconfirmedScores == 0 else { throw StateError("manual review can correct a point") }

        if let award = model.scoreboard.award(for: rawRally) { model.removeAward(award) }
        model.setClipMode(.allRallies)
        model.requestTableCalibration(game: model.reviewGame)
        try await waitForIdle(model)
        guard let suggestion = model.scoreboard.award(for: rawRally), suggestion.automatic,
              model.audit(for: model.reviewGame).pending.map(\.id) == [rawRally.id],
              model.scoreboard.score(at: 10) == MatchScore(left: 6, right: 4), model.editorPane == .rallies else {
            throw StateError("a detected winner stays in game review without changing the confirmed score")
        }
        model.reviewPointReasons = true
        model.markWinner(suggestion.winner, for: rawRally)
        guard model.audit(for: model.reviewGame).pending.isEmpty,
              model.audit(for: model.reviewGame).pendingLoss.map(\.id) == [rawRally.id],
              model.scoreboard.score(at: 10) == MatchScore(left: 7, right: 4) else {
            throw StateError("accepting an automatic suggestion adds its point to the scoreboard")
        }
        model.setLossStage(.unclear, for: rawRally)
        guard let reviewed = model.selection, model.reviewStep(for: reviewed) == .complete else {
            throw StateError("an explicitly unclear stroke completes the review")
        }
        let savedReview = model.scoreboard.award(for: reviewed)
        model.trimRally(reviewed.id, to: AnalysisRange(start: reviewed.start, end: reviewed.end - 0.15))
        guard let trimmedReview = model.selection, model.reviewStep(for: trimmedReview) == .complete,
              model.scoreboard.award(for: trimmedReview) == savedReview,
              trimmedReview.lossStage == .unclear else { throw StateError("editing preserves confirmation, score timing and the saved label") }

        let coverageModel = StudioModel()
        coverageModel.requestImport(directory.appendingPathComponent("short-match.mp4"))
        try await waitForIdle(coverageModel)
        coverageModel.openCrop()
        coverageModel.openGameSetup()
        coverageModel.enterEditor()
        coverageModel.analyze()
        try await waitForIdle(coverageModel)
        guard coverageModel.clipMode == .highlights, coverageModel.rallies.count == 4,
              coverageModel.includedCount == 1 else { throw StateError("highlight defaults") }
        let originalIDs = coverageModel.rallies.map(\.id)
        coverageModel.setClipMode(.allRallies)
        guard coverageModel.rallies.map(\.id) == originalIDs, coverageModel.includedCount == 4 else {
            throw StateError("all-rallies mode includes short points without replacing clips")
        }
        coverageModel.undoEdit()
        guard coverageModel.clipMode == .highlights, coverageModel.includedCount == 1 else {
            throw StateError("undo restores clip mode and selection")
        }
        coverageModel.redoEdit()
        guard coverageModel.clipMode == .allRallies, coverageModel.includedCount == 4 else {
            throw StateError("redo restores all-rallies mode")
        }
        coverageModel.useVideoForRallies = true
        let weakClip = coverageModel.rallies[0]
        guard coverageModel.needsRallyConfirmation(weakClip), coverageModel.includedCount == 1,
              coverageModel.exportClips(ids: [weakClip.id]).isEmpty else {
            throw StateError("weak sound candidates stay visible and excluded in video-assisted review")
        }
        coverageModel.confirmBoundaries(for: weakClip)
        guard coverageModel.exportClips(ids: [weakClip.id]).map(\.id) == [weakClip.id] else {
            throw StateError("confirming a suspected rally makes it eligible for export")
        }
        coverageModel.undoEdit()
        coverageModel.useVideoForRallies = false
        let firstClip = coverageModel.rallies[0]
        let secondClip = coverageModel.rallies[1]
        coverageModel.select(firstClip)
        let edit = AnalysisRange(start: firstClip.start + 0.10, end: firstClip.end + 0.12)
        coverageModel.trimRally(firstClip.id, to: edit)
        guard coverageModel.selection?.start == edit.start, coverageModel.selection?.end == edit.end else {
            throw StateError("dragging the rally handles changes both cut boundaries")
        }
        let splitTime = (edit.start + edit.end) / 2
        coverageModel.seek(to: splitTime)
        coverageModel.splitSelection()
        guard coverageModel.rallies.count == 5,
              coverageModel.rallies[0].end == splitTime, coverageModel.rallies[1].start == splitTime else {
            throw StateError("split a selected rally at the playhead")
        }
        coverageModel.undoEdit()
        guard coverageModel.selection?.id == firstClip.id, coverageModel.rallies.count == 4 else {
            throw StateError("undo restores the unsplit rally")
        }
        coverageModel.confirmBoundaries(for: firstClip)
        coverageModel.markWinner(.left, for: firstClip)
        coverageModel.mergeSelectionWithNext()
        guard coverageModel.rallies.count == 3, coverageModel.selection?.id == secondClip.id,
              coverageModel.selection?.start == edit.start, coverageModel.selection?.end == secondClip.end else {
            throw StateError("join both parts of a rally and remove the duplicate clip")
        }
        guard coverageModel.scoreboard.award(for: secondClip)?.winner == .left,
              coverageModel.scoreboard.award(for: firstClip) == nil else {
            throw StateError("a confirmed point survives merging a mistaken split")
        }
        coverageModel.analyze()
        try await waitForIdle(coverageModel)
        guard coverageModel.rallies.count == 3, coverageModel.selection?.id == secondClip.id,
              coverageModel.selection?.start == edit.start else {
            throw StateError("reanalyzing preserves manually edited clips")
        }
        let middle = coverageModel.rallies[1]
        let following = coverageModel.rallies[2]
        coverageModel.select(middle)
        coverageModel.confirmBoundaries(for: middle)
        coverageModel.markWinner(.left, for: middle)
        let movedTime = middle.end - 0.25
        coverageModel.moveRallyScore(middle, to: movedTime)
        coverageModel.markWinner(.right, for: middle)
        guard coverageModel.scoreboard.award(for: middle)?.time == movedTime,
              coverageModel.scoreboard.award(for: middle)?.winner == .right else {
            throw StateError("correcting the point winner preserves the adjusted cue")
        }
        coverageModel.deleteSelection()
        guard coverageModel.selection?.id == following.id, coverageModel.position == following.start,
              coverageModel.scoreboard.award(for: middle) == nil else {
            throw StateError("deleting a middle clip continues at the next clip")
        }
        coverageModel.undoEdit()
        guard coverageModel.selection?.id == middle.id, coverageModel.scoreboard.award(for: middle)?.time == movedTime else {
            throw StateError("undo restores the deleted clip and its adjusted score cue")
        }
        coverageModel.seek(to: 2)
        coverageModel.adjustScore(left: true, by: 1)
        let movedCue = coverageModel.moveScoreChange(from: 2, to: 2.375)
        guard coverageModel.scoreboard.cues.map(\.time) == [movedCue],
              coverageModel.scoreboard.score(at: 2.1).left == 0,
              coverageModel.scoreboard.score(at: 2.4).left == 1 else {
            throw StateError("a standalone score cue can move to a new source time")
        }
        try await checkGameReview(match)
        try await checkSequentialReview(directory.appendingPathComponent("short-match.mp4"))
        try await checkProjectLifecycle(match, in: directory)
        let trimModel = StudioModel()
        trimModel.requestImport(match)
        try await waitForIdle(trimModel)
        trimModel.trimRange(AnalysisRange(start: 1, end: 12), replacing: nil)
        let fromLeft = AnalysisRange(start: 1, end: 12)
        guard trimModel.focusedAnalysisRange == fromLeft else { throw StateError("first handle commits a selection") }
        let shortened = AnalysisRange(start: 1, end: 5)
        trimModel.trimRange(shortened, replacing: fromLeft)
        guard trimModel.analysisRanges == [shortened] else { throw StateError("other handle updates the same range") }
        trimModel.undoEdit()
        guard trimModel.focusedAnalysisRange == fromLeft else { throw StateError("undo restores the handle position") }
        trimModel.redoEdit()
        trimModel.seek(to: 8)
        trimModel.addRangeNearPlayhead()
        let added = AnalysisRange(start: 8, end: 9)
        guard trimModel.analysisRanges == [shortened, added], trimModel.focusedAnalysisRange == added else {
            throw StateError("new range keeps the prior selection")
        }
        trimModel.focusRange(shortened)
        let adjusted = AnalysisRange(start: 2, end: 5)
        trimModel.trimRange(adjusted, replacing: shortened)
        guard trimModel.analysisRanges == [adjusted, added], trimModel.focusedAnalysisRange == adjusted else {
            throw StateError("moving a handle changes only the focused range")
        }

        let visualModel = StudioModel()
        visualModel.requestImport(directory.appendingPathComponent("visual-serves.mov"))
        try await waitForIdle(visualModel)
        visualModel.openCrop()
        visualModel.openGameSetup()
        visualModel.enterEditor()
        visualModel.setClipMode(.allRallies)
        visualModel.useVideoForRallies = true
        visualModel.analyze()
        guard visualModel.calibrationRequest != nil, visualModel.calibrationAction == .cutRallies,
              visualModel.operation == nil else {
            throw StateError("video analysis requests table calibration on its first run")
        }
        visualModel.completeCalibration(table)
        try await waitForIdle(visualModel)
        guard visualModel.includedCount == 2, visualModel.rallies.allSatisfy(\.visualVerified),
              visualModel.scoringTable != nil else {
            throw StateError("visual analysis starts after calibration and selects visually verified silent rallies")
        }
        let clip = visualModel.rallies[0]
        guard clip.end - clip.pointTime >= 1.19, clip.end <= visualModel.rallies[1].start else {
            throw StateError("automatic reaction time stays before the next rally")
        }
        visualModel.select(clip)
        visualModel.confirmBoundaries(for: clip)
        visualModel.markWinner(.left, for: clip)
        let scoreTime = visualModel.scoreboard.award(for: clip)?.time
        visualModel.extendSelectionReaction()
        guard let extended = visualModel.selection, extended.end > clip.end, extended.end - clip.end <= 0.50001,
              extended.isBoundaryConfirmed, extended.pointTime == clip.pointTime,
              extended.defaultScoreTime == clip.defaultScoreTime,
              visualModel.scoreboard.award(for: extended)?.time == scoreTime else {
            throw StateError("the reaction button adds footage while keeping the original point and review")
        }
        visualModel.undoEdit()
        guard visualModel.selection?.end == clip.end else { throw StateError("undo the reaction tail") }
        print("PASS: trim handles, multiple ranges, undo/redo, import steps, and clipping/scoring")
    }

    static func checkSequentialReview(_ source: URL) async throws {
        let model = StudioModel()
        model.requestImport(source)
        try await waitForIdle(model)
        model.openCrop()
        model.openGameSetup()
        model.enterEditor()
        model.setClipMode(.allRallies)
        model.analyze()
        try await waitForIdle(model)
        let originals = model.rallies
        guard originals.count == 4 else { throw StateError("expected four review candidates") }
        let first = originals[0], second = originals[1], third = originals[2], fourth = originals[3]
        model.select(third)
        model.startRallyReview()
        model.confirmBoundaries(for: first)
        model.markWinner(.left, for: first)
        guard model.selection?.id == second.id, model.rallies.first.map(model.reviewStep(for:)) == .complete,
              model.scoreboard.award(for: first)?.winner == .left, model.rallies.first?.lossStage == nil else {
            throw StateError("score review advances without requiring a reason")
        }
        model.undoEdit()
        model.reviewPointReasons = true
        model.select(first)
        model.markWinner(.left, for: first)
        guard model.selection?.id == first.id, model.selection.map(model.reviewStep(for:)) == .lossStage else {
            throw StateError("review starts from the earliest candidate and waits for all three checks")
        }
        model.setLossStage(.third, for: first)
        guard model.selection?.id == second.id, model.position == second.start,
              model.rallies.first.map(model.reviewStep(for:)) == .complete else {
            throw StateError("completing a rally selects and seeks the following candidate")
        }
        model.select(third)
        let gap = AnalysisRange(start: third.end, end: fourth.start)
        guard model.gapForMissingRally == gap else { throw StateError("gap after the selected rally") }
        model.scrubTimeline(to: (gap.start + gap.end) / 2)
        guard model.selection == nil, model.gapForMissingRally == gap else { throw StateError("the playhead can target a gap") }
        model.insertMissingRally()
        guard let inserted = model.selection, inserted.start == gap.start, inserted.end == gap.end,
              model.rallies.map(\.id) == [first.id, second.id, third.id, inserted.id, fourth.id],
              model.reviewStep(for: inserted) == .boundaries, model.scoreboard.award(for: inserted) == nil else {
            throw StateError("inserting a missing rally uses the empty interval and leaves neighbors intact")
        }
        model.confirmBoundaries(for: inserted)
        model.markWinner(.right, for: inserted)
        model.setLossStage(.receive, for: inserted)
        guard model.selection?.id == fourth.id, model.position == fourth.start else {
            throw StateError("inserted rallies participate in chronological auto-advance")
        }
        model.undoEdit()
        guard model.selection?.id == inserted.id, model.position == inserted.start,
              model.selection.map(model.reviewStep(for:)) == .lossStage else {
            throw StateError("undo returns to the rally whose last check was undone")
        }
        model.redoEdit()
        guard model.selection?.id == fourth.id else { throw StateError("redo restores the next selection") }
        model.setNonPoint(fourth, ignored: true)
        guard model.selection?.id == fourth.id, model.nextRallyToReview == nil, model.needsReview(second),
              model.firstRallyToReview?.id == second.id else { throw StateError("auto-advance never wraps past the end") }

        model.autoAdvanceReview = false
        model.select(second)
        model.setNonPoint(second, ignored: true)
        guard model.selection?.id == second.id, model.nextRallyToReview?.id == third.id else {
            throw StateError("auto-advance can be disabled without disabling manual navigation")
        }
    }

    static func checkProjectLifecycle(_ source: URL, in directory: URL) async throws {
        let recovery = directory.appendingPathComponent("auto-recovery.rallyproject")
        let model = StudioModel(recoveryURL: recovery)
        model.requestImport(source)
        try await waitForIdle(model)
        guard model.scoreboard.format == .bestOfThree else { throw StateError("default match is best of three") }
        model.openCrop()
        model.setCrop(model.crop.changingAspect(to: .square, in: model.sourceSize))
        model.openGameSetup()
        model.seek(to: 5)
        model.addGameMark()
        model.setMatchFormat(.bestOfSeven)
        model.enterEditor()
        model.setClipMode(.allRallies)
        model.analyze()
        try await waitForIdle(model)
        model.showReviewGame(5)
        guard let rally = model.selection else { throw StateError("second game rally") }
        let bounds = AnalysisRange(start: rally.start + 0.1, end: rally.end - 0.1)
        model.trimRally(rally.id, to: bounds)
        model.timelineWindow = AnalysisRange(start: 5.2, end: 10.4)
        let cue = bounds.end - 0.35
        model.scrubTimeline(to: cue)
        model.confirmBoundaries(for: rally)
        model.scoreAtPlayhead(.right)
        guard model.selection?.id == rally.id,
              model.scoreboard.award(for: rally)?.time == cue,
              model.scoreboard.score(at: cue - 0.01).right == 0,
              model.scoreboard.score(at: cue + 0.01).right == 1 else {
            throw StateError("playhead scoring updates the selected rally at its cue")
        }
        model.setPlaybackRate(1.5)
        let profile = PlayerProfile(style: "削球", forehand: "反胶", backhand: "长胶", rating: "开球网 1750")
        let match = MatchDetails(platform: "爱聚网", division: "U1799", stage: .knockout, leftEntryRating: "1695", rightEntryRating: "1602")
        model.setPlayerProfiles(left: PlayerProfile(), right: profile, match: match)
        model.setLossStage(.third, for: rally)
        model.autoAdvanceReview = false
        model.reviewPointReasons = true
        model.reactionSeconds = 1.8
        model.useVisualServeDetection = true
        model.toggle(rally.id)
        guard model.exportClips(ids: nil).count == 1,
              model.exportClips(ids: [rally.id]).map(\.id) == [rally.id],
              model.exportClips(ids: [rally.id]).allSatisfy(\.included), model.includedCount == 1 else {
            throw StateError("direct or custom export can pick one unchecked clip without changing the edit")
        }
        let destination = directory.appendingPathComponent("roundtrip.rallyproject")
        try model.saveProject(to: destination)
        let reopened = StudioModel()
        reopened.openProject(destination)
        try await waitForIdle(reopened)
        guard reopened.page == .editor, reopened.reviewGame.id == 5, reopened.projectURL == destination,
              reopened.rallies == model.rallies, reopened.scoreboard == model.scoreboard,
              reopened.crop == model.crop, reopened.selection?.id == rally.id, reopened.selection?.lossStage == .third,
              reopened.selection?.isBoundaryConfirmed == true,
              !reopened.autoAdvanceReview, reopened.reviewPointReasons,
              reopened.playbackRate == 1.5, reopened.reactionSeconds == 1.8, reopened.useVisualServeDetection,
              reopened.scoreboard.rightProfile == profile, reopened.scoreboard.matchDetails == match,
              reopened.timelineWindow == model.timelineWindow, abs(reopened.position - cue) < 0.1 else {
            throw StateError("opening a saved project restores crop, games, clips, scores, selection and timeline")
        }
        model.seek(to: cue + 0.15)
        model.returnToImport()
        model.saveRecovery()
        let nextSession = StudioModel(recoveryURL: recovery)
        nextSession.resumeLastProject()
        try await waitForIdle(nextSession)
        guard nextSession.page == .editor, nextSession.projectURL == destination,
              nextSession.selection?.id == rally.id, abs(nextSession.position - (cue + 0.15)) < 0.1 else {
            throw StateError("the last auto-saved session resumes at the edited time after reopening")
        }
        nextSession.deleteSelection()
        nextSession.analyze()
        try await waitForIdle(nextSession)
        guard nextSession.rallies.count == 1, nextSession.rallies.allSatisfy({ $0.end <= 5 }) else {
            throw StateError("removing an automatic candidate keeps it out when analysis is rerun")
        }
    }

    static func checkGameReview(_ source: URL) async throws {
        let model = StudioModel()
        model.requestImport(source)
        try await waitForIdle(model)
        model.openCrop()
        model.openGameSetup()
        model.seek(to: 5)
        model.addGameMark()
        model.setMatchFormat(.bestOfThree)
        model.enterEditor()
        model.setClipMode(.allRallies)
        model.analyze()
        try await waitForIdle(model)
        let games = model.scoreboard.games
        guard games.count == 2, let first = model.rallies(in: games[0]).first,
              let second = model.rallies(in: games[1]).first, first.end <= 5, second.start >= 5 else {
            throw StateError("analysis divides the recorded games by their marked start")
        }
        model.reviewPointReasons = true
        model.showReviewGame(games[1].id)
        guard model.visibleRallies.map(\.id) == [second.id] else { throw StateError("game-specific clip list") }
        model.confirmBoundaries(for: first)
        model.confirmBoundaries(for: second)
        model.markWinner(.left, for: first)
        model.markWinner(.right, for: second)
        model.select(first)
        guard model.gapForMissingRally == nil else { throw StateError("a game break is not an insertion gap") }
        model.setLossStage(.unclear, for: first)
        guard model.selection?.id == second.id, model.reviewGame.id == games[1].id else {
            throw StateError("sequential review continues into the next game")
        }
        guard model.audit(for: games[0]).confirmed == GamePoints(left: 1),
              model.audit(for: games[1]).confirmed == GamePoints(right: 1) else {
            throw StateError("each game counts confirmed points independently")
        }
        model.setGameExpected(GamePoints(right: 2), for: games[1])
        guard model.exportReviewNotice?.contains("局末比分") == true else {
            throw StateError("a missing point relative to the recorded score is flagged")
        }
        model.setGameExpected(GamePoints(right: 1), for: games[1])
        model.seek(to: second.start)
        model.addManual()
        guard let duplicate = model.selection, duplicate.id != second.id else { throw StateError("manual clip") }
        model.trimRally(duplicate.id, to: AnalysisRange(start: second.start, end: second.end))
        guard model.audit(for: games[1]).duplicates.count == 2 else { throw StateError("repeat is flagged") }
        model.excludeDuplicate(duplicate)
        model.selectAll()
        model.resetModeSelection()
        guard model.selection?.included == false, model.audit(for: games[1]).duplicates.isEmpty else {
            throw StateError("excluded repeat stays excluded after bulk actions")
        }
        model.select(second)
        model.trimRally(second.id, to: AnalysisRange(start: 4.8, end: second.end))
        guard model.audit(for: games[1]).crossingBoundary.map(\.id) == [second.id] else {
            throw StateError("a manual trim crossing the game boundary is flagged")
        }
        model.undoEdit()
        model.deleteSelection()
        guard model.audit(for: games[1]).confirmed == GamePoints(), model.scoreboard.award(for: second) == nil else {
            throw StateError("deleting a scored clip also removes its score")
        }
    }

    static func waitForIdle(_ model: StudioModel) async throws {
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

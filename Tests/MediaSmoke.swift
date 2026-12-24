import AVFoundation
import Foundation
import ImageIO

@main
struct MediaSmoke {
    static func main() async throws {
        try check(AnalysisRange.parseTime("2:39:05.25") == 9_545.25 &&
                  AnalysisRange.parseTime(" 12：34.5 ") == 754.5 && AnalysisRange.parseTime("83.25") == 83.25 &&
                  ["2::30", "1:60", "1:60:00", "1:2.3:04", "-5", "NaN"].allSatisfy { AnalysisRange.parseTime($0) == nil },
                  "precise trimming accepts hours and decimal seconds without treating invalid input as a selection")
        try check(ShareVideo.renderSize(CGSize(width: 3840, height: 2160), aspect: .landscape) == CGSize(width: 1920, height: 1080) &&
                  ShareVideo.renderSize(CGSize(width: 2880, height: 2160), aspect: .fourThree) == CGSize(width: 1440, height: 1080) &&
                  ShareVideo.renderSize(CGSize(width: 720, height: 1280), aspect: .portrait) == CGSize(width: 720, height: 1280),
                  "share resolution fits Full HD without stretching the selected aspect or upscaling")
        if CommandLine.arguments.dropFirst().elementsEqual(["--clip-speed"]) {
            try await checkClipSpeed()
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--gif"]) {
            try await checkGIFSpeed()
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--service"]) {
            try checkServiceRotation()
            try checkServiceCorrections()
            try checkLegacyServiceOrder()
            print("Service checks passed")
            return
        }
        try checkTeamLineups()
        try checkSegmentScoreDisplay()
        try checkScoreLeadTime()
        try checkEdgeBallReasons()
        try checkServiceRotation()
        try checkServiceCorrections()
        try checkLegacyServiceOrder()
        try checkCutReview()
        try checkJoinedCuts()
        try checkGapTrim()
        try checkRallyEvidence()
        try checkCoordinatedMovement()
        try checkSparseExchanges()
        try checkAudioClock()
        try checkPhaseReview()
        try checkReviewedCopy()
        try checkAutoReview()
        try checkFinalExchange()
        try checkPointEvidence()
        try checkForeshortenedTable()
        if CommandLine.arguments.dropFirst().elementsEqual(["--timeline-events"]) {
            try checkHighlightMotionScope()
            try checkTimelineEvents()
            try checkReconstruction()
            print("Timeline event checks passed")
            return
        }
        try checkObliqueTable()
        try checkHighlightMotionScope()
        try checkTimelineEvents()
        try checkReconstruction()
        for format in [MatchFormat.bestOfThree, .bestOfFive, .bestOfSeven] {
            var board = Scoreboard(format: format)
            board.openingScore = MatchScore(left: 4, right: 4, leftGames: format.winsRequired-1, rightGames: format.winsRequired-1)
            board.adjustPoint(for: .right, by: 1, at: 3)
            let clips = [CMTimeRange(start: .zero, duration: CMTime(seconds: 5, preferredTimescale: 600))]
            let cues = board.timeline(for: clips)
            try check(cues.map(\.swapped) == [false, true] && cues.last?.score.right == 5, "deciding game switches ends at five")
            board.firstGameLeftPlayer = .right
            try check(board.timeline(for: clips).map(\.swapped) == [true, false], "opening ends reversed")
            board.openingScore = MatchScore(left: 4, right: 4)
            try check(board.timeline(for: clips).allSatisfy(\.swapped), "early games keep ends at five")
        }
        var service = Scoreboard(format: .bestOfThree)
        service.openingScore = MatchScore(left: 10, right: 10)
        var opener = Rally(start: 0, end: 1, score: 0, impulseCount: 0)
        opener.observedServeSide = .right
        let replay = Rally(start: 2, end: 3, score: 0, impulseCount: 0)
        let nextServe = Rally(start: 4, end: 5, score: 0, impulseCount: 0)
        service.setWinner(.right, for: opener, automatic: false)
        service.setNonPoint(replay, ignored: true)
        let turns = service.serviceTurns(in: [opener, replay, nextServe])
        try check(turns[opener.id]?.player == .right && turns[replay.id]?.player == .left &&
                  turns[nextServe.id]?.player == .left, "deuce rotates after one point and a replay preserves service")
        var celebration = Rally(start: 3, end: 4, score: 0, impulseCount: 2)
        celebration.observedServeSide = .right
        service.setWinner(.left, for: celebration, automatic: false)
        service.setNonPoint(celebration, ignored: true, noServe: true)
        let clipsWithCelebration = [opener, replay, celebration, nextServe]
        let restoredService = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(service))
        let updatedTurns = restoredService.serviceTurns(in: clipsWithCelebration)
        try check(restoredService.isNoServeSegment(celebration) && restoredService.isNonPoint(celebration) &&
                  restoredService.award(for: celebration) == nil && updatedTurns[celebration.id] == nil &&
                  updatedTurns[nextServe.id]?.player == .left, "a marked celebration does not score, show a paddle, or disrupt the service turn")
        let serviceSpans = restoredService.serviceSpans(for: clipsWithCelebration)
        let celebrationRange = CMTimeRange(start: CMTime(seconds: 3, preferredTimescale: 600), duration: CMTime(seconds: 1, preferredTimescale: 600))
        let celebrationScore = restoredService.timeline(for: [celebrationRange], service: serviceSpans)
        try check(celebrationScore.count == 1 && celebrationScore[0].server == nil &&
                  celebrationScore[0].score == MatchScore(left: 10, right: 11), "the exported scoreboard carries the score without showing a server")
        service.setNonPoint(celebration, ignored: true)
        try check(!service.isNoServeSegment(celebration) && service.isNonPoint(celebration), "an unscored clip can be changed back to a replay")
        service.setNonPoint(celebration, ignored: false)
        try check(!service.isNonPoint(celebration), "an unscored clip can be returned to point review")
        try checkRallyTechniqueFilters()
        try check(ReviewStroke.third.scenarios(won: true).contains("对方第四板拉球失误"), "opponent misses a fourth-ball loop")
        try checkBestOfThree()
        try checkLongerSeries()
        try checkMarkedGames()
        try checkRallyGrouping()
        try checkRallyWithReturn()
        try checkLateHitAndLossStage()
        try checkServeActivity()
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        FileHandle.standardError.write(Data("Fixtures: \(directory.path)\n".utf8))
        let silent = directory.appendingPathComponent("silent.mov")
        let audio = directory.appendingPathComponent("audio.wav")
        let source = directory.appendingPathComponent("match.mp4")
        let output = directory.appendingPathComponent("highlights.mp4")
        let pointVideo = directory.appendingPathComponent("point.mov")
        let servesVideo = directory.appendingPathComponent("visual-serves.mov")
        let playersVideo = directory.appendingPathComponent("table-activity.mov")
        let pointAudio = directory.appendingPathComponent("point.wav")
        let pointMatch = directory.appendingPathComponent("point-match.mp4")
        let shortAudio = directory.appendingPathComponent("short.wav")
        let shortMatch = directory.appendingPathComponent("short-match.mp4")
        let portrait = directory.appendingPathComponent("portrait.mov")
        try await makeVideo(silent)
        try await makeVideo(pointVideo, trackable: true)
        try await makeVideo(servesVideo, trackable: true, visualServes: true)
        try await makeVideo(playersVideo, trackable: true, playerMovement: true)
        try await makeVideo(portrait, rotated: true)
        try makeAudio(audio)
        try makeAudio(pointAudio, hits: [0.64, 0.91, 1.20, 1.39])
        try makeAudio(shortAudio, hits: [1.15, 3.0, 3.27, 5.0, 5.42, 5.88, 6.36, 10.2])
        try await mux(video: silent, audio: audio, to: source)
        try await mux(video: pointVideo, audio: pointAudio, to: pointMatch)
        try await mux(video: silent, audio: shortAudio, to: shortMatch)

        let rallies = try await RallyDetector.analyze(source, duration: 12, sensitivity: 0.5) { _ in }
        try check(rallies.count == 2, "expected two detected rallies, got \(rallies.count)")
        try check(rallies[0].start < 1.2 && rallies[0].end > 3.2, "first rally boundary")
        try check(rallies[1].start < 6.1 && rallies[1].end > 8.9, "second rally boundary")
        try check(rallies[1].score > rallies[0].score, "longer rally should rank higher")

        let selected = AnalysisRange(start: 5.85, end: 8.1)
        let scoped = try await RallyDetector.analyze(source, duration: 12, sensitivity: 0.5,
                                                     ranges: [selected]) { _ in }
        try check(scoped.count == 1 && scoped[0].start >= selected.start && scoped[0].end <= selected.end,
                  "a selected interval must exclude other rallies and clamp clip boundaries")
        let first = AnalysisRange(start: 1.0, end: 2.85)
        let multiple = try await RallyDetector.analyze(source, duration: 12, sensitivity: 0.5,
                                                       ranges: [selected, first]) { _ in }
        try check(multiple.count == 2 && multiple[0].start >= first.start &&
                  multiple[0].end <= first.end && multiple[1].start >= selected.start,
                  "disjoint intervals retain source timestamps")
        let quiet = try await RallyDetector.analyze(source, duration: 12, sensitivity: 0.5,
                                                    ranges: [AnalysisRange(start: 4, end: 5.5)]) { _ in }
        try check(quiet.isEmpty, "audio from outside an empty selection must not create candidates")

        let excluded = Rally(start: 4, end: 5, score: 0, impulseCount: 0, included: false)
        let overlap = Rally(start: 2, end: 4, score: 0, impulseCount: 0)
        try await ClipExporter.export(rallies + [excluded, overlap], source: source, to: output) { _ in }
        let result = AVURLAsset(url: output)
        let actual = try await result.load(.duration).seconds
        let expected = max(4, rallies[0].end) - rallies[0].start + rallies[1].duration
        try check(abs(actual - expected) < 0.15, "expected about \(expected) seconds, got \(actual)")
        let audioTracks = try await trackCount(output, type: .audio)
        try check(audioTracks == 1, "export keeps audio")
        let videoTracks = try await trackCount(output, type: .video)
        try check(videoTracks == 1, "export keeps video")

        do {
            _ = try await RallyDetector.analyze(silent, duration: 12, sensitivity: 0.5) { _ in }
            throw TestFailure("expected a missing-audio error")
        } catch MediaError.noAudio {}
        let manual = directory.appendingPathComponent("manual.mp4")
        try await ClipExporter.export([overlap], source: silent, to: manual) { _ in }
        let manualDuration = try await AVURLAsset(url: manual).load(.duration).seconds
        try check(abs(manualDuration - 2) < 0.1, "manual export works on silent video")

        // Verify overwriting an existing export works only after a new file is rendered.
        try await ClipExporter.export([overlap], source: silent, to: output) { _ in }
        let replacementDuration = try await AVURLAsset(url: output).load(.duration).seconds
        try check(abs(replacementDuration - 2) < 0.1, "replacement should contain the new cut")

        let scored = directory.appendingPathComponent("scoreboard.mp4")
        var board = Scoreboard()
        board.enabled = true
        board.leftName = "选手甲"
        board.rightName = "选手乙"
        guard let graphic = ScoreboardRendering.image(left: board.leftName, right: board.rightName, score: MatchScore()),
              let topRow = graphic.cropping(to: CGRect(x: 40, y: 25, width: 1, height: 1)),
              let bottomRow = graphic.cropping(to: CGRect(x: 40, y: 120, width: 1, height: 1)) else {
            throw TestFailure("scoreboard artwork rows")
        }
        let topAlpha = try pixels(topRow)[3]
        let bottomAlpha = try pixels(bottomRow)[3]
        try check(topAlpha == 255 && bottomAlpha == 255, "both name rows have a complete opaque plate")
        board.adjustPoint(for: .left, by: 1, at: 2)
        board.adjustPoint(for: .left, by: 1, at: 5)
        board.adjustPoint(for: .right, by: 1, at: 7.5)
        let cuts = [Rally(start: 0.5, end: 3.5, score: 0, impulseCount: 0),
                    Rally(start: 6, end: 10, score: 0, impulseCount: 0)]
        try await ClipExporter.export(cuts, source: source, to: scored, scoreboard: board) { _ in }
        let scoredAsset = AVURLAsset(url: scored)
        let cues = board.timeline(for: ClipExporter.merged(cuts, within: CMTimeRange(
            start: .zero, duration: CMTime(value: 12, timescale: 1)
        )))
        try check(cues == [
            ScoreCue(time: 0, score: MatchScore()),
            ScoreCue(time: 1.5, score: MatchScore(left: 1, right: 0)),
            ScoreCue(time: 3, score: MatchScore(left: 2, right: 0)),
            ScoreCue(time: 4.5, score: MatchScore(left: 2, right: 1)),
        ], "score changes must move to the right timestamps after cuts")
        var deciding = Scoreboard(format: .bestOfFive, onlyConfirmedPoints: true)
        deciding.enabled = true
        deciding.openingScore = MatchScore(left: 4, right: 3, leftGames: 2, rightGames: 2)
        deciding.rightName = "小八"
        deciding.setWinner(.left, for: cuts[0], automatic: false)
        deciding.setWinner(.right, for: cuts[1], automatic: false)
        deciding.setWinningPlay(.receive, for: cuts[1].id)
        let restored = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(deciding))
        try check(restored.markedPlayer == .right && restored.award(for: cuts[1])?.winningPlay == .receive, "winning marker persists with the player")
        let stripOutput = directory.appendingPathComponent("decider-strip.mp4")
        try await ClipExporter.export(cuts, source: source, to: stripOutput, scoreboard: deciding) { _ in }
        let stripAsset = AVURLAsset(url: stripOutput)
        let preSwitch = try await pixels(stripAsset, at: 1, placement: .topCenter)
        let postSwitch = try await pixels(stripAsset, at: 4, placement: .topCenter)
        try check(zip(preSwitch, postSwitch).filter { abs(Int($0)-Int($1)) > 35 }.count > 12, "deciding point updates the centered exported strip")
        var opening = Scoreboard()
        opening.openingScore = MatchScore(left: 6, right: 4)
        let openingCue = opening.timeline(for: [CMTimeRange(
            start: CMTime(value: 6, timescale: 1), duration: CMTime(value: 1, timescale: 1)
        )]).first
        try check(openingCue?.score == MatchScore(left: 6, right: 4),
                  "a clip cut from mid-match must carry the entered opening score")
        let head = try await pixels(scoredAsset, at: 0.5)
        let afterPoint = try await pixels(scoredAsset, at: 2)
        let afterCut = try await pixels(scoredAsset, at: 3.5)
        let original = try await pixels(AVURLAsset(url: source), at: 1)
        try check(zip(head, original).filter { abs(Int($0) - Int($1)) > 40 }.count > 500,
                  "the final video contains the visible scoreboard")
        try check(zip(head, afterPoint).filter { abs(Int($0) - Int($1)) > 35 }.count > 12,
                  "the exported score changes during a clip")
        try check(zip(afterPoint, afterCut).filter { abs(Int($0) - Int($1)) > 35 }.count > 12,
                  "the exported score follows cuts")
        let untouched = try await pixels(scoredAsset, at: 0.5, placement: .bottomLeft)
        let originalBottom = try await pixels(AVURLAsset(url: source), at: 1, placement: .bottomLeft)
        try check(zip(untouched, originalBottom).filter { abs(Int($0) - Int($1)) > 40 }.count < 30,
                  "default top-right scoreboard leaves the bottom-left corner clear")

        var rallyBoard = Scoreboard()
        rallyBoard.enabled = true
        var firstBall = cuts[0]
        firstBall.visualEnd = 2.8
        let secondBall = cuts[1]
        rallyBoard.setWinner(.left, for: firstBall, automatic: false)
        rallyBoard.setWinner(.right, for: secondBall, automatic: false)
        try check(rallyBoard.award(for: firstBall)?.time == 2.0, "short clip reserves the score lead before manual timing")
        rallyBoard.moveAward(for: firstBall, to: 2.8)
        try check(rallyBoard.score(at: 2.79) == MatchScore() && rallyBoard.score(at: 2.95).left == 1,
                  "the displayed score respects an explicitly marked finish even inside the lead window")
        rallyBoard.moveAward(for: firstBall, to: 3.0)
        try check(rallyBoard.score(at: 2.95) == MatchScore() && rallyBoard.score(at: 3.05).left == 1,
                  "moving the cue changes its display time")
        let rallyOutput = directory.appendingPathComponent("rally-score-timing.mp4")
        try await ClipExporter.export([firstBall, secondBall], source: source, to: rallyOutput, scoreboard: rallyBoard) { _ in }
        let rallyAsset = AVURLAsset(url: rallyOutput)
        let duringFirstBall = try await pixels(rallyAsset, at: 2.1)
        let endOfFirstBall = try await pixels(rallyAsset, at: 2.75)
        let duringSecondBall = try await pixels(rallyAsset, at: 3.6)
        let endOfSecondBall = try await pixels(rallyAsset, at: 6.9)
        try check(zip(duringFirstBall, endOfFirstBall).filter { abs(Int($0) - Int($1)) > 35 }.count > 12,
                  "the first clip shows its own score update before cutting away")
        try check(zip(endOfFirstBall, duringSecondBall).filter { abs(Int($0) - Int($1)) > 35 }.count < 12,
                  "the second rally begins with the result of the previous rally")
        try check(zip(duringSecondBall, endOfSecondBall).filter { abs(Int($0) - Int($1)) > 35 }.count > 12,
                  "the final clip shows its own score update")

        var series = board
        series.format = .bestOfThree
        series.openingScore = MatchScore(left: 10, right: 9)
        let seriesOutput = directory.appendingPathComponent("series-with-score.mp4")
        try await ClipExporter.export(cuts, source: source, to: seriesOutput, scoreboard: series) { _ in }
        let seriesAsset = AVURLAsset(url: seriesOutput)
        let beforeGame = try await pixels(seriesAsset, at: 0.5, format: .bestOfThree, gamesColumnOnly: true)
        let afterGame = try await pixels(seriesAsset, at: 2, format: .bestOfThree, gamesColumnOnly: true)
        try check(zip(beforeGame, afterGame).filter { abs(Int($0) - Int($1)) > 35 }.count > 7,
                  "the exported games column changes when a game is won")

        let portraitOutput = directory.appendingPathComponent("portrait-with-score.mp4")
        try await ClipExporter.export([cuts[0]], source: portrait, to: portraitOutput, scoreboard: board) { _ in }
        let portraitAsset = AVURLAsset(url: portraitOutput)
        let portraitFrame = try await frame(portraitAsset, at: 0.5)
        try check(portraitFrame.height > portraitFrame.width, "scoreboard export preserves portrait orientation")
        let portraitScore = try await pixels(portraitAsset, at: 0.5, placement: .topRight)
        let portraitOriginal = try await pixels(AVURLAsset(url: portrait), at: 1, placement: .topRight)
        try check(zip(portraitScore, portraitOriginal).filter { abs(Int($0) - Int($1)) > 40 }.count > 180,
                  "the default scoreboard is inside the top right of the portrait image")

        let sourceFrame = try await frame(AVURLAsset(url: source), at: 1)
        let sourceRegion = CGRect(x: 48, y: 28, width: 176, height: 96)
        let landscapeCrop = FrameCrop(rect: CGRect(
            x: sourceRegion.minX / CGFloat(sourceFrame.width), y: sourceRegion.minY / CGFloat(sourceFrame.height),
            width: sourceRegion.width / CGFloat(sourceFrame.width), height: sourceRegion.height / CGFloat(sourceFrame.height)
        ), aspect: .free)
        let cropped = directory.appendingPathComponent("cropped.mp4")
        try await ClipExporter.export(cuts, source: source, to: cropped, crop: landscapeCrop) { _ in }
        try verifyCrop(try await frame(AVURLAsset(url: cropped), at: 0.5), matches: sourceFrame, region: sourceRegion)
        let croppedDuration = try await videoDuration(cropped)
        let croppedAudio = try await trackCount(cropped, type: .audio)
        try check(abs(croppedDuration - 7) < 0.1 && croppedAudio == 1, "crop keeps the cut duration and audio")

        let shareCrop = FrameCrop.full.changingAspect(to: .fourThree,
            in: CGSize(width: sourceFrame.width, height: sourceFrame.height))
        let shareOutput = directory.appendingPathComponent("four-three-match-report.mp4")
        try await ClipExporter.export([cuts[0]], source: source, to: shareOutput, scoreboard: board,
                                      crop: shareCrop, analysisCards: [sourceFrame], shareScoreboard: false) { _ in }
        let shareAsset = AVURLAsset(url: shareOutput)
        let sharePlay = try await frame(shareAsset, at: 0.5)
        let shareReport = try await frame(shareAsset, at: cuts[0].duration + 1)
        try check(sharePlay.width * 3 == sharePlay.height * 4 && shareReport.width == sharePlay.width &&
                  shareReport.height == sharePlay.height, "HEVC footage and analysis cards keep the selected 4:3 crop")

        let rotatedSource = try await frame(AVURLAsset(url: portrait), at: 1)
        let rotatedRegion = CGRect(x: 32, y: 48, width: 144, height: 144)
        let portraitCrop = FrameCrop(rect: CGRect(
            x: rotatedRegion.minX / CGFloat(rotatedSource.width), y: rotatedRegion.minY / CGFloat(rotatedSource.height),
            width: rotatedRegion.width / CGFloat(rotatedSource.width), height: rotatedRegion.height / CGFloat(rotatedSource.height)
        ), aspect: .square)
        let croppedPortrait = directory.appendingPathComponent("cropped-portrait.mp4")
        let scoredCrop = directory.appendingPathComponent("cropped-portrait-with-score.mp4")
        try await ClipExporter.export([cuts[0]], source: portrait, to: croppedPortrait, crop: portraitCrop) { _ in }
        try await ClipExporter.export(
            [cuts[0]], source: portrait, to: scoredCrop, scoreboard: board, crop: portraitCrop
        ) { _ in }
        let rotatedCropAsset = AVURLAsset(url: croppedPortrait)
        try verifyCrop(try await frame(rotatedCropAsset, at: 0.5), matches: rotatedSource, region: rotatedRegion)
        let cropCorner = try await pixels(rotatedCropAsset, at: 0.5, placement: .topRight)
        let scoredCropCorner = try await pixels(AVURLAsset(url: scoredCrop), at: 0.5, placement: .topRight)
        try check(zip(cropCorner, scoredCropCorner).filter { abs(Int($0) - Int($1)) > 40 }.count > 160,
                  "scoreboard is placed relative to the cropped portrait frame")
        let table = testTable()
        try await checkPlayerActivity(playersVideo)
        let visualOnly = try await PointDetector.findRallies(
            servesVideo, duration: 12, ranges: [], audio: [], table: table
        ) { _ in }
        try check(visualOnly.count == 2 && visualOnly.allSatisfy { $0.visualVerified && $0.isAutomatic },
                  "detect two toss-to-exit rallies from a video without audio (found \(visualOnly.count))")
        try check((1.80...2.21).contains(visualOnly[0].start) && (3.45...4.05).contains(visualOnly[0].end),
                  "cut before the first toss and after the visible exit")
        let mergedAudio = Rally(start: 1.80, end: 7.35, score: 40, impulseCount: 4,
                                lastImpact: 6.70, detectedImpacts: [2.72, 3.21, 6.12, 6.70])
        let stray = Rally(start: 8, end: 9.6, score: 2, impulseCount: 1, lastImpact: 8.85, detectedImpacts: [8.85])
        let combined = try await PointDetector.findRallies(servesVideo, duration: 12, ranges: [],
                                                          audio: [mergedAudio, stray], table: table) { _ in }
        try check(combined.count == 3 && combined.filter(\.visualVerified).count == 2 && combined.last == stray,
                  "split a merged sound candidate at confirmed visual boundaries and keep uncovered sound")
        let noServe = try await PointDetector.findRallies(pointVideo, duration: 12, ranges: [],
                                                         audio: [], table: table) { _ in }
        try check(noServe.isEmpty, "a crossing and exit without a visible toss do not confirm a full rally")
        let pointRally = Rally(start: 0.7, end: 1.7, score: 0, impulseCount: 0)
        let winner = try await PointDetector.scan(pointVideo, duration: 12, rallies: [pointRally],
                                                   table: table) { _ in }
        try check(winner[pointRally.id] == .left, "the visible unreturned ball from the left must award the left side")
        let unknown = try await PointDetector.scan(silent, duration: 12, rallies: [pointRally],
                                                    table: table) { _ in }
        try check(unknown.isEmpty, "a clip without a clear unreturned white ball must stay unscored")
        let detectedRallies = try await RallyDetector.analyze(pointMatch, duration: 12, sensitivity: 0.5) { _ in }
        let detectedPoints = try await PointDetector.scan(pointMatch, duration: 12, rallies: detectedRallies,
                                                           table: table) { _ in }
        try check(detectedRallies.count == 1 && detectedPoints.values.first == .left,
                  "detect a rally and score the visible winner directly from a raw clip")

        var coverage = try await RallyDetector.analyze(shortMatch, duration: 12, sensitivity: 0.5) { _ in }
        try check(coverage.map(\.impulseCount) == [1, 2, 4, 1], "retain one-hit and two-hit clips")
        try check(coverage.filter(\.isHighlightCandidate).count == 1, "short hits should not fill the highlight shortlist")
        coverage[1].included = false
        let existing = directory.appendingPathComponent("short-match-逐回合", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let marker = existing.appendingPathComponent("existing.txt")
        try Data("preserve".utf8).write(to: marker)
        let exports = try await ClipExporter.exportSeparate(
            coverage.reversed(), source: shortMatch, to: directory, scoreboard: Scoreboard(), crop: landscapeCrop
        ) { _ in }
        try check(exports.lastPathComponent == "short-match-逐回合-2", "never overwrite a previous folder")
        let markerData = try Data(contentsOf: marker)
        try check(markerData == Data("preserve".utf8), "previous export content remains untouched")
        let names = try FileManager.default.contentsOfDirectory(atPath: exports.path).sorted()
        try check(names == ["回合-001.mp4", "回合-002.mp4", "回合-003.mp4"], "only checked clips get separate files")
        for (name, rally) in zip(names, coverage.filter(\.included)) {
            let part = try await VideoInfo.load(exports.appendingPathComponent(name))
            try check(abs(part.duration.seconds - rally.duration) < 0.15, "separate clips keep source order and duration")
            try check(part.geometry.uprightBounds.size == sourceRegion.size, "each separate export applies the crop")
        }
        print("PASS: all rallies, scoreboard rendering, and cropped separate/combined exports")
    }

    static func checkAutoReview() throws {
        let clip = Rally(start: 2, end: 8, score: 0, impulseCount: 0)
        let net = RallyReviewSuggestion(winnerEnd: .right, ending: .init(kind: .net, time: 5.13, hitter: .left),
                                        verifiedNet: true)
        func apply(_ board: inout Scoreboard, _ review: RallyReviewSuggestion, unresolved: Bool = false) -> Bool {
            board.acceptReviewedFinish(clip, review: review, service: nil, unresolvedReturn: unresolved)
        }
        var board = Scoreboard()
        var ambiguous = net
        ambiguous.verifiedNet = nil
        try check(!apply(&board, ambiguous), "ordinary visual suggestions stay pending")
        ambiguous = net
        ambiguous.restart = 6
        try check(!apply(&board, ambiguous) && !apply(&board, net, unresolved: true), "restarts and returns block scoring")
        ambiguous = net
        ambiguous.sourceWinner = .left
        try check(!apply(&board, ambiguous), "conflicting source score stays pending")
        board.firstGameLeftPlayer = .right
        try check(apply(&board, net) && board.award(for: clip)?.winner == .left &&
                  board.award(for: clip)?.time == 5.13, "map ends and score at contact")
        board.moveAward(for: clip, to: 6.543)
        let original = board
        try check(!apply(&board, net) && board == original, "do not retime or duplicate existing marks")
        board.setNonPoint(clip, ignored: true, noServe: true)
        try check(!apply(&board, net) && board.isNoServeSegment(clip), "preserve non-points")
        board = Scoreboard()
        board.adjustPoint(for: .right, by: 1, at: 4)
        try check(!apply(&board, net), "no extra point over a manual scoreboard change")
    }

    @MainActor
    static func checkPointEvidence() throws {
        var clip = Rally(start: 2, end: 8, score: 0, impulseCount: 1, motionEnd: 6)
        let flights = [EndingFlight(start: 4.62, end: 4.9, from: .left),
                       EndingFlight(start: 5.35, end: 5.8, from: .right)]
        let serve = TimelineEvent(time: 4.1, kind: .serve, side: .left)
        let bounce = TimelineEvent(time: 5.76, kind: .bounce, side: .left)
        let exit = TimelineEvent(time: 5.98, kind: .tableExit, side: .left)
        let visual = RallyReviewSuggestion(winnerEnd: .right, ending: .init(kind: .unreturned, time: 6, hitter: .right))
        var review = visual
        try check(review.checkFinalExchange(clip, flights: flights, events: [serve, bounce, exit]) &&
                  review.ending?.strokes == 2, "serve, receive winner, landing and exit")
        for cues in [[serve,bounce], [bounce,exit], [serve,exit],
                     [TimelineEvent(time: 4.1, kind: .serve, side: .right),bounce,exit],
                     [serve,bounce,TimelineEvent(time: 6, kind: .tableExit, side: .right)],
                     [serve,bounce,exit,TimelineEvent(time: 6.2, kind: .serviceLet)],
                     [serve,bounce,exit,TimelineEvent(time: 6.4, kind: .crossing)]] {
            var ambiguous = visual
            try check(!ambiguous.checkFinalExchange(clip, flights: flights, events: cues), "ambiguous short point stays open")
        }
        var late = visual
        try check(!late.checkFinalExchange(clip, flights: [], events: [TimelineEvent(time: 6.7, kind: .crossing)]) &&
                  late.ending == nil, "a later crossing cancels a finish even if the flight list was lost")
        var board = Scoreboard()
        let net = RallyReviewSuggestion(winnerEnd: .right, ending: .init(kind: .net, time: 5.33, hitter: .left,
                                        strokes: 3, server: .left), verifiedNet: true)
        try check(!board.acceptReviewedFinish(clip, review: net, service: nil, unresolvedReturn: false),
                  "do not infer player mapping from strip order")
        try check(net.consistentFinish(in: clip, serving: .left) && !net.consistentFinish(in: clip, serving: .right),
                  "match physical server")
        var invalid = net
        invalid.ending?.strokes = 2
        try check(!invalid.consistentFinish(in: clip, serving: .left), "reject impossible stroke parity")
        invalid = net
        invalid.observedServer = .right
        try check(!invalid.consistentFinish(in: clip, serving: nil), "contradictory server traces")
        clip.motionEnd = 5.27
        board.setWinner(.right, for: clip, automatic: true)
        let stamp = clip.defaultScoreTime
        clip.motionEnd = 6
        board.applyInferred([clip.id: .right], to: [clip])
        board.setWinner(.right, for: clip, automatic: false)
        try check(board.award(for: clip)?.time == stamp && board.isConfirmed(clip), "keep provisional timestamp")
        clip.end = 8.5
        board.updateReviewTime(for: clip)
        try check(board.award(for: clip)?.time == stamp, "extending tail must not retime point")
        board.moveAward(for: clip, to: 5.123)
        board.setWinner(.left, for: clip, automatic: false)
        try check(board.award(for: clip)?.time == 5.123, "changing winner preserves manual time")
        let model = StudioModel(recoveryURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        clip.reviewSuggestion = net
        let turn = Scoreboard.ServiceTurn(player: .left, source: "首发")
        let reason = model.suggestedPointReason(for: clip, winner: .right, turn: turn)
        try check(reason?.stroke == .third && reason?.scenario == ReviewStroke.returnNet && reason?.position == nil &&
                  model.scoreboard.awards.isEmpty, "third shot net error preview is read-only and does not invent position")
        try check(model.suggestedPointReason(for: clip, winner: .left, turn: turn) == nil, "no reason on wrong winner")
        clip.reviewSuggestion?.sourceWinner = .left
        try check(model.suggestedPointReason(for: clip, winner: .right, turn: turn) == nil, "conflicting source blocks reason")
        clip.reviewSuggestion = review
        try check(model.suggestedPointReason(for: clip, winner: .right, turn: turn)?.scenario == ReviewStroke.unansweredLoss,
                  "unanswered second ball maps to the third shot loss")
        clip.reviewSuggestion?.restart = 7
        try check(model.suggestedRallyWinner(clip) == nil, "restart blocks suggestion")
    }

    static func checkFinalExchange() throws {
        var clip = Rally(start: 2, end: 8, score: 0, impulseCount: 0)
        clip.motionEnd = 6
        let flights: [EndingFlight] = [
            .init(start: 3.1, end: 3.5, from: .left), .init(start: 3.9, end: 4.2, from: .right),
            .init(start: 4.62, end: 4.9, from: .left), .init(start: 5.35, end: 5.8, from: .right)
        ]
        let bounce = TimelineEvent(time: 5.76, kind: .bounce, side: .left)
        let visual = RallyReviewSuggestion(winnerEnd: .right, ending: .init(kind: .unreturned, time: 6, hitter: .right))
        var review = visual
        let verified = review.checkFinalExchange(clip, flights: flights, events: [bounce])
        try check(verified && review.ending?.server == .left && review.ending?.strokes == 4,
                  "a continuous alternating track corroborates the receiving-side bounce")
        var board = Scoreboard()
        func score(_ side: MatchSide) -> Bool {
            board.acceptReviewedFinish(clip, review: review, service: .init(player: side, source: "首发"),
                                       unresolvedReturn: false, verifiedExchange: verified)
        }
        try check(!score(.left), "unmapped court ends require confirmation")
        board.firstGameLeftPlayer = .right
        try check(!score(.left) && score(.right) && board.award(for: clip)?.winner == .left,
                  "server must match the mapped first flight")
        board.moveAward(for: clip, to: 6.33)
        let prior = board
        try check(!score(.right) && board == prior, "repeated passes protect the edited timestamp")
        review = visual
        let wrongSide = TimelineEvent(time: 5.76, kind: .bounce, side: .right)
        try check(!review.checkFinalExchange(clip, flights: flights, events: [wrongSide]),
                  "do not score from a landing on the hitting side")
        for events in [[TimelineEvent(time: 6.5, kind: .crossing)],
                       [TimelineEvent(time: 6.5, kind: .bounce), TimelineEvent(time: 6.6, kind: .tableExit)]] {
            review = visual
            try check(!review.checkFinalExchange(clip, flights: flights, events: [bounce] + events) &&
                      review.winnerEnd == nil && review.ending == nil, "later play cancels a premature finish")
        }
        review = visual
        try check(!review.checkFinalExchange(clip, flights: [flights[0], flights[3]], events: [bounce]) &&
                  review.winnerEnd == nil, "separate exchanges must not be joined")
        review = visual
        try check(!review.checkFinalExchange(clip, flights: Array(flights.prefix(2)), events: [bounce]) &&
                  review.winnerEnd == nil, "an isolated retrieval is not a finish")
    }

    static func checkReviewedCopy() throws {
        var original = Rally(start: 9, end: 15, score: 0, impulseCount: 0)
        var reviewed = original
        reviewed.serverOverride = .right
        reviewed.boundariesConfirmed = true
        var board = Scoreboard(), copy = Scoreboard()
        copy.setWinner(.left, for: reviewed, automatic: true)
        board.fillReviewedPoint(for: &original, from: reviewed, board: copy)
        try check(original.serverOverride == .right && board.awards.isEmpty && !original.isBoundaryConfirmed,
                  "pending score transfers only an explicit server")
        copy.setWinner(.right, for: reviewed, automatic: false)
        copy.moveAward(for: reviewed, to: 12.345)
        var trimmed = original
        trimmed.end -= 0.5
        board.fillReviewedPoint(for: &trimmed, from: reviewed, board: copy)
        try check(board.awards.isEmpty, "do not transfer scores onto different cuts")
        board.fillReviewedPoint(for: &original, from: reviewed, board: copy)
        try check(board.award(for: original)?.time == 12.345 && original.isBoundaryConfirmed,
                  "transfer a confirmed point at the reviewed instant")
        let before = board
        reviewed.serverOverride = .left
        copy.setWinner(.left, for: reviewed, automatic: false)
        board.fillReviewedPoint(for: &original, from: reviewed, board: copy)
        try check(board == before && original.serverOverride == .right, "never overwrite explicit decisions")
        var idle = Rally(start: 16, end: 18, score: 0, impulseCount: 0)
        let idleCopy = idle
        copy.setNonPoint(idleCopy, ignored: true, noServe: true)
        board.fillReviewedPoint(for: &idle, from: idleCopy, board: copy)
        try check(board.isNoServeSegment(idle) && board.isNonPoint(idle) && idle == idleCopy,
                  "a verified break has no server or point and retains its cut")
    }

    static func checkServiceRotation() throws {
        var board = Scoreboard(format: .bestOfFive)
        board.games = [GameMark(start: 0, openingServer: .left), GameMark(start: 20), GameMark(start: 40)]
        var clips = (0..<7).map { index in
            Rally(start: Double(index * 2), end: Double(index * 2 + 1), score: 0, impulseCount: 0)
        }
        func servers() -> [MatchSide?] {
            let turns = board.serviceTurns(in: clips)
            return clips.map { turns[$0.id]?.player }
        }
        try check(servers() == [.left, .left, .right, .right, .left, .left, .right],
                  "pending points rotate in pairs without writing scores")
        try check(board.awards.isEmpty && board.games[1].openingServer == nil &&
                  board.opener(for: board.games[1]) == .right && board.opener(for: board.games[2]) == .left,
                  "same match alternates openers without storing guesses")
        board.markServiceLet(clips[0])
        board.setNonPoint(clips[2], ignored: true, noServe: true)
        board.setWinner(.right, for: clips[1], automatic: false)
        board.moveAward(for: clips[1], to: 2.5)
        let before = board.awards
        try check(servers() == [.left, .left, nil, .left, .right, .right, .left], "replay and non-serving clips do not consume turns")
        clips[4].serverOverride = .left
        clips[6].serveReceiveNote = ServeReceiveNote(server: .right)
        try check(servers()[6] == .right, "preserve explicit serve notes")
        clips[6].serveReceiveNote = nil
        clips[4].serverOverride = nil
        clips[3].excludedAsDuplicate = true
        try check(servers()[3] == nil && servers()[5] == .right, "duplicates never take a turn")
        clips[3].excludedAsDuplicate = false
        board.games[1].serviceRule = .eachPoint
        clips[4].serverOverride = .left
        try check(servers()[4] == .left && servers()[5] == .left && servers()[6] == .right && board.awards == before,
                  "legacy manual corrections restart pairs without moving a score")
        let second = clips.prefix(3).map { Rally(start: $0.start + 20, end: $0.end + 20, score: 0, impulseCount: 0) }
        let decoded = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        try check(decoded.serviceSpans(for: second).map(\.player) == [.right, .left, .right] && decoded.awards == before,
                  "export uses saved game-specific rules")
        board.matchKind = .team
        board.games[0].lineup = GameLineup(left: [0], right: [0])
        board.games[1].lineup = GameLineup(left: [1,2], right: [1,2])
        try check(board.opener(for: board.games[1]) == nil, "new team pairing starts afresh")
        board = Scoreboard(format: .bestOfThree)
        board.games[0].openingServer = .right
        board.openingScore = MatchScore(left: 10, right: 10)
        try check(Array(servers().prefix(4)) == [.right, .left, .right, .left], "deuce changes server every point")
        board.format = .raceTo60
        board.raceService = .everyFive
        try check(servers()[3] == .right && servers()[5] == .left, "honor existing race setting")
        board.games[0].serviceRule = .manual
        try check(servers()[0] == .right && servers()[1] == nil && servers()[4] == .left, "manual mode retains corrections")
    }

    static func checkAudioClock() throws {
        for rate in [16_000, 44_100, 48_000] {
            let count = rate / 10
            var input = [Int16](repeating: 0, count: count)
            input[count / 2] = 30_000
            input[71] = -13_200
            func convert(packetSize: Int) -> [Float] {
                var converter = RallyDetector.AnalysisPCM(rate: Double(rate))
                var result: [Float] = []
                for start in stride(from: 0, to: count, by: packetSize) {
                    let block = input[start..<min(start + packetSize, count)]
                    converter.read(block, at: start, through: count) { result.append($0) }
                }
                converter.read([], at: count, through: count, final: true) { result.append($0) }
                return result
            }
            let all = convert(packetSize: count)
            try check(all.count == 1600 && all.firstIndex(of: all.max()!) == 800 &&
                      all == convert(packetSize: 71) && all == convert(packetSize: 1024),
                      "analysis time and amplitude cannot depend on decoder packet boundaries")
        }
        var converter = RallyDetector.AnalysisPCM(rate: 16_000)
        var values: [Float] = []
        converter.read([9, 1, 2], at: -1, through: 6) { values.append($0) }
        converter.read([2, 3], at: 1, through: 6) { values.append($0) }
        converter.read([6, 7], at: 5, through: 6, final: true) { values.append($0) }
        try check(values.map { $0 * 32_768 } == [1, 2, 3, 0, 0, 6],
                  "preroll, duplicate samples, gaps and trailing audio keep source time")
    }

    static func checkPhaseReview() throws {
        let scope = AnalysisRange(start: 0, end: 30)
        func candidate(_ start: Double, _ end: Double) -> Rally {
            Rally(start: start, end: end, score: 0, impulseCount: 0, motionEnd: end - 0.5,
                  reconstruction: .init(existence: "", start: "", end: "", outcome: "", transitions: [],
                                        first: start + 1, last: end - 0.5, requiresReview: true))
        }
        let paths = [EndingFlight(start: 7.1, end: 7.4, from: .left),
                     EndingFlight(start: 7.6, end: 7.9, from: .right),
                     EndingFlight(start: 8.1, end: 8.4, from: .left)]
        let events = [TimelineEvent(time: 2, kind: .toss), .init(time: 3, kind: .pause),
                      .init(time: 6.5, kind: .toss), .init(time: 7, kind: .strike),
                      .init(time: 7.5, kind: .strike), .init(time: 8.05, kind: .strike),
                      .init(time: 8.5, kind: .tableExit), .init(time: 9, kind: .pause)]
        func refine(_ cuts: [Rally], extra: [TimelineEvent] = [], blocked: [AnalysisRange] = []) -> [Rally] {
            GameAudit.consolidate(cuts, scopes: [scope], events: events + extra, flights: paths,
                                  blocked: blocked, coordinated: [.init(start: 6.7, end: 8.6)])
        }
        var weak = candidate(1, 8)
        weak.softAudioRecovery = true
        weak.motionEnd = nil
        weak.impulseCount = 2
        weak.detectedImpacts = [3.5, 5.8]
        weak.lastImpact = 5.8
        weak.reconstruction?.last = 6
        let weakEvents = [TimelineEvent(time: 3.5, kind: .strike), .init(time: 5.8, kind: .softImpact),
                          .init(time: 7.24, kind: .crossing), .init(time: 7.5, kind: .toss)]
        func late(_ cuts: [Rally], fences: [AnalysisRange] = []) -> [Rally] {
            RallyPhaseReview.refine(cuts, scopes: [scope], observations: weakEvents, paths: [paths[0]],
                                    blocked: fences, movement: [])
        }
        let corrected = late([weak])
        try check(corrected.count == 1 && corrected[0].start > 5 && corrected[0].end > 9 &&
                  corrected[0].reconstruction?.requiresReview == true && corrected[0].isBoundaryConfirmed == false,
                  "a weak lead-in ending just after a crossing stays a candidate with a visible tail")
        let fence = AnalysisRange(start: 8.3, end: 10)
        try check(late([weak], fences: [fence]) == [weak], "never extend past a reviewed gap")
        weak.boundariesConfirmed = true
        try check(late([weak]) == [weak], "never move a reviewed late crossing")
        var firstPart = candidate(4.3, 7.5), secondPart = candidate(7.5, 10.2)
        firstPart.reconstruction?.hasExchange = true
        firstPart.reconstruction?.last = 7.45
        secondPart.reconstruction?.hasExchange = true
        secondPart.reconstruction?.first = 7.55
        func netSplit(_ extra: [TimelineEvent] = [], blocked: [AnalysisRange] = []) -> [Rally] {
            let around = [TimelineEvent(time: 7.3, kind: .net, side: .left),
                          .init(time: 7.45, kind: .bounce, side: .left),
                          .init(time: 7.62, kind: .crossing, side: .right)]
            return GameAudit.consolidate([firstPart, secondPart], scopes: [scope], events: around + extra,
                                         flights: paths, blocked: blocked)
        }
        try check(netSplit().first?.reconstruction?.joinedAt == 7.5,
                  "a landing and a tracked return disprove a suspected net stop")
        for reset in [TimelineEvent.Kind.serve, .serviceLet, .pause, .toss, .tableExit] {
            try check(netSplit([.init(time: 7.51, kind: reset)]).count == 2,
                      "a reset or terminal cue must keep two separate points")
        }
        try check(netSplit(blocked: [.init(start: 7.2, end: 7.7)]).count == 2, "protected seam")
        secondPart.end = 15
        let afterNet = [TimelineEvent(time: 7.3, kind: .net, side: .left),
                        .init(time: 7.45, kind: .bounce, side: .left),
                        .init(time: 7.62, kind: .crossing, side: .right), .init(time: 8.5, kind: .strike)]
        let joinedTail = GameAudit.consolidate([firstPart, secondPart], scopes: [scope], events: afterNet,
                                              flights: paths, blocked: [], coordinated: [.init(start: 6, end: 8.6)])
        try check(joinedTail.count == 1 && joinedTail[0].start == firstPart.start &&
                  joinedTail[0].end > 8.5 && joinedTail[0].end < 10, "joining preserves the tail review")
        // 3.5 s tail exercises the audio-specific guard below the general 3.6 s cutoff.
        var audio = candidate(5.6, 11.9)
        audio.motionEnd = nil
        audio.detectedImpacts = [6.9, 11.2]
        audio.lastImpact = 11.2
        audio.impulseCount = 2
        func early(_ extra: [TimelineEvent]) -> [Rally] {
            let cues = [TimelineEvent(time: 4.9, kind: .toss), .init(time: 7.2, kind: .strike)]
            return GameAudit.consolidate([audio], scopes: [scope], events: cues + extra, flights: paths,
                                         blocked: [], coordinated: [.init(start: 4.8, end: 8.3)])
        }
        try check((early([]).first?.start ?? 6) < 4.9 && (early([]).first?.end ?? 13) < 10,
                  "keep the toss and discard isolated sound after the exchange")
        try check((early([.init(time: 10.4, kind: .strike)]).first?.end ?? 13) < 10 &&
                  early([.init(time: 10.4, kind: .impact)]).first?.end == audio.end,
                  "a stray swing alone does not outweigh a completed exchange, preserve a later impact")
        try check(early([.init(time: 5.2, kind: .pause)]).first?.start == audio.start,
                  "a previous toss separated by a pause cannot extend an audio cut")
        var fragment = candidate(4.6, 6.5)
        fragment.softAudioRecovery = true
        let around = [EndingFlight(start: 2, end: 2.3, from: .left)] + paths
        let visualOnly = [TimelineEvent(time: 5, kind: .toss), .init(time: 7, kind: .strike),
                          .init(time: 7.2, kind: .crossing), .init(time: 8.2, kind: .crossing),
                          .init(time: 8.65, kind: .bounce, side: .right)]
        func overlapping(_ tracks: [EndingFlight], _ blocked: [AnalysisRange] = []) -> [Rally] {
            GameAudit.consolidate([fragment], scopes: [scope], events: visualOnly, flights: tracks,
                                  blocked: blocked, coordinated: [.init(start: 6.7, end: 8.6)])
        }
        let found = overlapping(around)
        try check(found.count == 1 && found[0].id != fragment.id && found[0].end > 8.6,
                  "rejected weak audio does not veto a new three-shot exchange")
        try check(overlapping(Array(around.prefix(2))).isEmpty && overlapping(around, [fence]).isEmpty,
                  "no resurrection of a handoff or a protected gap")
        let long = candidate(1, 14)
        let trimmed = refine([long])
        try check(trimmed.count == 1 && trimmed[0].start > 4 && trimmed[0].start < 6.5 &&
                  trimmed[0].end >= 8.5 && trimmed[0].end < 11,
                  "second pass keeps the toss and last return, removing pickup before and after play")
        var reviewedTail = long
        reviewedTail.reconstruction?.endingReview = [.init(time: 8.5, title: "已查末板", detail: "")]
        let revised = refine([reviewedTail])
        try check(revised.count == 1 && revised[0].start > 4 && revised[0].start < 6.5 &&
                  revised[0].end == reviewedTail.end && revised[0].pointTime == reviewedTail.pointTime,
                  "a verified out point must not lock the unreviewed lead-in")
        let short = candidate(7, 8)
        let restored = refine([short])
        try check(restored.count == 1 && restored[0].start < 6.5 && restored[0].end >= 8.4,
                  "repair an early cut on the returning flight")
        let guarded = refine([short], blocked: [.init(start: 6.3, end: 6.8), .init(start: 8.1, end: 10)])
        try check(guarded.count == 1 && guarded[0].start >= 6.8 && guarded[0].end <= 8.1,
                  "the second pass cannot enter a protected edit")
        var saved = long
        saved.boundariesConfirmed = true
        try check(refine([saved]) == [saved] && refine([long], blocked: [scope]) == [long],
                  "second pass does not modify confirmed or protected cuts")
        let head = candidate(6, 7.5)
        let tail = candidate(7.5, 9)
        let projected = TimelineEvent(time: 7.4, kind: .tableExit)
        let bridge = [TimelineEvent(time: 7.55, kind: .strike), .init(time: 8.05, kind: .strike), projected]
        func split(_ markers: [TimelineEvent]) -> [Rally] {
            GameAudit.consolidate([head, tail], scopes: [scope], events: markers, flights: paths, blocked: [])
        }
        try check(split(bridge).count == 1 && split(bridge + [.init(time: 7.5, kind: .serve)]).count == 2 &&
                  split(bridge + [.init(time: 7.5, kind: .serviceLet)]).count == 2,
                  "a rapid return disproves a projected exit, but never join across a new serve or let")
        let fault = candidate(19, 21)
        let serve = [TimelineEvent(time: 19.4, kind: .serve), .init(time: 19.8, kind: .net)]
        let withFault = refine([fault], extra: serve)
        try check(withFault.count == 2 && withFault.first!.end < fault.start && withFault.last == fault,
                  "recover the early exchange and keep a separate serve fault without a return")
    }

    static func checkSparseExchanges() throws {
        let scope = AnalysisRange(start: 0, end: 30)
        let activity = [AnalysisRange(start: 3, end: 4.5), AnalysisRange(start: 26, end: 27)]
        let paths = [EndingFlight(start: 3.1, end: 3.4, from: .left),
                     EndingFlight(start: 3.6, end: 3.9, from: .right),
                     EndingFlight(start: 26, end: 26.4, from: .left)]
        let events = [TimelineEvent(time: 3.5, kind: .strike), TimelineEvent(time: 3.9, kind: .crossing),
                      TimelineEvent(time: 26.2, kind: .strike), TimelineEvent(time: 26.5, kind: .tableExit)]
        func recover(_ blocked: [AnalysisRange] = [], extra: [TimelineEvent] = []) -> [Rally] {
            GameAudit.consolidate([], scopes: [scope], events: events + extra, flights: paths,
                                  blocked: blocked, coordinated: activity)
        }
        let found = recover()
        try check(found.count == 2 && found[0].start < 3 && found[1].end > 27 &&
                  found.allSatisfy { !$0.included && $0.reconstruction?.requiresReview == true },
                  "recover the opening return and final table exit even without prior cuts or four calibration points")
        try check(recover([.init(start: 3, end: 3.8)], extra: [.init(time: 26.1, kind: .serviceLet)]).isEmpty,
                  "do not recreate a dismissed gap or a let")
        try check(GameAudit.consolidate([], scopes: [scope], events: events, flights: [paths[0]],
                                        blocked: [], coordinated: activity).isEmpty,
                  "a single pass and movement without a terminal event are insufficient")

        let inside = [AnalysisRange(start: 2.4, end: 4.6)]
        let sound = [TimelineEvent(time: 3.35, kind: .impact), TimelineEvent(time: 4, kind: .softImpact)]
        func reach(_ markers: [TimelineEvent], in scopes: [AnalysisRange] = [AnalysisRange(start: 0, end: 30)]) -> [Rally] {
            GameAudit.consolidate([], scopes: scopes, events: markers, flights: [paths[0]], blocked: [], reaches: inside)
        }
        let returns = [TimelineEvent(time: 3, kind: .crossing), TimelineEvent(time: 3.6, kind: .crossing),
                       TimelineEvent(time: 3.55, kind: .strike)]
        try check(reach(sound).count == 1 && reach(returns).count == 1 && reach([sound[0]]).isEmpty &&
                  reach(Array(returns.prefix(2))).isEmpty, "require a second witness for a player leaning in")
        try check(reach(sound, in: [.init(start: 0, end: 3), .init(start: 3, end: 30)]).isEmpty,
                  "a motion interval may not straddle games")

        let fragment = EndingFlight(start: 3.2, end: 3.45, from: .right)
        let interrupted = GameAudit.consolidate([], scopes: [scope], events: events,
            flights: [paths[0], fragment, paths[1]], blocked: [], coordinated: activity)
        try check(interrupted.count == 1 && interrupted[0].reconstruction?.hasExchange == true,
                  "a short overlapping track must not hide an independent return")

        var tracks: [EndingFlight] = []
        var bouts: [AnalysisRange] = []
        for t in [1.0, 6, 11, 16] {
            tracks += [.init(start: t, end: t + 0.3, from: .left), .init(start: t + 0.5, end: t + 0.8, from: .right)]
            bouts.append(.init(start: t, end: t + 1))
        }
        var point = Rally(start: 22, end: 26, score: 0, impulseCount: 0, motionEnd: 25,
            reconstruction: .init(existence: "", start: "", end: "", outcome: "", transitions: [],
                                  first: 23, last: 25, requiresReview: true))
        let conflict = [TimelineEvent(time: 23, kind: .crossing, side: .right),
                        TimelineEvent(time: 23.02, kind: .crossing, side: .left),
                        TimelineEvent(time: 24, kind: .crossing, side: .right)]
        func filter(_ signals: [TimelineEvent]) -> [Rally] {
            GameAudit.consolidate([point], scopes: [scope], events: signals, flights: tracks,
                                  blocked: [], coordinated: bouts, reaches: inside)
        }
        try check(filter([conflict[0], conflict[2]]) == [point] && filter(conflict).isEmpty,
                  "lack of movement alone cannot invalidate a short point")
        point.timingEdited = true
        try check(filter(conflict) == [point], "keep the manually trimmed point even with conflicting detections")
    }

    static func checkCoordinatedMovement() throws {
        let frames = (0..<24).map { PlayerMotion(time: Double($0) / 12, near: 0.12, far: 0.1) }
        let oneSide = frames.map { PlayerMotion(time: $0.time, near: $0.near, far: 0) }
        try check(PlayerMotion.coordinated(frames).count == 1 &&
                  PlayerMotion.coordinated(oneSide).isEmpty &&
                  PlayerMotion.coordinated(Array(frames.prefix(5))).isEmpty,
                  "one player walking and brief flashes cannot corroborate a point")
        let scope = AnalysisRange(start: 0, end: 45)
        var motion: [AnalysisRange] = []
        var cuts: [Rally] = []
        var paths: [EndingFlight] = []
        for t in [0.0, 10, 20, 30] {
            motion.append(.init(start: t + 1, end: t + 3))
            paths.append(.init(start: t + 1, end: t + 1.3, from: .left))
            paths.append(.init(start: t + 1.5, end: t + 1.8, from: .right))
            cuts.append(Rally(start: t, end: t + 4, score: 0, impulseCount: 2, motionEnd: t + 3))
        }
        var tail = Rally(start: 34.5, end: 37, score: 0, impulseCount: 2, motionEnd: 36,
            reconstruction: .init(existence: "", start: "", end: "", outcome: "", transitions: [],
                                  first: 35, last: 36))
        let impact = TimelineEvent(time: 35, kind: .impact)
        func scan(_ extra: [TimelineEvent] = [], blocked: [AnalysisRange] = []) -> [Rally] {
            GameAudit.consolidate(cuts + [tail], scopes: [scope], events: [impact] + extra,
                                  flights: paths, blocked: blocked, coordinated: motion)
        }
        try check(scan() == cuts, "a second audio fragment after the rally has no supporting movement")
        try check(scan([.init(time: 35.3, kind: .net)]).last == tail &&
                  scan(blocked: [.init(start: 34.9, end: 35.1)]).last == tail,
                  "a short net fault or retained event protects the clip")
        tail.timingEdited = true
        try check(scan().last == tail, "manual timing survives the motion audit")
        tail.timingEdited = false
        let soundTail = tail
        tail.impulseCount = 0
        paths.append(.init(start: 35, end: 35.3, from: .left))
        motion.append(.init(start: 35, end: 36))
        try check(scan([.init(time: 35, kind: .activity), .init(time: 35.4, kind: .bounce)]).last == tail,
                  "a silent short point with synchronized movement and a landing survives")
        paths.removeLast()
        motion.removeLast()
        tail = soundTail
        let saved = motion.removeLast()
        try check(scan().last == tail, "do not suppress candidates on a poorly observed table")
        motion.append(saved)
        motion.append(.init(start: 6, end: 7.5))
        paths += [.init(start: 6, end: 6.3, from: .right), .init(start: 6.6, end: 6.9, from: .left),
                  .init(start: 7.1, end: 7.4, from: .right)]
        let toss = TimelineEvent(time: 5.7, kind: .toss)
        let found = scan([toss])
        try check(found.count == 5 && found[1].reconstruction?.requiresReview == true &&
                  !found[1].included && found[1].start >= 4 && found[1].end <= 10 &&
                  scan() == cuts && scan([toss], blocked: [.init(start: 6, end: 7)]) == cuts,
                  "missing exchange needs a toss and stays out of reviewed gaps and automatic exports")
    }

    static func checkRallyEvidence() throws {
        let crossing = TimelineEvent(time: 6.2, kind: .crossing, side: .right)
        let out = TimelineEvent(time: 5.9, kind: .long, side: .right)
        let exchange = RallyDecision(time: 6.2, title: "", detail: "", sources: [crossing.id])
        let ending = RallyDecision(time: 5.9, title: "", detail: "", sources: [out.id, crossing.id])
        let a = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: 4, last: 5.9, decisions: [ending], qualification: exchange,
            proposedRange: .init(start: 2.75, end: 6), hasExchange: true)
        let b = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: 6.2, last: 12, qualification: exchange, hasExchange: true)
        let head = Rally(start: 0, end: 6, score: 0, impulseCount: 0, motionEnd: 5.9, reconstruction: a)
        let tail = Rally(start: 6, end: 13, score: 0, impulseCount: 0, motionEnd: 12, reconstruction: b)
        let paths = [EndingFlight(start: 4.9, end: 5.2, from: .left), EndingFlight(start: 5.4, end: 5.7, from: .right),
                     EndingFlight(start: 6.25, end: 6.55, from: .right), EndingFlight(start: 6.7, end: 7, from: .left)]
        func checkCuts(_ cuts: [Rally], _ events: [TimelineEvent], _ flights: [EndingFlight],
                       blocked: [AnalysisRange] = []) -> [Rally] {
            GameAudit.consolidate(cuts, scopes: [.init(start: 0, end: 20)], events: events, flights: flights, blocked: blocked)
        }
        let continued = [out, crossing, TimelineEvent(time: 6.8, kind: .crossing, side: .left)]
        let merged = checkCuts([head, tail], continued, paths)
        try check(merged.count == 1 && merged.first?.start == 2.75 && merged.first?.pointTime == tail.pointTime &&
                  merged.first?.reconstruction?.joinedAt == 6, "discard unsupported lead and rejoin an uninterrupted exchange after a false long")
        for kind in [TimelineEvent.Kind.serve, .pause, .net, .tableExit, .serviceLet] {
            try check(checkCuts([head, tail], continued + [.init(time: 6.05, kind: kind)], paths).count == 2,
                      "independent end or serve evidence prevents rejoining")
        }
        try check(checkCuts([head, tail], continued, Array(paths.dropLast())).count == 2 &&
                  checkCuts([head, tail], continued, paths, blocked: [.init(start: 1, end: 2)]).first == head,
                  "require a tracked return and respect protected cuts")
        let audio = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [], first: 6, last: 8)
        let late = Rally(start: 6, end: 9, score: 0, impulseCount: 2, softAudioRecovery: true, reconstruction: audio)
        let lead = TimelineEvent(time: 5.5, kind: .crossing, side: .right)
        let leadPaths = [EndingFlight(start: 5.1, end: 5.6, from: .right)] + Array(paths.suffix(2))
        let cues = [lead, crossing, TimelineEvent(time: 6.65, kind: .bounce)]
        let restored = checkCuts([late], cues, leadPaths)
        try check((restored.first?.start ?? 6) < 5.1 && restored.first?.end == late.end &&
                  checkCuts([late], cues, leadPaths, blocked: [.init(start: 5.7, end: 5.8)]) == [late] &&
                  checkCuts([late], cues + [.init(time: 5.8, kind: .pause)], leadPaths) == [late],
                  "recover a tracked service before weak audio without crossing a pause or a protected interval")
        var short = tail
        short.end = 8
        short.motionEnd = 6.5
        short.reconstruction?.last = 6.5
        let markers = [crossing, TimelineEvent(time: 6.5, kind: .crossing, side: .left)]
        let distant = Array(paths.prefix(2))
        try check(checkCuts([short], markers, distant).isEmpty &&
                  !checkCuts([short], markers + [.init(time: 6.4, kind: .net)], distant).isEmpty &&
                  !checkCuts([short], markers, paths).isEmpty, "unsupported direction flips alone do not make a point")
        let toss = TimelineEvent(time: 6.1, kind: .toss, side: .right)
        short.reconstruction?.qualification = .init(time: 6.2, title: "", detail: "", sources: [toss.id, crossing.id])
        short.reconstruction?.hasExchange = false
        short.reconstruction?.requiresReview = true
        var next = tail
        next.start = 8
        next.reconstruction = .init(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: 9, last: 12, hasExchange: true)
        let pass = [toss, crossing]
        try check(checkCuts([short, next], pass, distant) == [next] &&
                  checkCuts([short, next], pass + [.init(time: 6.4, kind: .bounce)], distant).count == 2 &&
                  checkCuts([short, next], pass + [.init(time: 6.4, kind: .impact)], distant).count == 2,
                  "distinguish a handoff before the next exchange from a real short serve")
        let bounded = checkCuts([head, short, next], pass, distant)
        var saved = head
        saved.boundariesConfirmed = true
        try check(bounded.first?.reconstruction?.reactionEndLimit == short.start &&
                  checkCuts([saved, short, next], pass, distant).first == saved,
                  "removed handoff limits reaction padding without rewriting a confirmed cut")
        short.end = 7.25
        try check(checkCuts([short, next], pass, distant) == [next] &&
                  checkCuts([short], pass, distant) == [short], "evaluate gap from evidence independent of reaction padding")
        let serve = TimelineEvent(time: 5.3, kind: .serve, side: .right)
        short.start = 5
        short.reconstruction?.qualification = .init(time: 6.2, title: "", detail: "", sources: [serve.id, crossing.id])
        let slow = [EndingFlight(start: 5.9, end: 6.6, from: .right)]
        try check(checkCuts([short, next], [serve, crossing], slow) == [next] &&
                  checkCuts([short, next], [serve, crossing, .init(time: 6, kind: .softImpact)], slow).count == 2 &&
                  checkCuts([short, next], [serve, crossing, .init(time: 6.4, kind: .net)], slow).count == 2,
                  "silent slow handoff, audible serve, and net serve remain distinguishable")
        short.reconstruction?.hasExchange = true
        short.reconstruction?.qualification = .init(time: 6.5, title: "", detail: "", sources: markers.map(\.id))
        let flip = markers + [TimelineEvent(time: 6.25, kind: .bounce)]
        try check(checkCuts([short, next], flip, slow) == [next] &&
                  checkCuts([short, next], flip + [.init(time: 6.85, kind: .bounce)], slow).count == 2,
                  "a second landing protects short exchanges even without a return track")
        let afterExit = markers + [TimelineEvent(time: 6.0, kind: .tableExit)]
        try check(checkCuts([short, next], afterExit, Array(distant.prefix(1))) == [next] &&
                  checkCuts([short, next], afterExit, paths).count == 2,
                  "direction markers after an exit require a new flight")
        try check(checkCuts([head, late], [.init(time: 7, kind: .softImpact)], distant).count == 1 &&
                  checkCuts([head, late], [.init(time: 7, kind: .impact)], distant).count == 2,
                  "weak trailing sound alone cannot open a fresh rally")
    }

    static func checkGapTrim() throws {
        let gap = AnalysisRange(start: 100, end: 120)
        let full = RallyTrimLimits(original: gap, available: gap)
        let first = full.dragging(start: true, translation: 50, width: 200, trackDuration: gap.duration)
        let trim = RallyTrimLimits(original: first, available: gap)
        let second = trim.dragging(start: false, translation: -40, width: 200, trackDuration: gap.duration)
        try check(second == AnalysisRange(start: 105, end: 116),
                  "both handles use the full gap scale after the first trim")
        let short = RallyTrimLimits(original: second, available: gap)
        try check(short.dragging(start: true, translation: -300, width: 200, trackDuration: gap.duration).start == gap.start &&
                  short.dragging(start: false, translation: 300, width: 200, trackDuration: gap.duration).end == gap.end,
                  "gap selection cannot extend into either neighbor")
        try check(short.dragging(start: true, translation: 300, width: 200, trackDuration: gap.duration).duration >= Rally.minimumLength - 1e-9,
                  "crossing handles keeps a playable selection")
    }

    static func checkJoinedCuts() throws {
        let scope = AnalysisRange(start: 0, end: 20)
        let pass = TimelineEvent(time: 5.4, kind: .crossing, side: .right)
        let motion = TimelineEvent(time: 3.3, kind: .strike, side: .left)
        let paths = [EndingFlight(start: 1, end: 1.4, from: .left),
                     EndingFlight(start: 5.2, end: 5.65, from: .right),
                     EndingFlight(start: 6, end: 6.4, from: .left)]
        let left = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [], first: 3.2, last: 4.6)
        let right = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: pass.time, last: 6.5, qualification: .init(time: pass.time, title: "", detail: "", sources: [pass.id]), hasExchange: true)
        var a = Rally(start: 3.2, end: 5, score: 0, impulseCount: 1, lastImpact: 4.4, detectedImpacts: [4.4], reconstruction: left)
        var b = Rally(start: 5, end: 7, score: 0, impulseCount: 0, motionEnd: 6.5, reconstruction: right)
        func run(_ events: [TimelineEvent] = [], blocked: [AnalysisRange] = [], ranges: [AnalysisRange]? = nil) -> [Rally] {
            GameAudit.consolidate([a,b], scopes: ranges ?? [scope], events: [pass,motion] + events, flights: paths, blocked: blocked)
        }
        let joined = run()
        try check(joined.count == 1 && joined.first?.start == a.start && joined.first?.end == b.end &&
                  joined.first?.pointTime == b.pointTime && joined.first?.reconstruction?.joinedAt == 5 &&
                  joined.first?.reconstruction?.requiresReview == true, "isolated prefix rejoins a return with a reviewable seam")
        try check(run([TimelineEvent(time: 5.1, kind: .serve)]).count == 2 &&
                  run(blocked: [.init(start: 4.5, end: 4.6)]).count == 2 &&
                  run(ranges: [.init(start: 0, end: 5), .init(start: 5, end: 20)]).count == 2,
                  "new serve, manual retain, or game boundary blocks joining")
        a.boundariesConfirmed = true
        try check(run().first == a && run().count == 2, "confirmed cut never joins")
        let walk = Rally(start: 3, end: 4, score: 0, impulseCount: 0, softAudioRecovery: true, motionEnd: 3.8, reconstruction: left)
        func walked(_ extra: [TimelineEvent]) -> [Rally] {
            GameAudit.consolidate([walk], scopes: [scope], events: [motion] + extra, flights: paths, blocked: [])
        }
        try check(walked([]).isEmpty && walked([TimelineEvent(time: 3.6, kind: .net)]) == [walk],
                  "motion alone drops out, a net event remains eligible")
        b.start = 9
        b.end = 12
        b.boundariesConfirmed = true
        func passOnly(_ extra: [TimelineEvent], retained: Set<TimelineEvent.Key> = []) -> Bool {
            PointDetector.isUncorroboratedPass(pass, between: a, and: b, events: [pass] + extra,
                                               flights: [paths[1]], retained: retained)
        }
        try check(passOnly([]) && !passOnly([], retained: [pass.id]) &&
                  !passOnly([TimelineEvent(time: 6.2, kind: .crossing, side: .left)]) &&
                  !passOnly([TimelineEvent(time: 5.1, kind: .softImpact)]),
                  "a single pass between confirmed points needs independent evidence")
        try check(passOnly([TimelineEvent(time: 8.1, kind: .crossing, side: .left),
                            TimelineEvent(time: 7.4, kind: .softImpact)]),
                  "distant crossing and unrelated noise do not support a pass")
        b.boundariesConfirmed = nil
        try check(!passOnly([]), "keep searching unreviewed gaps")
    }

    static func checkCutReview() throws {
        let scope = AnalysisRange(start: 0, end: 66)
        let rejected = [AnalysisRange(start: 3, end: 18), AnalysisRange(start: 19, end: 36),
                        AnalysisRange(start: 35, end: 62)]
        try check(GameAudit.uncheckedParts(of: scope, excluding: rejected, minimum: 4).isEmpty,
                  "deleted warm-up clips must not create a new minute-long opening warning")
        let partial = GameAudit.uncheckedParts(of: scope, excluding: [rejected[2], rejected[0]], minimum: 4)
        try check(partial == [AnalysisRange(start: 18, end: 35)],
                  "review only the remaining gap, keeping possible missed points visible")
        var first = Rally(start: 3, end: 7, score: 0, impulseCount: 2)
        let next = Rally(start: 7.05, end: 11, score: 0, impulseCount: 3)
        var board = Scoreboard()
        try check(GameAudit.canGroup(first, next, board: board), "neighboring candidates can be inspected together")
        board.setWinner(.right, for: next, automatic: false)
        try check(!GameAudit.canGroup(first, next, board: board), "never merge a scored neighbor in one click")
        first.timingEdited = true
        try check(!GameAudit.canGroup(first, next, board: Scoreboard()), "protect trimmed clips")
        let flights = [EndingFlight(start: 4, end: 4.4, from: .left),
                       EndingFlight(start: 4.65, end: 5, from: .right)]
        try check(GameAudit.hasReturn(in: first, flights: flights), "two connected flights support a return")
        try check(!GameAudit.hasReturn(in: first, flights: [flights[0], .init(start: 6, end: 6.4, from: .right)]),
                  "a late ball transfer must not corroborate a return")
    }

    static func checkLegacyServiceOrder() throws {
        var board = Scoreboard(format: .raceTo60)
        board.games = [GameMark(start: 0, openingServer: .right), GameMark(start: 20)]
        board.games[0].serviceRule = .everyTwo
        var clips = (0..<9).map { Rally(start: Double($0 * 2), end: Double($0 * 2 + 1), score: 0, impulseCount: 0) }
        board.setWinner(.right, for: clips[0], automatic: false)
        board.moveAward(for: clips[0], to: 0.63)
        let before = board
        func servers() -> [MatchSide?] { board.serviceSpans(for: clips).map(\.player) }
        let expected: [MatchSide?] = [.right, .left, .left, .right, .right, .left, .left, .right, .right]
        clips[1].serverOverride = .left
        try check(servers() == expected, "old projects with a correction on #2 must not show three identical servers")
        clips[3].serverOverride = .right
        try check(servers() == expected, "corrections without offset on #2 and #4 restart the rotation")
        clips[5].serveReceiveNote = ServeReceiveNote(server: .right, spin: .back)
        clips[5].serviceRunRevision = 1
        clips[7].serverOverride = .left
        clips[3].serviceRunRevision = 2
        let recovered = try JSONDecoder().decode([Rally].self, from: JSONEncoder().encode(clips))
        let turns = board.serviceTurns(in: recovered)
        try check(recovered.map { turns[$0.id]?.player } == expected && servers() == expected &&
                  turns[clips[5].id]?.supersedesEarlierEdit == true && recovered[5].serveReceiveNote?.spin == .back,
                  "a new edit on #4 must supersede old notes and overrides without losing their annotations")
        clips[6].serverOverride = .right
        clips[6].serviceRunRevision = 3
        try check(servers() == [.right,.left,.left,.right,.right,.left,.right,.right,.left] && board == before,
                  "another deliberate edit restarts the rotation from that point only")
        board.games[0].serviceRule = .eachPoint
        try check(servers() == [.right,.left,.right,.right,.left,.right,.right,.left,.right],
                  "one-serve mode uses the same precedence")
    }

    static func checkServiceCorrections() throws {
        var board = Scoreboard(format: .bestOfThree)
        board.games = [GameMark(start: 0, openingServer: .left), GameMark(start: 20)]
        var clips = (0..<8).map { Rally(start: Double($0 * 2), end: Double($0 * 2 + 1), score: 0, impulseCount: 0) }
        board.setWinner(.right, for: clips[0], automatic: false)
        board.moveAward(for: clips[0], to: 0.35)
        let awards = board.awards
        func order() -> [MatchSide?] { board.serviceSpans(for: clips).map(\.player) }
        func numbers() -> [Int?] {
            let turns = board.serviceTurns(in: clips)
            return clips.map { turns[$0.id]?.numberInRun }
        }
        try check(numbers() == [1,2,1,2,1,2,1,2], "pending rallies retain the full service order")
        clips[1].serverOverride = .right
        clips[1].serviceRunOffset = 0
        try check(order() == [.left, .right, .right, .left, .left, .right, .right, .left],
                  "restart two-serve rotation at a manual correction on an even-numbered point")
        try check(numbers() == [1,1,2,1,2,1,2,1], "correction starts a fresh pair")
        clips[1].serviceRunOffset = 1
        try check(numbers() == [1,2,1,2,1,2,1,2], "last serve correction preserves offset")
        try check(order() == [.left, .right, .left, .left, .right, .right, .left, .left],
                  "a correction marked as the second serve gives the next point to the opponent")
        clips[1].serviceRunOffset = 0
        clips[4].serveReceiveNote = ServeReceiveNote(server: .right)
        clips[4].serviceRunOffset = 0
        clips[5].observedServeSide = .left
        let turns = board.serviceTurns(in: clips)
        try check(turns[clips[4].id]?.conflictsWithOpeningOrder == false &&
                  turns[clips[5].id]?.conflictsWithOpeningOrder == true &&
                  order() == [.left, .right, .right, .left, .right, .right, .left, .left],
                  "later manual anchors take precedence, uncertain observations never restart rotation")
        clips[5].observedServeSide = nil
        board.games[0].serviceRule = .eachPoint
        try check(order() == [.left, .right, .left, .right, .right, .left, .right, .left],
                  "changing to one serve recalculates all intervals")
        try check(numbers().allSatisfy { $0 == 1 }, "single serve rules")
        board.markServiceLet(clips[4])
        clips[6].excludedAsDuplicate = true
        try check(order() == [.left, .right, .left, .right, .right, .right, nil, .left],
                  "a let keeps the server and a duplicate consumes no serve")
        board.games[0].serviceRule = .everyTwo
        try check(numbers() == [1,1,2,1,1,1,nil,2], "lets and duplicates consume no serve")
        board.games[0].serviceRule = .eachPoint
        let decoded = try JSONDecoder().decode([Rally].self, from: JSONEncoder().encode(clips))
        let later = Rally(start: 21, end: 22, score: 0, impulseCount: 0)
        try check(board.serviceSpans(for: decoded + [later]).map(\.player) == order() + [.right] && board.awards == awards,
                  "saved corrections and exports respect game boundaries without retiming points")
        board.games[0].openingServer = nil
        try check(order()[0] == nil && order()[2] == .left, "a midgame anchor only projects forward without an opener")
        board.games[0].serviceRule = .manual
        try check(numbers().allSatisfy { $0 == nil }, "manual mode should not invent a serve number")
        try check(order()[1] == .right && order()[2] == nil, "manual mode has no automatic continuation")
        board.games[0].serviceRule = .everyTwo
        board.openingScore = MatchScore(left: 9, right: 9)
        try check(Array(order().prefix(4)) == [nil, .right, .right, .left],
                  "a pending point at 9-10 cannot establish deuce")
        board.setWinner(.left, for: clips[1], automatic: false)
        try check(numbers()[2] == 1 && numbers()[3] == 1, "confirmed deuce uses one serve per turn")
        try check(Array(order().prefix(4)) == [nil, .right, .left, .right],
                  "confirmed deuce switches to single serves after a correction")

        board = Scoreboard(format: .singleGame)
        board.matchKind = .team
        board.games[0].openingServer = .right
        clips = (0..<26).map { Rally(start: Double($0 * 2), end: Double($0 * 2 + 1), score: 0, impulseCount: 0) }
        for i in 0..<22 where i != 10 {
            board.setWinner(i < 8 ? .left : .right, for: clips[i], automatic: false)
        }
        clips[21].serverOverride = .left
        clips[21].serviceRunRevision = 1
        let unchanged = board
        let turnsAfterPending = board.serviceTurns(in: clips)
        let expected: [MatchSide?] = [.left, .left, .right, .right, .left]
        try check(Array(order().suffix(5)) == expected &&
                  clips.suffix(5).map { turnsAfterPending[$0.id]?.player } == expected && board == unchanged,
                  "pending clip before 8-13 must not force single serves in the list or export")
        board.games[0].serviceRule = .eachPoint
        try check(Array(order().suffix(5)) == [.left, .right, .left, .right, .left],
                  "explicit one-serve setting still alternates")
    }

    static func checkEdgeBallReasons() throws {
        for won in [true, false] {
            let net = won ? "擦网得分" : "对方擦网得分"
            let edge = won ? "擦边得分" : "对方擦边得分"
            for stroke in [ReviewStroke.receive, .third, .fourth, .later] {
                let menu = stroke.selectableScenarios(won: won)
                try check(menu.suffix(3).elementsEqual([net, edge, "只记拍次"]),
                          "edge ball follows net cord on both sides")
            }
            let serve = ReviewStroke.serve.selectableScenarios(won: won)
            try check(serve.contains(edge) && !serve.contains(net), "a service let remains separate")
            var board = Scoreboard()
            board.showsPointReasons = true
            let clip = Rally(start: 2, end: 8, score: 0, impulseCount: 0, boundariesConfirmed: true)
            let winner: MatchSide = won ? .left : .right
            board.setWinner(winner, for: clip, automatic: false)
            board.moveAward(for: clip, to: 6.125)
            let reason = StrokeReview(stroke: .third, scenario: edge, position: .backhand)
            board.setStrokeReview(reason, for: clip.id, player: .left)
            let saved = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
            let award = saved.award(for: clip)
            try check(award?.time == 6.125 && award?.winner == winner && award?.strokeReviews?["left"] == reason,
                      "save an edge ball without changing the point or time")
            let range = CMTimeRange(start: CMTime(seconds: 2, preferredTimescale: 600),
                                    duration: CMTime(seconds: 6, preferredTimescale: 600))
            let preview = saved.pointReasonCues().first
            let output = saved.pointReasonCues(for: [range]).first
            try check(preview?.title.hasSuffix(edge + " · 反手位") == true &&
                      output?.title == preview?.title && output?.start == 4.125,
                      "preview and export keep the same edge ball label and timing")
            let report = MatchAnalysis(board: saved, rallies: [clip], games: saved.games)
            let recorded = won ? report.players[.left]?.wins : report.players[.left]?.losses
            try check(recorded?[.init(stage: .third, scene: edge)] == 1 &&
                      recorded?[.init(stage: .third, scene: net)] == nil,
                      "analysis separates edge balls from net cords")
        }
    }

    static func checkScoreLeadTime() throws {
        var board = Scoreboard()
        var clip = Rally(start: 2, end: 8, score: 0, impulseCount: 0)
        try check(abs(clip.defaultScoreTime - 6.5) < 0.001, "manual clips leave time to see the score")
        clip.motionEnd = 8.8
        board.setWinner(.left, for: clip, automatic: false)
        try check(board.score(at: 6.49).left == 0 && board.score(at: 6.51).left == 1,
                  "late motion evidence cannot push the default score into the last frames")
        let range = CMTimeRange(start: CMTime(value: 2, timescale: 1), duration: CMTime(value: 6, timescale: 1))
        try check(abs((board.timeline(for: [range]).last?.time ?? 0) - 4.5) < 0.001, "export matches preview")
        clip.motionEnd = 6.2
        try check(abs(clip.defaultScoreTime - 6.26) < 0.001, "preserve reliable earlier finishes")
        clip.end = 7.6
        board.moveAward(for: clip, to: 7.48)
        board.updateReviewTime(for: clip)
        try check(board.award(for: clip)?.time == 7.48, "preserve hand-adjusted points")
        let short = Rally(start: 3, end: 3.4, score: 0, impulseCount: 1, lastImpact: 3.38)
        try check(abs(short.defaultScoreTime - 3.2) < 0.001, "short clips reserve at most half for the new lead")
    }

    static func checkSegmentScoreDisplay() throws {
        func range(_ start: Int, _ end: Int) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: Int64(start), timescale: 1),
                        end: CMTime(value: Int64(end), timescale: 1))
        }
        for format in [MatchFormat.raceTo60, .raceTo100] {
            var board = Scoreboard(format: format, onlyConfirmedPoints: true)
            board.openingScore = MatchScore(left: 2, right: 10)
            board.games = [GameMark(start: 0), GameMark(start: 5), GameMark(start: 10)]
            board.adjustPoint(for: .right, by: 1, at: 2)
            board.adjustPoint(for: .left, by: 1, at: 6)
            board.adjustPoint(for: .right, by: 1, at: 8)
            let zero = MatchScore(), first = MatchScore(right: 1), second = MatchScore(left: 1)
            let tie = MatchScore(left: 1, right: 1)
            try check(board.score(at: 2) == MatchScore(left: 2, right: 11) &&
                      board.displayScore(at: 2) == first && board.displayScore(at: 5) == zero &&
                      board.displayScore(at: 6) == second && board.displayScore(at: 10) == zero,
                      "preview starts at zero in each race segment and retains underlying totals")
            let spanning = board.timeline(for: [range(1, 11)])
            try check(spanning.map(\.time) == [0, 1, 4, 5, 7, 9] &&
                      spanning.map(\.score) == [zero, first, zero, second, tie, zero] &&
                      spanning.map(\.segmentStart) == [0, 0, 5, 5, 5, 10],
                      "export resets at source boundaries even when the same players stay on")
            let reordered = board.timeline(for: [range(7, 9), range(3, 4), range(10, 12)])
            try check(reordered.map(\.score) == [second, tie, first, zero] &&
                      reordered.map(\.time) == [0, 1, 2, 3] && board.displayCues.map(\.score) == [first, second, tie],
                      "mid-segment and reordered exports keep earlier points only from the same segment")
            board.games[0].expected = GamePoints(left: 21, right: 25)
            board.games[2].resumePoints = GamePoints(left: 35, right: 39)
            board.adjustPoint(for: .right, by: 1, at: 10)
            try check(board.displayScore(at: 8) == tie && board.score(at: 8) == MatchScore(left: 22, right: 26) &&
                      board.displayScore(at: 10) == first && board.score(at: 10) == MatchScore(left: 35, right: 40),
                      "a score at the boundary belongs to the new segment after applying the recorded opening")
        }
    }

    static func checkTeamLineups() throws {
        var board = Scoreboard(format: .raceTo60)
        board.matchKind = .team
        board.leftName = "蓝队"
        board.rightName = "黄队"
        board.roster = MatchRoster(left: ["甲", "乙", "丙"], right: ["丁", "戊", "己"])
        let singles = GameLineup(left: [1], right: [2])
        let doubles = GameLineup(left: [2, 0], right: [1, 2])
        board.games = [GameMark(start: 0, lineup: singles), GameMark(start: 5, lineup: doubles), GameMark(start: 10)]
        board.openingScore = MatchScore(left: 12, right: 8)
        func clip(_ start: Int, _ seconds: Int) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: Int64(start), timescale: 1),
                        duration: CMTime(value: Int64(seconds), timescale: 1))
        }
        let cues = board.timeline(for: [clip(2, 10)])
        try check(cues.map(\.time) == [0, 3, 8] && cues.allSatisfy { $0.score == MatchScore() } &&
                  board.score(at: 11) == board.openingScore,
                  "lineup changes display segment points without resetting the underlying race score")
        let reordered = board.timeline(for: [clip(6, 2), clip(1, 2), clip(11, 1)])
        try check(reordered.map(\.lineup) == [doubles, singles, nil] && reordered.map(\.time) == [0, 2, 4],
                  "each exported clip resolves players from its source position")
        try check(board.matchup(in: board.games[0]) == "单打 · 乙 对 己" &&
                  board.matchup(in: board.games[1]) == "双打 · 甲 / 丙 对 戊 / 己" &&
                  board.matchup(in: board.games[2]) == nil, "show the selected players only in their own segment")
        for (scope, left, right, heading) in [
            (Optional(0.0), "乙", "己", "单打选手"),
            (5.0, "甲 / 丙", "戊 / 己", "双打组合"),
            (10.0, "蓝队", "黄队", "队伍"),
            (nil, "蓝队", "黄队", "队伍")
        ] {
            let report = MatchAnalysis(board: board, rallies: [], games: board.games, game: scope)
            try check(report.result.name(.left, board: board) == left &&
                      report.result.name(.right, board: board) == right &&
                      report.result.participantTitle(board: board) == heading,
                      "analysis follows the selected lineup and falls back to the team when unassigned")
        }
        let restored = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        try check(restored.lineup(at: 5) == doubles && restored.lineup(at: 10) == nil &&
                  restored.lineupName(.left, lineup: nil) == "蓝队", "lineups and unassigned team names survive saving")
        board.matchKind = .doubles
        try check(board.timeline(for: [clip(0, 15)]).map(\.lineup) == [nil], "ignore team lineups outside team mode")
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message) }
    }

    static func checkAudioEndings() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 10)
        let sound = E(time: 2, kind: .impact)
        let pass = E(time: 2.35, kind: .crossing, side: .left, status: .uncertain)
        let first = EndingFlight(start: 2.25, end: 2.48, from: .left)
        let back = EndingFlight(start: 3.1, end: 3.35, from: .right)
        let final = EndingFlight(start: 4.25, end: 4.45, from: .right)
        let flights = [first, back, final]
        let audio = Rally(start: 1, end: 3, score: 1, impulseCount: 1, lastImpact: 2, detectedImpacts: [2])
        func cut(_ events: [E], _ tracks: [EndingFlight], fixed: [Rally] = []) throws -> Rally {
            let result = RallyReconstruction.evaluate(events, scopes: [scope], gap: 1.7)
            guard let clip = result.reconcile([audio], scopes: [scope], protected: fixed, flights: tracks).first
            else { throw TestFailure("expected an audio fallback") }
            return clip
        }
        let extended = try cut([sound, pass], flights)
        try check(abs(extended.pointTime - 4.90) < 0.001 && extended.start == audio.start &&
                  extended.reconstruction?.endingReview?.count == 5 && extended.reconstruction?.requiresReview == true,
                  "follow connected short tracks beyond the last sound, with a reviewable end estimate")
        try check(extended.visualEnd == nil && extended.lastImpact == audio.lastImpact &&
                  extended.reconstruction?.outcome == "待判分", "short tracks cannot certify a score or invent impacts")
        var padded = extended
        padded.extendForReaction(to: padded.pointTime + 1.2)
        try check(abs(padded.end - 6.1) < 0.001 && padded.endWithoutReaction == extended.pointTime,
                  "the configured reaction tail starts after the new estimate and is applied once")
        let lone = try cut([sound, pass], [first, final])
        try check(lone.end == audio.end, "an uncertain crossing and disconnected movement cannot extend the cut")
        var excluded = pass
        excluded.status = .excluded
        let ignored = try cut([sound, excluded], flights)
        try check(ignored.end == audio.end, "excluded anchor cannot extend an audio cut")
        let next = Rally(start: 3.9, end: 6, score: 1, impulseCount: 1)
        let bounded = try cut([sound, pass], flights, fixed: [next])
        try check(bounded.end < next.start && bounded.pointTime < 4, "never borrow tracks across a protected neighbour")
        let restart = [E(time: 2.6, kind: .pause), E(time: 3.6, kind: .activity)]
        let stopped = try cut([sound, pass] + restart, flights)
        try check(stopped.end == audio.end, "do not connect a weak pass across a reset")
        let late = E(time: 3.01, kind: .crossing, side: .left)
        let lateTrack = EndingFlight(start: 2.9, end: 3.26, from: .left)
        let received = try cut([sound, late, E(time: 3.46, kind: .pause), E(time: 4.8, kind: .activity)], [lateTrack])
        try check(received.pointTime > 3.46 && received.pointTime < 4,
                  "allow the receiver to finish after a late observed pass even when nearby motion briefly drops")
        let newServe = E(time: 3.95, kind: .serve, side: .right)
        let afterServe = E(time: 4.4, kind: .crossing, side: .right)
        let separated = try cut([sound, pass, newServe, afterServe], flights)
        try check(separated.pointTime < newServe.time && separated.reconstruction?.nextService == newServe.time,
                  "a new service bounds both the evidence and reaction padding")
        let restored = try JSONDecoder().decode(Rally.self, from: JSONEncoder().encode(extended))
        try check(restored.reconstruction?.endingReview == extended.reconstruction?.endingReview &&
                  restored.reconstruction?.originalAudioPoint == audio.pointTime &&
                  restored.reconstruction?.originalAudioEnd == audio.endWithoutReaction,
                  "persist the original audio boundary and the evidence for its revision")
        let unchanged = try cut([sound, late], [])
        try check(unchanged.end == audio.end, "without a matching flight preserve the previous cut")
    }

    static func checkRallyContinuationAndTail() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 20)
        let rightPass = E(time: 3.73, kind: .crossing, side: .right)
        let leftHit = E(time: 4.43, kind: .strike, side: .left)
        let quiet = E(time: 4.46, kind: .pause)
        let leftPass = E(time: 4.58, kind: .crossing, side: .left, status: .uncertain)
        let toss = E(time: 4.83, kind: .toss, side: .right)
        let reply = E(time: 5.02, kind: .crossing, side: .right)
        let start = E(time: 2.3, kind: .toss, side: .left)
        let first = E(time: 2.9, kind: .crossing, side: .left)
        let sound = E(time: 4.1, kind: .impact)
        let end = E(time: 5.9, kind: .tableExit)
        let events = [start, first, rightPass, sound, leftHit, quiet, leftPass, toss, reply, end]
        let result = RallyReconstruction.evaluate(events, scopes: [scope], gap: 1.7)
        try check(result.proposals.count == 1 &&
                  result.events.contains { $0.id == toss.id && $0.status == .uncertain &&
                      $0.sources == [leftHit.id, leftPass.id, reply.id] },
                  "a momentary pause does not turn a well-supported return into a new serve")
        try check(!result.events.contains { $0.kind == .serve && $0.sources.contains(toss.id) },
                  "do not infer a new service from a rejected split")
        let confirmed = RallyReconstruction.evaluate(events, scopes: [scope], gap: 1.7, decisions: [toss.id: .retain])
        try check(confirmed.proposals.count == 2, "manual confirmation can still declare a fresh service")

        let a = E(time: 10.5, kind: .crossing, side: .right)
        let b = E(time: 11.2, kind: .crossing, side: .left)
        let stop = E(time: 12.35, kind: .pause)
        let hits = [10.6, 11.44, 12.05, 13.3, 14.25, 15.4]
        let peaks = hits.map { E(time: $0, kind: .impact) }
        let legacy = Rally(start: 9.1, end: 16.4, score: 1, impulseCount: hits.count,
                           lastImpact: hits.last, detectedImpacts: hits)
        let evidence = RallyReconstruction.evaluate([a, b, stop] + peaks, scopes: [scope], gap: 1.7)
        guard let trimmed = evidence.reconcile([legacy], scopes: [scope], protected: []).first else {
            throw TestFailure("missing exchange")
        }
        try check(trimmed.end < 13 && trimmed.pointTime < 13 && trimmed.start == legacy.start &&
                  trimmed.detectedImpacts == Array(hits.prefix(3)) &&
                  trimmed.reconstruction?.endingReview?.first?.sources.contains(stop.id) == true,
                  "activity and a verified exchange limit the later audio overhang")
        let nextActivity = E(time: 13.1, kind: .activity)
        let active = RallyReconstruction.evaluate([a, b, stop, nextActivity] + peaks, scopes: [scope], gap: 1.7)
        try check(active.reconcile([legacy], scopes: [scope], protected: []).first?.end == legacy.end,
                  "when players resume before the old cut ends, keep the later video available for review")
        var manual = legacy
        manual.timingEdited = true
        try check(evidence.reconcile([legacy], scopes: [scope], protected: [manual]).isEmpty,
                  "a manually protected range remains outside automatic adjustment")
    }

    static func checkIsolatedImpact() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 20)
        let peak = E(time: 12.22, kind: .impact)
        let motion = [E(time: 11.77, kind: .strike, side: .left),
                      E(time: 12.67, kind: .toss, side: .right), E(time: 12.73, kind: .pause)]
        let audio = Rally(start: 11.07, end: 13.22, score: 1, impulseCount: 1,
                          lastImpact: peak.time, detectedImpacts: [peak.time])
        let result = RallyReconstruction.evaluate(motion + [peak], scopes: [scope], gap: 1.7)
        var isolated: [E.Key] = []
        let cuts = result.reconcile([audio], scopes: [scope], protected: []) { isolated.append($0) }
        try check(cuts.isEmpty && isolated == [peak.id] && result.events.contains { $0.id == peak.id },
                  "a single sound with no credible ball cue stays on the timeline without generating a point")
        let weakPeak = E(time: 12.52, kind: .softImpact)
        let crossing = E(time: 12.35, kind: .crossing, side: .left, status: .uncertain)
        for support in [weakPeak, crossing] {
            let supported = RallyReconstruction.evaluate([peak, support], scopes: [scope], gap: 1.7)
            try check(supported.reconcile([audio], scopes: [scope], protected: []).count == 1,
                      "an independent sound or crossing keeps a short point available for review")
        }
        let track = EndingFlight(start: 12.20, end: 12.45, from: .left)
        try check(result.reconcile([audio], scopes: [scope], protected: [], flights: [track]).count == 1,
                  "a short net-area track is enough to retain the audio candidate for review")
        var decisions: [E.Key] = []
        _ = result.reconcile([audio], scopes: [scope], protected: [audio]) { decisions.append($0) }
        try check(decisions.isEmpty, "do not suppress a protected point")
    }

    static func checkHighlightMotionScope() throws {
        let duration = 13_042.047
        let scope = AnalysisRange(start: 6_132.853, end: 6_919.505)
        let first = PointDetector.highlightMotionBlock(at: scope.start, in: scope, duration: duration)
        let last = PointDetector.highlightMotionBlock(at: 6_912, in: scope, duration: duration)
        try check(first.read.start == scope.start && last.read.end == scope.end && last.end == scope.end,
                  "limit a short selection inside a long source to its requested endpoints")
        try check(first.cacheName != first.fullCacheName && last.cacheName != last.fullCacheName,
                  "partial results cannot overwrite a reusable full block")
        let interior = PointDetector.highlightMotionBlock(at: 6_240, in: scope, duration: duration)
        try check(interior.cacheName == interior.fullCacheName && interior.cacheName == "130.json",
                  "preserve cached full blocks entirely enclosed by the selection")

        let left = AnalysisRange(start: 10, end: 14)
        let right = AnalysisRange(start: 19, end: 24)
        let a = PointDetector.highlightMotionBlock(at: left.start, in: left, duration: duration)
        let b = PointDetector.highlightMotionBlock(at: right.start, in: right, duration: duration)
        try check(a.read == left && b.read == right && a.fullCacheName == b.fullCacheName && a.cacheName != b.cacheName,
                  "disjoint selections inside one video block must not read or cache the gap between them")
    }

    static func checkReconstruction() throws {
        try checkAudioEndings()
        try checkIsolatedImpact()
        try checkRallyContinuationAndTail()
        try checkRecheckedServiceStart()
        try checkTransferBetweenPoints()
        try checkExchangeWithMissingFlight()
        try checkObservedPlayReview()
        try checkTrackedReceive()
        try checkPoseBasedRallyRecheck()
        try checkObstructedAudioFallback()
        try checkAlternatingFlightRecovery()
        try checkActivityRecovery()
        try checkExchangeEnds()
        try checkShortExchangeRecovery()
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 20)
        let incoming = E(time: 3, kind: .crossing, side: .right)
        let bounce = E(time: 3.1, kind: .bounce, side: .left)
        let exit = E(time: 3.3, kind: .tableExit)
        let reply = E(time: 3.6, kind: .crossing, side: .left)
        let raw = [incoming, bounce, exit, reply]
        let result = RallyReconstruction.evaluate(raw, scopes: [scope], gap: 1.7)
        try check(result.proposals.count == 1 && result.proposals[0].end > reply.time,
                  "a return after an exit keeps the rally alive")
        try check(result.events.contains { $0.id == exit.id && $0.followedByReturn == true },
                  "an exit followed by a return cannot settle the score")
        let trace = result.proposals[0].reconstruction
        try check(trace?.qualification?.sources == [incoming.id, reply.id] &&
                  trace?.decisions?.contains { $0.title == "撤销疑似结束" && $0.sources == [exit.id, reply.id] } == true,
                  "show the qualifying pair and the evidence that reversed a pending ending")
        guard let hit = result.events.first(where: { $0.kind == .strike && $0.status == .inferred }) else {
            throw TestFailure("missing inferred return")
        }
        try check(hit.title == "击球【推断】" && hit.side == .left && hit.interval == bounce.time...reply.time &&
                  hit.sources.contains(reply.id), "show the receiving side, uncertainty interval and direct evidence")
        let rejected = RallyReconstruction.evaluate(result.events, scopes: [scope], gap: 1.7, decisions: [reply.id: .exclude])
        try check(!rejected.events.contains { $0.sources.contains(reply.id) } &&
                  rejected.events.contains { $0.id == reply.id && $0.status == .excluded },
                  "retract dependent inferences while keeping the rejected observation inspectable")
        try check(rejected.proposals.first?.reconstruction?.qualification?.sources.contains(reply.id) != true,
                  "an excluded pass cannot remain a deciding event")
        let split = RallyReconstruction.evaluate(raw, scopes: [.init(start: 0, end: 3.5), .init(start: 3.5, end: 20)], gap: 1.7)
        try check(!split.events.contains { $0.kind == .strike }, "never infer across a game or selection boundary")
        let short = [E(time: 1, kind: .toss, side: .left), E(time: 1.4, kind: .net, side: .left)]
        try check(RallyReconstruction.evaluate(short, scopes: [scope], gap: 1.7).proposals.count == 1,
                  "a failed serve can form a rally with zero crossings")
        let letResult = RallyReconstruction.evaluate(short, scopes: [scope], gap: 1.7, lets: [.init(start: 0, end: 2)])
        try check(letResult.proposals.isEmpty && letResult.events.contains { $0.kind == .serviceLet },
                  "a reviewed let separates exchanges and does not create a scored candidate")
        let two = RallyReconstruction.evaluate([incoming, reply], scopes: [scope], gap: 1.7)
        try check(two.proposals.count == 1 && two.events.contains { $0.kind == .strike && $0.status == .inferred },
                  "opposite passes can recover a silent exchange without a detected bounce")
        let repeatBounce = E(time: 3.5, kind: .bounce, side: .left, previousLanding: bounce.time)
        let double = RallyReconstruction.evaluate([incoming, bounce, repeatBounce], scopes: [scope], gap: 1.7)
        try check(double.events.contains { $0.kind == .doubleBounce } && double.proposals.count == 1,
                  "two observed bounces on the receiving side support a tentative ending")
        let unrelated = E(time: 3.5, kind: .bounce, side: .left)
        for observations in [[incoming, bounce, unrelated], [incoming, bounce, repeatBounce, reply]] {
            let checked = RallyReconstruction.evaluate(observations, scopes: [scope], gap: 1.7)
            try check(!checked.events.contains { $0.kind == .doubleBounce } &&
                      !checked.proposals.contains { $0.reconstruction?.outcome.contains("得分") == true },
                      "disconnected landings or a subsequent return cannot settle a double bounce")
        }
        let moving = E(time: 2.8, kind: .activity, continuity: 2.8...8)
        let pause = E(time: 4.8, kind: .pause)
        let late = E(time: 5.47, kind: .crossing, side: .left)
        let bridged = RallyReconstruction.evaluate([moving, incoming, pause, late], scopes: [scope], gap: 1.7)
        try check(bridged.proposals.count == 1 && bridged.proposals[0].reconstruction?.requiresReview == true &&
                  !bridged.events.contains { $0.kind == .strike }, "bridge motion gaps without inventing a stroke count")
        let reset = E(time: 5.7, kind: .activity)
        let fresh = E(time: 5.8, kind: .serve, side: .left)
        let later = E(time: 6.2, kind: .crossing, side: .left)
        let restarted = RallyReconstruction.evaluate([moving, incoming, reply, pause, reset, fresh, later], scopes: [scope], gap: 1.7)
        try check(restarted.proposals.count == 2, "a fresh service after both players pause overrides wide motion")
        let suspect = E(time: 3.7, kind: .strike, side: .left)
        let weak = [moving, incoming, suspect, pause]
        let candidate = RallyReconstruction.evaluate(weak, scopes: [scope], gap: 1.7)
        try check(candidate.proposals.count == 1 && candidate.proposals[0].reconstruction?.requiresReview == true &&
                  !candidate.events.contains { $0.kind == .strike && $0.status == .inferred },
                  "retain a weak short point without promoting an uncertain contact")
        try check(RallyReconstruction.evaluate(weak, scopes: [scope], gap: 1.7,
                  decisions: [suspect.id: .exclude]).proposals.isEmpty, "rejecting weak support withdraws the candidate")
        let tail = Rally(start: 4.1, end: 7.8, score: 1, impulseCount: 1, lastImpact: 6.3, detectedImpacts: [6.3])
        let exchange = RallyReconstruction.evaluate([moving, incoming, reply], scopes: [scope], gap: 1.7)
        let joined = exchange.reconcile([tail], scopes: [scope], protected: [])
        try check(joined.count == 1 && joined.first?.reconstruction?.continuation != nil &&
                  joined.first?.end == tail.end, "explain a motion-supported audio continuation")
        let excludedAudio = E(time: 6.3, kind: .impact, status: .excluded)
        // Another observed peak keeps the legacy clip eligible on its own.
        let blockedJoin = RallyReconstruction.evaluate([moving, incoming, reply, excludedAudio, E(time: 6.9, kind: .impact)],
                                                      scopes: [scope], gap: 1.7)
        try check(blockedJoin.reconcile([tail], scopes: [scope], protected: []).count == 2,
                  "an excluded sound cannot reconnect an audio segment")
        let withoutMotion = two.reconcile([tail], scopes: [scope], protected: [])
        try check(withoutMotion.count == 2, "close cut times alone cannot merge two clips")
        let stop = E(time: 3.2, kind: .pause)
        let resume = E(time: 4.1, kind: .activity)
        let opposite = E(time: 4.4, kind: .crossing, side: .left)
        let boundary = RallyReconstruction.evaluate([incoming, stop, resume, opposite], scopes: [scope], gap: 1.7)
        try check(boundary.proposals.isEmpty && !boundary.events.contains { $0.kind == .strike },
                  "a sustained reset prevents both an inferred return and a rally across it")
        let same = E(time: 4.2, kind: .crossing, side: .right)
        let oppositeBounce = E(time: 3.9, kind: .bounce, side: .right)
        let missing = RallyReconstruction.evaluate([incoming, bounce, oppositeBounce, same], scopes: [scope], gap: 1.7)
        try check(missing.events.contains { $0.kind == .crossing && $0.status == .inferred && $0.side == .left },
                  "opposite landings between same-direction passes support a missing crossing")
        try check(missing.proposals.count == 1, "the underlying landings support a single exchange across the missed return")
        try check(RallyReconstruction.evaluate([incoming, same], scopes: [scope], gap: 1.7).proposals.isEmpty,
                  "two same-direction observations alone do not establish a rally")
        let failed = RallyReconstruction.evaluate([incoming, same], scopes: [scope], gap: 1.7).rejectedSequences
        try check(failed.first?.decisions?.last?.sources == [incoming.id, same.id],
                  "retain rejected sequence evidence for diagnosing a legacy cut")
        let observed = Set(raw.map(\.id))
        try check(result.events.filter { $0.status == .inferred }.allSatisfy {
            !$0.sources.isEmpty && Set($0.sources).isSubset(of: observed)
        }, "all inferred events are backed directly by observations")
        let early = Rally(start: 2.4, end: 3.4, score: 0, impulseCount: 1, lastImpact: 3.1)
        let corrected = result.reconcile([early], scopes: [scope], protected: [])
        try check(corrected.count == 1 && corrected[0].end > reply.time, "extend a premature automatic cut")
        let restored = try JSONDecoder().decode(Rally.self, from: JSONEncoder().encode(corrected[0]))
        try check(restored.reconstruction?.qualification == trace?.qualification &&
                  restored.reconstruction?.cutNotes?.isEmpty == false, "persist the decision and cut adjustments")
        try check(result.reconcile([early], scopes: [scope], protected: [early]).isEmpty,
                  "do not duplicate a protected cut across its old endpoint")
        let second = [E(time: 8, kind: .serve, side: .right), E(time: 8.5, kind: .crossing, side: .right)]
        let separate = RallyReconstruction.evaluate(raw + second, scopes: [scope], gap: 1.7)
        try check(separate.proposals.count == 2, "a fresh serve starts another rally even with one crossing")
        let cut = E(time: 3.55, kind: .crossing, side: .left, status: .excluded)
        let noReturn = RallyReconstruction.evaluate([incoming, cut], scopes: [scope], gap: 1.7)
        try check(noReturn.proposals.isEmpty && !noReturn.events.contains { $0.status == .inferred },
                  "an excluded crossing cannot create a return")
    }

    static func checkTransferBetweenPoints() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 15)
        let transfer = E(time: 3.04, kind: .crossing, side: .right)
        let next = E(time: 7.31, kind: .crossing, side: .left)
        let observations = [E(time: 1.54, kind: .crossing, side: .right, status: .excluded),
                            E(time: 1.67, kind: .crossing, side: .right, status: .excluded),
                            E(time: 2.91, kind: .softImpact), E(time: 3, kind: .activity), transfer,
                            E(time: 3.39, kind: .softImpact), E(time: 3.41, kind: .bounce, side: .left),
                            E(time: 3.61, kind: .tableExit), E(time: 4.74, kind: .pause),
                            E(time: 6.91, kind: .activity), next, E(time: 7.84, kind: .crossing, side: .right),
                            E(time: 8.34, kind: .crossing, side: .left)]
        let audioCut = Rally(start: 0.86, end: 4.94, score: 1, impulseCount: 4,
                             softAudioRecovery: true, motionEnd: 4.34)
        let result = RallyReconstruction.evaluate(observations, scopes: [scope], gap: 1.7)
        let cuts = result.reconcile([audioCut], scopes: [scope], protected: [])
        try check(result.ballTransfers.map(\.crossing) == [transfer.id] && cuts.count == 1 &&
                  cuts[0].start > transfer.time && cuts[0].end > next.time &&
                  result.events.contains { $0.id == transfer.id && $0.status == .observed && $0.reason.contains("递球") },
                  "show the observed ball delivery, suppress its audio cut and keep the next exchange")
        let served = RallyReconstruction.evaluate(observations + [E(time: 2.7, kind: .serve, side: .right)],
                                                   scopes: [scope], gap: 1.7)
        try check(served.ballTransfers.isEmpty && served.proposals.count == 2,
                  "preserve a one-way point with a detected serve")
        let retained = RallyReconstruction.evaluate(observations, scopes: [scope], gap: 1.7,
                                                     decisions: [transfer.id: .retain])
        try check(retained.ballTransfers.isEmpty && retained.proposals.count == 2,
                  "honor an explicit decision to keep the crossing")
    }

    static func checkExchangeWithMissingFlight() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 10)
        let contact = E(time: 2.216, kind: .strike, side: .left)
        let landing = E(time: 4.316, kind: .bounce, side: .left)
        let observations = [E(time: 1.483, kind: .activity, continuity: 0...4.65),
                            E(time: 1.65, kind: .crossing, side: .right), E(time: 1.883, kind: .bounce, side: .left),
                            contact, landing, E(time: 4.483, kind: .pause),
                            E(time: 4.668, kind: .crossing, side: .left)]
        let impacts = [2.715, 3.131, 4.011].map { E(time: $0, kind: .impact) }
        let supported = RallyReconstruction.evaluate(observations + impacts, scopes: [scope], gap: 1.7)
        let explanation = supported.proposals.first?.reconstruction
        try check(supported.proposals.count == 1 && explanation?.requiresReview == false &&
                  explanation?.trajectoryGaps == [.init(start: contact.time, end: landing.time)] &&
                  explanation?.outcome == "待判分", "flag the missing middle ball path without questioning the exchange or inferring a winner")
        let unsupported = RallyReconstruction.evaluate(observations, scopes: [scope], gap: 1.7)
        try check(unsupported.proposals.first?.reconstruction?.requiresReview == true,
                  "keep the review request when the missing flight lacks supporting contacts")
    }

    static func checkTrackedReceive() throws {
        typealias E = TimelineEvent
        let clip = Rally(start: 0, end: 5, score: 0, impulseCount: 0, motionEnd: 2)
        let activity = E(time: 0.7, kind: .activity, continuity: 0.8...3.2)
        let toss = E(time: 1.30, kind: .toss, side: .left)
        let pass = E(time: 2, kind: .crossing, side: .left)
        let receive = E(time: 2.35, kind: .strike, side: .right)
        let cues = [activity, toss, pass, receive]
        let incoming = EndingFlight(start: 1.55, end: 2.08, from: .left)
        let reply = EndingFlight(start: 2.22, end: 2.76, from: .right)
        func accepted(_ events: [E], _ flights: [EndingFlight], excluding rejected: E? = nil) -> Bool {
            let decisions: [E.Key: RallyReconstruction.Decision] = rejected.map { [$0.id: .exclude] } ?? [:]
            return RallyReconstruction.observedPlay(in: clip, events: events, flights: flights,
                                                     decisions: decisions) == .exchange
        }
        let flights = [incoming, reply]
        try check(accepted(cues, flights), "a tracked receive can finish beyond the estimated end without a loud hit")
        try check(!accepted(cues, [incoming]) && !accepted([activity, pass, receive], flights) &&
                  !accepted(cues, flights, excluding: receive) && !accepted(cues, flights, excluding: pass),
                  "one-way handoffs, absent serves and rejected contacts stay unresolved")
        let rejected = E(time: 2.5, kind: .crossing, side: .right, status: .uncertain)
        let blocked = E(time: 2.5, kind: .crossing, side: .right, status: .excluded)
        try check(!accepted(cues + [rejected], flights, excluding: rejected) &&
                  !accepted(cues + [blocked], flights) &&
                  !accepted(cues + [E(time: 2.70, kind: .serve, side: .right)], flights) &&
                  !accepted(cues + [E(time: 2.50, kind: .pause)], flights),
                  "a discarded return, a restart or a pause breaks the visual exchange")
    }

    static func checkObservedPlayReview() throws {
        typealias E = TimelineEvent
        let clip = Rally(start: 0, end: 5, score: 0, impulseCount: 0, motionEnd: 3.1)
        let pass = E(time: 2.00, kind: .crossing, side: .right)
        let serveFlight = EndingFlight(start: 1.88, end: 2.36, from: .right)
        let replyFlight = EndingFlight(start: 2.45, end: 2.71, from: .left)
        let hit = E(time: 1.78, kind: .impact)
        let returnHit = E(time: 2.25, kind: .impact)
        let audioAndPass = [hit, pass, returnHit]
        try check(RallyReconstruction.observedPlay(in: clip, events: audioAndPass, flights: [serveFlight, replyFlight],
                                                   decisions: [:]) == .exchange,
                  "tracked return with a corroborating contact clears the rally doubt")
        try check(RallyReconstruction.observedPlay(in: clip, events: audioAndPass, flights: [serveFlight, replyFlight],
                                                   decisions: [pass.id: .exclude]) == nil,
                  "a user-rejected crossing cannot be reused to clear a rally doubt")
        let noisyPass = E(time: pass.time, kind: .crossing, side: .right, status: .excluded)
        let reply = E(time: 2.85, kind: .crossing, side: .left)
        let oneUntracked = [hit, noisyPass, reply]
        try check(RallyReconstruction.observedPlay(in: clip, events: oneUntracked, flights: [serveFlight],
                                                   decisions: [:]) == .exchange,
                  "a separately tracked pass and an observed return can establish play")
        let interruption = E(time: 2.55, kind: .serve, side: .left)
        try check(RallyReconstruction.observedPlay(in: clip, events: [hit, noisyPass, interruption, reply],
                                                   flights: [serveFlight], decisions: [:]) == nil,
                  "a new serve prevents linking flights from different points")
        let toss = E(time: 1.38, kind: .toss, side: .right)
        let active = E(time: 1.62, kind: .activity, continuity: 1.3...3.0)
        let receiver = E(time: 2.40, kind: .strike, side: .left)
        let singleFlight = [toss, active, hit, pass, receiver]
        try check(RallyReconstruction.observedPlay(in: clip, events: singleFlight, flights: [serveFlight],
                                                   decisions: [:]) == .shortPoint,
                  "a verified serve and attempt to receive can establish a short point without a return flight")
        try check(RallyReconstruction.observedPlay(in: clip, events: [toss, active, pass, receiver], flights: [serveFlight],
                                                   decisions: [:]) == nil &&
                  RallyReconstruction.observedPlay(in: clip, events: singleFlight, flights: [], decisions: [:]) == nil,
                  "one-way ball delivery or unsupported sounds keep the review request")
    }

    static func checkPoseBasedRallyRecheck() throws {
        typealias E = TimelineEvent
        let gap = AnalysisRange(start: 0, end: 6)
        let activity = E(time: 1.1, kind: .activity, continuity: 1.35...3.5)
        let contact = E(time: 2, kind: .softImpact)
        let response = E(time: 2.92, kind: .softImpact)
        let candidates = PointDetector.quietServeCandidates(in: [gap], events: [activity, contact, response])
        try check(candidates.count == 1 && candidates.first?.contact.id == contact.id,
                  "scan an uncovered bout with paired weak contacts even when no crossing was tracked")
        try check(PointDetector.quietServeCandidates(in: [gap], events: [activity, contact]).isEmpty,
                  "a single sound does not start the recovery scan")

        let bounds = ServePoseBounds(near: .zero, far: .zero, nearOnLeft: false, aspect: 1.78)
        func joint(_ x: Double, _ y: Double) -> ServeActivityDetector.Joint {
            .init(x: x, y: y, confidence: 0.9)
        }
        func server(palm: Double, paddle: Double) -> ServeActivityDetector.Pose {
            .init(neck: joint(0.25, 0.43), root: joint(0.22, 0.59),
                  leftWrist: joint(0.32, palm), rightWrist: joint(paddle, 0.52))
        }
        let ready = ServeActivityDetector.Pose(neck: joint(0.69, 0.50), root: joint(0.705, 0.57))
        let rising = ServeActivityDetector.Pose(neck: joint(0.69, 0.45), root: joint(0.70, 0.54))
        let poses: [ServeActivityDetector.Frame] = [
            .init(time: 1.11, near: ready, far: server(palm: 0.60, paddle: 0.23)),
            .init(time: 1.17, near: ready, far: server(palm: 0.57, paddle: 0.23)),
            .init(time: 1.30, near: ready, far: server(palm: 0.43, paddle: 0.22)),
            .init(time: 1.51, near: ready, far: server(palm: 0.45, paddle: 0.22)),
            .init(time: 1.88, near: ready, far: server(palm: 0.55, paddle: 0.20)),
            .init(time: 1.95, near: ready, far: server(palm: 0.55, paddle: 0.26)),
            .init(time: 2.30, near: rising, far: server(palm: 0.59, paddle: 0.28))
        ]
        try check(ServeActivityDetector.shortServe(in: poses, contact: contact.time, end: response.time, bounds: bounds)?.side == .left &&
                  ServeActivityDetector.shortServe(in: poses, contact: contact.time, end: response.time, bounds: bounds)?.toss == 1.30,
                  "find the raised toss hand, separate forward paddle swing and opposite player's reaction")
        let upright = ServeActivityDetector.Pose(neck: joint(0.69, 0.43), root: joint(0.69, 0.53))
        let casual = (0..<10).map { i in
            ServeActivityDetector.Frame(time: 1.80 + Double(i) * 0.08, near: upright,
                                        far: server(palm: 0.56, paddle: 0.26))
        }
        try check(ServeActivityDetector.shortServe(in: casual, contact: contact.time, end: response.time, bounds: bounds) == nil &&
                  ServeActivityDetector.isCasualDelivery(in: casual, sender: .left, crossing: 3, bounds: bounds) &&
                  !ServeActivityDetector.isCasualDelivery(in: [], sender: .left, crossing: 3, bounds: bounds),
                  "an upright receiver without a toss is different from missing pose evidence or genuine play")

        let toss = E(time: 2.4, kind: .toss, side: .left)
        let pass = E(time: 3, kind: .crossing, side: .left)
        let decision = RallyDecision(time: toss.time, title: "", detail: "", sources: [toss.id, pass.id])
        let proof = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
                                     first: toss.time, last: pass.time, qualification: decision)
        let clip = Rally(start: 1.6, end: 4.2, score: 0, impulseCount: 0, motionEnd: pass.time, reconstruction: proof)
        let flight = EndingFlight(start: 2.83, end: 3.04, from: .left)
        try check(PointDetector.deliveryCue(in: clip, passes: [pass], flights: [flight], impacts: [])?.id == pass.id &&
                  PointDetector.deliveryCue(in: clip, passes: [pass], flights: [flight],
                                            impacts: [E(time: 2.8, kind: .impact)]) == nil,
                  "only review an isolated brief pass when no corroborating serve contact was recorded")
    }

    static func checkObstructedAudioFallback() throws {
        let proof = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
                                     first: 1, last: 3.8, requiresReview: true)
        let clip = Rally(start: 0, end: 5, score: 0, impulseCount: 3, motionEnd: 3.8, reconstruction: proof)
        let obstructed = [1.8, 1.9, 2.0, 2.1].enumerated().map { index, time in
            TimelineEvent(time: time, kind: .crossing, side: index.isMultiple(of: 2) ? .left : .right, status: .excluded)
        }
        let blockers = [1.73, 1.80, 1.90, 2.00, 2.09, 2.14]
        let approach = [1.27, 1.35, 1.43, 1.51].map { PlayerMotion(time: $0, near: 0.35, far: 0.02) }
        try check(PointDetector.obstructedAudioFallback(clip, crossings: obstructed, stable: [], flights: [],
                                                       motion: approach, obstructions: blockers),
                  "foreground approach and rejected passes cannot become a point from sound alone")
        let clearPass = TimelineEvent(time: 2.8, kind: .crossing, side: .left)
        try check(!PointDetector.obstructedAudioFallback(clip, crossings: obstructed, stable: [clearPass], flights: [],
                                                        motion: approach, obstructions: blockers) &&
                  !PointDetector.obstructedAudioFallback(clip, crossings: obstructed, stable: [], flights: [],
                                                        motion: [], obstructions: blockers),
                  "retain footage with clear play evidence or insufficient evidence of a foreground approach")

        var visual = clip
        visual.visualEnd = 4.6
        let falseServe = TimelineEvent(time: 1.7, kind: .serve, side: .left, status: .excluded)
        let soloPass = TimelineEvent(time: 3.7, kind: .crossing, side: .left)
        let reply = TimelineEvent(time: 4.15, kind: .crossing, side: .right)
        let flight = EndingFlight(start: 3.56, end: 3.85, from: .left)
        let noisy = obstructed + [falseServe]
        try check(PointDetector.obstructedVisualFallback(visual, evidence: noisy, stable: [soloPass],
                                                         flights: [], obstructions: blockers),
                  "a rejected serve and blocked crossings cannot be rescued by one uncorroborated track")
        try check(!PointDetector.obstructedVisualFallback(visual, evidence: noisy, stable: [soloPass, reply],
                                                          flights: [], obstructions: blockers) &&
                  !PointDetector.obstructedVisualFallback(visual, evidence: noisy, stable: [soloPass],
                                                          flights: [flight], obstructions: blockers),
                  "a clear return or an independently corroborated flight protects a real point")
    }

    static func checkShortExchangeRecovery() throws {
        let scope = AnalysisRange(start: 0, end: 8)
        let toss = TimelineEvent(time: 1.7, kind: .toss, side: .right)
        let contact = TimelineEvent(time: 2.55, kind: .strike, side: .left)
        let flight = EndingFlight(start: 2, end: 2.2, from: .right)
        let reply = EndingFlight(start: 2.8, end: 3.05, from: .left)
        let movement = (0..<9).map { PlayerMotion(time: 2 + Double($0) * 0.1, near: 0.04, far: 0.06) }
        let events = [toss, contact]
        let flights = [flight, reply]
        func candidates(_ evidence: [TimelineEvent], _ paths: [EndingFlight], _ cuts: [Rally] = [],
                        _ blocked: [AnalysisRange] = []) -> [PointDetector.ShortExchange] {
            PointDetector.shortExchanges(in: [scope], cuts: cuts, blocked: blocked, events: evidence,
                                         flights: paths, retained: [])
        }
        guard let cue = candidates(events, flights).first else {
            throw TestFailure("opposing flights should trigger a local recheck without activity or net events")
        }
        func verify(_ detail: [EndingFlight], _ active: [PlayerMotion], _ obstructions: [Double]) -> Rally? {
            PointDetector.verifyShortExchange(cue, detail: detail, movement: active, obstructions: obstructions, events: [])
        }
        let result = verify(flights, movement, [])
        try check((result?.start ?? 9) < toss.time && (result?.pointTime ?? 0) > reply.end &&
                  result?.reconstruction?.hasExchange == true, "preserve preparation and the return")
        try check(verify([flight], movement, []) == nil && verify(flights, [], []) == nil &&
                  verify(flights, movement, [2.1, 2.2]) == nil, "do not recover a handoff, idle players or an obstruction")
        try check(candidates([contact], flights).isEmpty && candidates(events, [flight]).isEmpty &&
                  candidates(events, flights, [], [scope]).isEmpty, "respect reviewed gaps and require service evidence")
        let fixed = Rally(start: 1, end: 4, score: 0, impulseCount: 0, timingEdited: true)
        try check(candidates(events, flights, [fixed]).isEmpty, "never change an edited cut")
        let tail = Rally(start: 4, end: 6, score: 0, impulseCount: 2, softAudioRecovery: true,
                         reconstruction: RallyExplanation(existence: "", start: "", end: "", outcome: "",
                                                          transitions: [], first: 1, last: 5.5))
        let next = EndingFlight(start: 5, end: 5.4, from: .right)
        try check(PointDetector.isClippedFallbackTail(tail, protected: [fixed], flights: flights, retained: []) &&
                  !PointDetector.isClippedFallbackTail(tail, protected: [fixed], flights: flights + [next], retained: []),
                  "cutting off a confirmed point must not turn trailing audio into a rally or suppress a new flight")
        let hit = TimelineEvent(time: 1.7, kind: .strike, side: .right)
        let following = TimelineEvent(time: 3.3, kind: .strike, side: .right)
        let strokes = [hit, contact, following]
        guard let sparse = candidates(strokes, [flight]).first else {
            throw TestFailure("alternating strokes permit a second look at a broken track")
        }
        try check(PointDetector.verifyShortExchange(sparse, detail: flights, movement: movement,
                  obstructions: [], events: events) != nil &&
                  PointDetector.verifyShortExchange(sparse, detail: flights, movement: movement,
                  obstructions: [], events: [contact]) == nil, "a missing return needs new visual evidence of a serve")
    }

    static func checkExchangeEnds() throws {
        let toss = TimelineEvent(time: 1, kind: .toss, side: .right)
        let serve = RallyDecision(time: 1, title: "", detail: "", sources: [toss.id])
        let short = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: 1, last: 1.5, qualification: serve, hasExchange: false)
        let original = Rally(start: 0, end: 2.4, score: 3, impulseCount: 0, motionEnd: 1.5, reconstruction: short)
        let paths = [EndingFlight(start: 1.1, end: 1.6, from: .right), .init(start: 1.6, end: 1.8, from: .left),
                     .init(start: 2.2, end: 2.5, from: .right)]
        let cues = [toss, .init(time: 2.6, kind: .strike, side: .left), .init(time: 2.8, kind: .pause)]
        var cut = original
        PointDetector.refineExchangeEnd(&cut, limit: 2.7, evidence: cues, flights: paths, retained: [])
        try check(cut == original, "cannot extend through a protected boundary")
        PointDetector.refineExchangeEnd(&cut, limit: 4, evidence: cues, flights: paths, retained: [])
        try check(cut.end == 2.8 && cut.pointTime == 2.8, "keep the return and third shot through the pause")
        var long = short
        long.hasExchange = true
        let rally = Rally(start: 0, end: 13, score: 8, impulseCount: 3, motionEnd: 11.5, reconstruction: long)
        var sequence: [EndingFlight] = []
        for i in 1...8 {
            sequence.append(.init(start: Double(i), end: Double(i) + 0.25, from: i.isMultiple(of: 2) ? .right : .left))
        }
        sequence += [.init(start: 10.6, end: 10.85, from: .right), .init(start: 10.7, end: 10.9, from: .left)]
        let hit = TimelineEvent(time: 8.1, kind: .impact)
        let bounce = TimelineEvent(time: 10.8, kind: .bounce)
        var merged = rally
        PointDetector.refineExchangeEnd(&merged, limit: 16, evidence: [hit, bounce], flights: sequence, retained: [])
        try check(merged == rally, "a real bounce after the gap protects a continuation")
        PointDetector.refineExchangeEnd(&merged, limit: 16, evidence: [hit], flights: sequence, retained: [bounce.id])
        try check(merged == rally, "never discard retained evidence")
        PointDetector.refineExchangeEnd(&merged, limit: 16, evidence: [hit], flights: sequence, retained: [])
        try check(merged.end == 8.5 && merged.pointTime == 8.5, "contradictory overlapping traces after retrieval cannot prolong a rally")
    }

    static func checkActivityRecovery() throws {
        let gap = AnalysisRange(start: 9, end: 16)
        let activity = TimelineEvent(time: 10, kind: .activity, continuity: 10...14)
        let toss = TimelineEvent(time: 10.2, kind: .toss, side: .right)
        let weak = TimelineEvent(time: 10.45, kind: .softImpact)
        let path = EndingFlight(start: 12.2, end: 12.4, from: .right)
        let events = [weak, toss, activity, activity]
        let probes = PointDetector.activityProbes(gaps: [gap], events: events, flights: [path])
        try check(probes.count == 1 && probes.first?.window.start == gap.start &&
            PointDetector.activityProbes(gaps: [.init(start: 10.5, end: 15)], events: events, flights: [path]).isEmpty &&
            PointDetector.activityProbes(gaps: [gap], events: [activity, weak], flights: [path]).isEmpty,
            "limit repeat scans to uncovered activity with a contact cue")
        let probe = probes[0]
        func recover(_ paths: [EndingFlight], _ details: [TimelineEvent], _ blocked: [Double] = []) -> Rally? {
            PointDetector.verifyActivity(probe, flights: paths, details: details, obstructions: blocked)
        }
        let later = EndingFlight(start: 12.6, end: 12.9, from: .left)
        let candidate = recover([path, later], [toss])
        try check(candidate?.reconstruction?.hasExchange == true && candidate?.included == false &&
            candidate?.reconstruction?.requiresReview == true && recover([path], []) == nil &&
            recover([later], [toss]) == nil && recover([path, later], [toss], [12.1,12.2]) == nil,
            "only a reproduced and unobstructed exchange qualifies for review")
        let short = TimelineEvent(time: 10, kind: .activity, continuity: 10...13)
        let interrupted = PointDetector.activityProbes(gaps: [gap], events: [toss, weak, short], flights: [path])[0]
        try check(PointDetector.verifyActivity(interrupted, flights: [path], details: [toss], obstructions: []) != nil &&
            PointDetector.verifyActivity(interrupted, flights: [path], details: [], obstructions: []) == nil,
            "a broken path without a reverse flight needs a separately observed toss and sound")
        let send = TimelineEvent(time: 4.5, kind: .toss, side: .left)
        let pass = TimelineEvent(time: 4.8, kind: .crossing, side: .left)
        let basis = RallyDecision(time: 4.8, title: "", detail: "", sources: [send.id, pass.id])
        let proof = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
            first: 4.5, last: 4.8, qualification: basis, hasExchange: false)
        var clip = Rally(start: 4, end: 6, score: 3, impulseCount: 0, motionEnd: 4.8, reconstruction: proof)
        func setup(_ extra: [TimelineEvent] = [], paths: [EndingFlight] = [], keep: Set<TimelineEvent.Key> = []) -> Bool {
            PointDetector.isSetupPass(clip, before: probe, events: [send, pass] + extra, flights: paths, retained: keep)
        }
        try check(setup() && !setup(keep: [pass.id]) && !setup([.init(time: 5, kind: .bounce)]) &&
            !setup(paths: [.init(start: 4.6, end: 4.95, from: .left)]),
            "a separate opposite serve can displace a bare transfer but never a retained or supported point")
        clip.boundariesConfirmed = true
        try check(!setup(), "a hand-confirmed short clip is protected")
    }

    static func checkAlternatingFlightRecovery() throws {
        let gap = AnalysisRange(start: 0, end: 6)
        let toss = TimelineEvent(time: 1, kind: .toss, side: .left)
        let rejected = TimelineEvent(time: 1.85, kind: .crossing, side: .left, status: .excluded)
        let activity = TimelineEvent(time: 1.8, kind: .activity, continuity: 1.6...3.6)
        let flights = [EndingFlight(start: 2, end: 2.21, from: .left),
                       EndingFlight(start: 2.44, end: 2.59, from: .right),
                       EndingFlight(start: 3.12, end: 3.40, from: .left)]
        let candidates = PointDetector.alternatingFlightCandidates(in: [gap], events: [toss, activity, rejected], flights: flights)
        try check(candidates.count == 1 && candidates[0].flights == flights &&
                  abs(candidates[0].window.start - 0.30) < 0.00001,
                  "three alternating flights after a serve anchor a point that had no accepted crossing")
        try check(PointDetector.alternatingFlightCandidates(in: [gap], events: [activity, rejected], flights: flights).isEmpty &&
                  PointDetector.alternatingFlightCandidates(in: [gap], events: [toss, activity, rejected],
                                                           flights: Array(flights.prefix(2))).isEmpty,
                  "a throw or unsupported motion does not qualify as an exchange")
        let detail = [flights[0], EndingFlight(start: 2.32, end: 2.49, from: .right), flights[2]]
        let motion = [2.15, 2.22, 2.31, 2.39, 2.47].map { PlayerMotion(time: $0, near: 0.105, far: 0.054) }
        try check(PointDetector.confirmsAlternatingFlights(flights, with: detail, movement: motion, obstructions: []) &&
                  !PointDetector.confirmsAlternatingFlights(flights, with: detail, movement: motion, obstructions: [2.3, 2.4]) &&
                  !PointDetector.confirmsAlternatingFlights(flights, with: detail, movement: [], obstructions: []),
                  "only the original frames with corroborated motion and flights can recover a point")
    }

    static func checkRecheckedServiceStart() throws {
        typealias E = TimelineEvent
        let scope = AnalysisRange(start: 0, end: 12)
        let earlier = E(time: 3, kind: .toss, side: .right)
        let earlierPass = E(time: 3.35, kind: .crossing, side: .right)
        let toss = E(time: 6, kind: .toss, side: .left)
        let hit = E(time: 6.35, kind: .impact)
        let raw = [earlier, earlierPass, toss, hit]
        let repair = ServiceStartRepair(earlier: earlier.id, toss: toss.id, impact: hit.id)
        let summary = RallyExplanation(existence: "", start: "从发球准备开始", end: "待核对", outcome: "",
                                       transitions: [], first: toss.time, last: 8.4, requiresReview: true,
                                       serviceStartRepair: repair)
        let clip = Rally(start: 5.35, end: 9, score: 0, impulseCount: 2, reconstruction: summary)
        let restored = try JSONDecoder().decode(Rally.self, from: JSONEncoder().encode(clip))
        try check(restored.verifiedServiceStart([:]) == repair &&
                  restored.verifiedServiceStart([hit.id: .exclude]) == nil,
                  "a saved service repair remains valid even with the old review flag unless its evidence is rejected")
        let initial = RallyReconstruction.evaluate(raw, scopes: [scope], gap: 1.7)
        try check(initial.events.contains { $0.kind == .serve && $0.status == .inferred && $0.sources.contains(earlier.id) },
                  "the example initially treats ball retrieval as service")
        let result = RallyReconstruction.evaluate(raw, scopes: [scope], gap: 1.7, recheckedCuts: [clip])
        try check(result.events.contains { $0.id == earlier.id && $0.status == .uncertain } &&
                  result.events.contains { $0.id == earlierPass.id && $0.status == .observed },
                  "a rechecked service demotes the early toss while preserving observed ball motion")
        let serves = result.events.filter { $0.kind == .serve && $0.status == .inferred }
        try check(serves.count == 1 && serves[0].time == toss.time && serves[0].sources == [toss.id, hit.id] &&
                  result.events.contains { $0.kind == .start && $0.time == clip.start && $0.status == .inferred },
                  "the timeline follows the replacement toss and its preparation cut")
        let retained = RallyReconstruction.evaluate(raw, scopes: [scope], gap: 1.7, decisions: [earlier.id: .retain],
                                                    recheckedCuts: [clip])
        try check(retained.events.contains { $0.id == earlier.id && $0.status == .observed } &&
                  !retained.events.contains { $0.kind == .serve && $0.status == .inferred && $0.sources.contains(toss.id) },
                  "manual retention takes precedence over an automatic correction")

        let original = Rally(start: 3, end: 10, score: 0, impulseCount: 4, detectedImpacts: [hit.time, 7.1, 7.9, 8.25])
        let outgoing = EndingFlight(start: 6.52, end: 6.73, from: .left)
        let reply = EndingFlight(start: 7.19, end: 7.42, from: .right)
        let revised = PointDetector.recoverRealServe(original, earlier: earlier, toss: toss, impact: hit.time,
                                                     flights: [outgoing, reply], audio: [hit], lower: 3)
        try check(revised?.reconstruction?.requiresReview == false && revised?.reconstruction?.hasExchange == true &&
                  revised?.reconstruction?.outcome == "待判分" && revised?.isBoundaryConfirmed == false,
                  "verified service and return resolve rally existence while keeping boundaries and winner for review")
        try check(PointDetector.recoverRealServe(original, earlier: earlier, toss: toss, impact: hit.time,
                                                 flights: [outgoing], audio: [hit], lower: 3) == nil,
                  "a one-way flight cannot resolve the repaired rally")

        guard var prefix = initial.proposals.first else {
            throw TestFailure("the early toss originally creates a separate candidate")
        }
        let starts = [earlier.id: clip.start]
        try check(PointDetector.isSupersededServiceClip(prefix, starts: starts, scope: scope),
                  "a separate weak cut from the replaced toss is removed when the next cut is already confirmed")
        try check(!PointDetector.isSupersededServiceClip(prefix, starts: [:], scope: scope),
                  "a short service clip stays without evidence that its toss was replaced")
        prefix.reconstruction?.hasExchange = true
        try check(!PointDetector.isSupersededServiceClip(prefix, starts: starts, scope: scope),
                  "a clip with independent return evidence survives a later serve repair")
    }

    static func checkTimelineEvents() throws {
        let table = testTable()
        guard let layout = table.layout else { throw TestFailure("fixture table must be valid") }
        let samples = (0..<24).map { index in
            let time = 1 + Double(index) / 30
            return BallSample(time: time, point: CGPoint(x: 0.20 + (time - 1) * 1.10,
                                                         y: 0.58 - abs(time - 1.4) * 0.55))
        }
        let events = PointDetector.timelineEvents(in: samples, table: layout).sorted { $0.time < $1.time }
        let crossing = events.first { $0.kind == .crossing }
        let bounce = events.first { $0.kind == .bounce }
        let exit = events.first { $0.kind == .tableExit }
        try check(events.allSatisfy { $0.kind != .serve } && crossing?.side == .left && bounce?.side == .right &&
                  (crossing?.time ?? 2) < (bounce?.time ?? 0) && (bounce?.time ?? 2) < (exit?.time ?? 0),
                  "the timeline retains crossing, bounce and exit evidence in order without a visible serve")
        let rightToLeft = samples.map {
            BallSample(time: $0.time, point: CGPoint(x: 0.99 - $0.point.x, y: $0.point.y))
        }
        try check(PointDetector.rallySignals(in: rightToLeft, table: layout)
            .contains { $0.kind == .crossing && $0.fromSide == .right }, "signed travel recognizes the opposite direction")

        var clipForReplay = Rally(start: 0, end: 3.7, score: 0, impulseCount: 0)
        let previewCue = PointDetector.finishCue(paths: [samples], table: layout, rally: clipForReplay, signals: [])
        try check(previewCue?.kind == .unreturned && previewCue?.time == exit?.time,
                  "a clear landing outside the predicted finish window can still locate replay")
        let laterPass = RallySignal(time: 2.2, kind: .crossing, fromSide: .right)
        try check(PointDetector.finishCue(paths: [samples], table: layout, rally: clipForReplay,
                                          signals: [laterPass]) == nil,
                  "a later crossing prevents an early exit from directing replay")
        try check(PointDetector.finishCue(paths: [samples, rightToLeft], table: layout,
                                          rally: clipForReplay, signals: []) == nil,
                  "conflicting paths cannot place the final shot")
        let beforeCue = clipForReplay.pointTime
        clipForReplay.reviewSuggestion = .init(cue: previewCue)
        try check(clipForReplay.finishPreview(awardTime: nil).cue == previewCue &&
                  clipForReplay.pointTime == beforeCue && clipForReplay.reviewSuggestion?.winnerEnd == nil &&
                  clipForReplay.reviewSuggestion?.ending == nil && clipForReplay.reviewSuggestion?.finish == nil,
                  "playback cues cannot supply a winner, reason or point timestamp")
        try check(clipForReplay.finishPreview(awardTime: 2.9).range.end == 3.7 &&
                  clipForReplay.finishPreview(awardTime: 2.9).cue == nil,
                  "the saved score anchor takes precedence over a playback cue")
        clipForReplay.end = 7
        clipForReplay.motionEnd = 2
        clipForReplay.reviewSuggestion?.cue = .init(time: 6, kind: nil)
        let extended = clipForReplay.finishPreview(awardTime: nil).range
        try check(extended.start == 0 && extended.end == 7 && clipForReplay.pointTime == 2 &&
                  clipForReplay.finishPreview(awardTime: 2).range.end == 3.6,
                  "later play extends a preview without hiding the old anchor or moving a saved point")
        clipForReplay.reviewSuggestion?.cue = previewCue
        clipForReplay.start = 2.4
        try check(clipForReplay.finishPreview(awardTime: nil).cue == nil, "trimmed cues cannot direct playback")

        let netJitter = [0.65, 0.58, 0.52, 0.50, 0.49, 0.60, 0.64, 0.67, 0.71, 0.75, 0.80].enumerated().map {
            BallSample(time: Double($0.offset) / 30, point: CGPoint(x: $0.element, y: 0.55))
        }
        let jitterCrossings = PointDetector.rallySignals(in: netJitter, table: layout).filter { $0.kind == .crossing }
        try check(jitterCrossings.count == 1 && jitterCrossings[0].fromSide == .left,
                  "a short wrong-way wobble does not override the direction of travel near the net")

        let outsideNet = (0..<15).map { index in
            BallSample(time: Double(index) / 30,
                       point: CGPoint(x: 0.25 + Double(index) * 0.035, y: index < 9 ? 0.29 : 0.49))
        }
        try check(!PointDetector.rallySignals(in: outsideNet, table: layout).contains { $0.kind == .crossing },
                  "crossing the extension beyond the net is not enough, even with consistent travel and later table samples")

        let recordedCorners = [
            CGPoint(x: 0.29784, y: 0.49705), CGPoint(x: 0.48084, y: 0.56401),
            CGPoint(x: 0.83500, y: 0.46900), CGPoint(x: 0.63265, y: 0.43820),
        ]
        guard let recordedTable = TableCorners(points: recordedCorners, frameAspect: 960.0 / 544).layout else {
            throw TestFailure("recorded fixture table must be valid")
        }
        // The same ball keeps moving left after the real crossing, then crosses the extension at frame 670.
        let recordedTrack: [(Int, CGFloat, CGFloat)] = [
            (662, 0.58088, 0.40779), (663, 0.56324, 0.41558), (664, 0.52794, 0.44935),
            (665, 0.49265, 0.48571), (666, 0.47206, 0.50909), (667, 0.44706, 0.48831),
            (668, 0.42206, 0.46494), (669, 0.39265, 0.44675), (670, 0.35735, 0.43117),
            (672, 0.30000, 0.42857), (673, 0.27206, 0.43377), (674, 0.24706, 0.43636),
            (675, 0.21471, 0.45714), (676, 0.16324, 0.47792), (677, 0.14853, 0.45714),
        ]
        let recordedSamples = recordedTrack.map { frame, x, y in
            BallSample(time: Double(frame) / 30, point: CGPoint(x: x, y: y))
        }
        let tailPoints: [(CGFloat, CGFloat)] = [(537,233), (506,265), (474,276), (437,265), (399,258), (347,257)]
        let tailTrack = tailPoints.enumerated().map {
            BallSample(time: 207.70 + Double($0.offset) / 30, point: CGPoint(x: $0.element.0 / 960, y: $0.element.1 / 544))
        }
        let fragments = PointDetector.endingFlights([tailTrack], table: recordedTable, obstructions: [])
        let joined = EndingFlight.coalesced(fragments)
        try check(joined.count == 1 && joined[0].from == .right && joined[0].end > 207.84,
                  "1547_raw retains the late right-to-left fragment even without a full net crossing")
        try check(PointDetector.endingFlights([tailTrack], table: recordedTable, obstructions: [207.7,207.8]).isEmpty,
                  "foreground obstruction invalidates a late track")
        let recordedCrossings = PointDetector.rallySignals(in: recordedSamples, table: recordedTable)
            .filter { $0.kind == .crossing }
        try check(recordedCrossings.count == 1 && recordedCrossings[0].fromSide == .right &&
                  abs(recordedCrossings[0].time - 22.17) < 0.01,
                  "1547_raw keeps the 22.17 right-to-left crossing and drops the spurious one at 22.33")

        // The return flies above the tabletop line in every frame.
        let highPoints: [(CGFloat, CGFloat)] = [
            (481, 169), (519, 168), (552, 171), (577, 177),
            (603, 187), (623, 196), (644, 209), (656, 222),
        ]
        let highFlight = highPoints.enumerated().map { index, point in
            BallSample(time: 22.70 + Double(index) / 30,
                       point: CGPoint(x: point.0 / 960, y: point.1 / 544))
        }
        let high = PointDetector.additionalCrossings(in: [highFlight], table: recordedTable, existing: [])
        try check(high.count == 1 && high[0].fromSide == .left && (22.76...22.81).contains(high[0].time),
                  "1547_raw detects the high left-to-right return above the projected net")
        let recovered = PointDetector.transientCrossings([highFlight], table: recordedTable, existing: [])
        try check(recovered.count == 1 && recovered.first?.side == .left &&
                  PointDetector.transientCrossings([highFlight], table: recordedTable, existing: recovered).isEmpty,
                  "transient flight recovery respects direction and existing observations")
        let lone = RallyReconstruction.evaluate(recovered, scopes: [.init(start: 20, end: 25)], gap: 1.7)
        try check(lone.events.first?.status == .uncertain && lone.proposals.isEmpty,
                  "an isolated transient track without main-table context stays uncertain")
        let reverseFlight = zip(highFlight, highFlight.reversed()).map { BallSample(time: $0.time, point: $1.point) }
        let reverse = PointDetector.additionalCrossings(in: [reverseFlight], table: recordedTable, existing: [])
        try check(reverse.count == 1 && reverse[0].fromSide == .right, "high crossings work in both directions")
        try check(PointDetector.additionalCrossings(in: [highFlight], table: recordedTable, existing: high).isEmpty,
                  "a previously identified crossing is counted once")
        let background = highFlight.map { BallSample(time: $0.time, point: CGPoint(x: $0.point.x, y: 0.30)) }
        let broken = highFlight.map { BallSample(time: $0.time < 22.80 ? $0.time : $0.time + 0.25, point: $0.point) }
        try check(PointDetector.additionalCrossings(in: [recordedSamples, background, broken], table: recordedTable,
                                                    existing: []).isEmpty,
                  "reject net extensions, distant background trajectories and broken tracks")
        let backgroundTurn: [(CGFloat, CGFloat)] = [
            (514, 192), (517, 208), (529, 233), (545, 236), (566, 237),
            (611, 240), (647, 243), (664, 244), (679, 247),
        ]
        let falseFlight = backgroundTurn.enumerated().map { index, point in
            BallSample(time: 141.90 + Double(index) / 30,
                       point: CGPoint(x: point.0 / 960, y: point.1 / 544))
        }
        try check(PointDetector.additionalCrossings(in: [falseFlight], table: recordedTable, existing: []).isEmpty,
                  "1547_raw rejects background movement while the near player retrieves the ball at 02:22.04")

        let sounds = TimelineEvent.audioMarkers(.init(impacts: [1.0], softImpacts: [1.03, 1.8]))
        try check(sounds == [TimelineEvent(time: 1.0, kind: .impact), TimelineEvent(time: 1.8, kind: .softImpact)],
                  "strong and weak audio traces are visible without duplicate marks or accepted rallies")
    }

    static func trackCount(_ url: URL, type: AVMediaType) async throws -> Int {
        try await AVURLAsset(url: url).loadTracks(withMediaType: type).count
    }

    static func frame(_ asset: AVURLAsset, at time: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000)).image
    }

    static func verifyCrop(_ actual: CGImage, matches source: CGImage, region: CGRect) throws {
        try check(CGSize(width: actual.width, height: actual.height) == region.size, "output crop dimensions")
        guard let expected = source.cropping(to: region) else { throw TestFailure("expected crop region") }
        let actualBytes = try pixels(actual)
        let expectedBytes = try pixels(expected)
        let different = zip(actualBytes, expectedBytes).filter { abs(Int($0) - Int($1)) > 32 }.count
        try check(different < actualBytes.count / 60,
                  "cropped pixels match the selected source region (\(different) different channels)")
    }

    static func pixels(_ asset: AVURLAsset, at time: Double, placement: ScoreboardPosition = .topRight,
                       format: MatchFormat = .singleGame, gamesColumnOnly: Bool = false) async throws -> [UInt8] {
        let frame = try await frame(asset, at: time)
        var region = placement.rect(in: CGSize(width: frame.width, height: frame.height), format: format)
        if gamesColumnOnly {
            region = CGRect(x: region.minX + region.width * 204 / 320, y: region.minY,
                            width: region.width * 51 / 320, height: region.height)
        }
        guard let area = frame.cropping(to: region.integral) else {
            throw TestFailure("scoreboard pixel region")
        }
        return try pixels(area)
    }

    static func pixels(_ area: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: area.width * area.height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: area.width, height: area.height,
                bitsPerComponent: 8, bytesPerRow: area.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw TestFailure("pixel decoder") }
            context.draw(area, in: CGRect(x: 0, y: 0, width: area.width, height: area.height))
        }
        return bytes
    }

    static func testTable() -> TableCorners {
        TableCorners(points: [
            CGPoint(x: 0.22, y: 0.44), CGPoint(x: 0.77, y: 0.44),
            CGPoint(x: 0.77, y: 0.66), CGPoint(x: 0.22, y: 0.66),
        ])
    }

    static func checkRallyTechniqueFilters() throws {
        var board = Scoreboard()
        board.featuredPlayer = .left
        let clips = (0..<5).map { index in
            Rally(start: Double(index * 2), end: Double(index * 2 + 1), score: 0, impulseCount: 0,
                  boundariesConfirmed: index != 4)
        }
        for (index, clip) in clips.enumerated() {
            board.setWinner(index == 2 ? .left : .right, for: clip, automatic: false)
        }
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: "接发偏长被抢攻"), for: clips[0].id, player: .left)
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: "接发下网"), for: clips[1].id, player: .left)
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: "摆短得分"), for: clips[2].id, player: .left)
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: nil), for: clips[3].id, player: .left)
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: "接发冒高被扣杀"), for: clips[4].id, player: .left)

        let receiveLosses = RallyTechniqueFilter(won: false, stroke: .receive)
        let attacked = RallyTechniqueFilter(won: false, stroke: .receive, scenario: "接发过长或冒高，被抢攻")
        let shortWins = RallyTechniqueFilter(won: true, stroke: .receive, scenario: "摆短得分")
        try check(clips.filter { receiveLosses.includes($0, board: board) } == Array(clips.prefix(2)),
                  "only rallies with confirmed cuts and completed loss reasons match")
        try check(clips.filter { attacked.includes($0, board: board) } == [clips[0]], "merged labels match old saved loss reasons")
        board.setStrokeReview(StrokeReview(stroke: .receive, scenario: "接发冒高被扣杀"), for: clips[1].id, player: .left)
        try check(clips.filter { attacked.includes($0, board: board) } == Array(clips.prefix(2)),
                  "combined receive filter includes legacy popups as well as long receives")
        let popupOnly = RallyTechniqueFilter(won: false, stroke: .receive, scenario: ReviewStroke.receivePopup)
        try check(clips.filter { popupOnly.includes($0, board: board) } == [clips[1]],
                  "a detailed cause still matches the original observation only")
        try check(clips.filter { shortWins.includes($0, board: board) } == [clips[2]], "the focused player's wins and losses filter separately")
        board.setNonPoint(clips[0], ignored: true, noServe: true)
        try check(!attacked.includes(clips[0], board: board), "an unscored clip drops out of the reason filter")
    }

    static func checkBestOfThree() throws {
        var board = Scoreboard()
        board.format = .bestOfThree
        board.openingScore = MatchScore(left: 10, right: 10)
        board.adjustPoint(for: .left, by: 1, at: 1)
        try check(board.score(at: 1) == MatchScore(left: 11, right: 10), "deuce must be won by two")
        let lastPoint = Rally(start: 1.4, end: 2.18, score: 0, impulseCount: 0)
        board.setWinner(.left, for: lastPoint, automatic: true)
        try check(board.score(at: 2.1) == MatchScore(left: 12, right: 10, leftGames: 1),
                  "automatic points close a game and retain its final point score")
        for _ in 0..<11 { board.adjustPoint(for: .right, by: 1, at: 3) }
        try check(board.score(at: 3) == MatchScore(left: 0, right: 11, leftGames: 1, rightGames: 1),
                  "the next point starts a new game and a repeat timestamp keeps all edits")
        board.resetPoints(at: 4)
        try check(board.score(at: 4) == MatchScore(leftGames: 1, rightGames: 1),
                  "clearing points keeps games won")
        for _ in 0..<11 { board.adjustPoint(for: .left, by: 1, at: 5) }
        board.adjustPoint(for: .right, by: 1, at: 6)
        try check(board.score(at: 6) == MatchScore(left: 11, leftGames: 2, rightGames: 1),
                  "best of three stops at two games won and keeps the final score")
        board.adjustPoint(for: .left, by: -1, at: 7)
        try check(board.score(at: 7) == MatchScore(left: 10, leftGames: 1, rightGames: 1),
                  "correcting the clinching point reopens the last game")
        let afterCut = board.timeline(for: [
            CMTimeRange(start: CMTime(seconds: 5.5, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 1))
        ]).first
        try check(afterCut?.score == MatchScore(left: 11, leftGames: 2, rightGames: 1),
                  "an export cut carries in both points and games")
        board.format = .singleGame
        try check(board.score(at: 3) == MatchScore(left: 12, right: 21),
                  "the same events can be reviewed with single-game scoring")
        board.format = .bestOfThree
        if let correction = board.cues.last { board.remove(correction) }
        try check(board.score(at: 7).matchWinner(in: .bestOfThree) == .left, "removing a correction restores the match result")
    }

    static func checkLongerSeries() throws {
        for format in [MatchFormat.bestOfFive, .bestOfSeven] {
            var score = MatchScore(left: 10, right: 9, leftGames: format.winsRequired - 2)
            score.adjustPoint(for: .left, by: 1, format: format)
            try check(score.matchWinner(in: format) == nil, "longer matches continue before the required wins")
            for _ in 0..<11 { score.adjustPoint(for: .left, by: 1, format: format) }
            try check(score.matchWinner(in: format) == .left && score.leftGames == format.winsRequired,
                      "the match ends when the format's game threshold is reached")
            score.adjustPoint(for: .right, by: 1, format: format)
            try check(score.right == 0, "a completed match keeps its final score")
        }
    }

    static func checkMarkedGames() throws {
        let size = CGSize(width: 1920, height: 1080)
        try check(FrameCrop.full.aspect == .original && CropAspect.original.ratio(in: size) == 16.0 / 9.0,
                  "default crop holds the source proportions")
        let small = ScoreboardPosition.topRight.rect(in: size, sizeFactor: 0.5)
        let large = ScoreboardPosition.topRight.rect(in: size, sizeFactor: 1)
        try check(small.width == large.width / 2 && abs(small.maxX - large.maxX) < 0.01 && small.minY == large.minY,
                  "scoreboard scaling holds the top-right inset")
        let scopes = analysisScopes(duration: 30, ranges: [AnalysisRange(start: 3, end: 28)], gameStarts: [10, 20])
        try check(scopes == [AnalysisRange(start: 3, end: 10), AnalysisRange(start: 10, end: 20),
                             AnalysisRange(start: 20, end: 28)], "analysis follows scopes and game boundaries")

        var board = Scoreboard()
        board.format = .bestOfThree
        board.onlyConfirmedPoints = true
        board.openingScore = MatchScore(left: 10, right: 8)
        board.games.append(GameMark(start: 5))
        let winningPoint = Rally(start: 2, end: 4, score: 0, impulseCount: 0)
        let overlapping = Rally(start: 2.3, end: 4.1, score: 0, impulseCount: 0)
        let nextGame = Rally(start: 6, end: 8, score: 0, impulseCount: 0)
        board.applyInferred([winningPoint.id: .left, nextGame.id: .right], to: [winningPoint, nextGame])
        try check(board.score(at: 4).left == 10 && board.award(for: overlapping) == nil,
                  "suggestions do not change the score or transfer to overlapping clips")
        board.setWinner(.left, for: winningPoint, automatic: false)
        board.applyInferred([winningPoint.id: .right], to: [winningPoint])
        try check(board.score(at: 4) == MatchScore(left: 11, right: 8, leftGames: 1),
                  "rerunning one game keeps its manual decisions")
        try check(board.score(at: 5) == MatchScore(leftGames: 1) && board.award(for: nextGame)?.automatic == true,
                  "marked game resets points and preserves the match lead and other suggestions")
        board.setWinner(.right, for: nextGame, automatic: false)
        try check(board.score(at: 8) == MatchScore(right: 1, leftGames: 1), "second game counts its own points")
    }

    static func checkRallyGrouping() throws {
        let duration = 7.0
        var envelope = Array(repeating: Float(-86), count: Int(duration / RallyDetector.windowSeconds))
        for hit in [0.8, 1.24, 2.68, 3.08, 5.24, 5.62] {
            envelope[Int(hit / RallyDetector.windowSeconds)] = -18
        }
        let normal = RallyDetector.candidates(envelope, duration: duration, sensitivity: 0.5)
        try check(normal.map(\.impulseCount) == [4, 2], "one quiet interval must not split the exchange")
        let close = RallyDetector.candidates(envelope, duration: duration, sensitivity: 0.5, rallyGap: 1.1)
        try check(close.map(\.impulseCount) == [2, 2, 2], "shorter adjustable gaps split close exchanges")
        try check(normal[0].start == 0 && normal[0].end > 4 && normal[0].end < normal[1].start,
                  "lead-in and follow-through keep clips complete without crossing into the next exchange")
        try check(normal[0].pointTime > 3.1 && normal[0].pointTime < 3.4,
                  "padding the finished clip must not delay the point on the scoreboard")
    }

    static func checkRallyWithReturn() throws {
        let signals: [RallySignal] = [
            RallySignal(time: 1, kind: .serve), RallySignal(time: 1.7, kind: .crossing),
            RallySignal(time: 2.2, kind: .finish), RallySignal(time: 2.4, kind: .crossing),
            RallySignal(time: 3.4, kind: .finish),
        ]
        let scope = AnalysisRange(start: 0, end: 5)
        let separated = [RallySignal(time: 1, kind: .serve, fromSide: .left),
                         RallySignal(time: 1.7, kind: .crossing, fromSide: .left),
                         RallySignal(time: 2.2, kind: .finish)]
        try check(PointDetector.combineRallies(signals: separated, audio: [], scope: scope).isEmpty,
                  "a toss, pass and exit on unrelated tracks cannot verify an unreturned serve")
        try check(PointDetector.combineRallies(signals: signals, audio: [], scope: scope).isEmpty,
                  "two undirected flashes without audio cannot verify a rally")
        var directed = signals
        directed[1].fromSide = .left
        directed[3].fromSide = .right
        directed.append(RallySignal(time: 2.93, kind: .crossing, fromSide: .left))
        let clips = PointDetector.combineRallies(signals: directed, audio: [], scope: scope)
        try check(clips.count == 1 && clips[0].visualEnd == 3.4 && clips[0].end > 3.7,
                  "a visible return keeps the exchange together past the apparent first finish")
    }

    static func checkServeActivity() throws {
        let bounds = ServePoseBounds(near: .zero, far: .zero, nearOnLeft: true, aspect: 16.0 / 9)
        let scope = AnalysisRange(start: 0, end: 8)
        func pose(at time: Double, near: Bool, moving: Bool) -> ServeActivityDetector.Pose {
            let x = near ? 0.15 : 0.64
            let inward = near ? 1.0 : -1.0
            let offset = moving && (1.1...4.4).contains(time) ?
                0.044 * sin(8 * time + (near ? 0 : 1.4)) : 0
            let y = time < 4.4 ? 0.49 : 0.44
            func joint(_ toward: Double, _ height: Double) -> ServeActivityDetector.Joint {
                ServeActivityDetector.Joint(x: x + inward * toward, y: height, confidence: 0.95)
            }
            return ServeActivityDetector.Pose(neck: joint(0.026, y + 0.035), head: joint(0.066, y),
                root: joint(0, y + 0.15), leftWrist: joint(0.095 + offset, y + 0.1),
                rightWrist: joint(0.10 - offset, y + 0.13), leftElbow: joint(0.05 + offset / 2, y + 0.12),
                rightElbow: joint(0.055 - offset / 2, y + 0.13))
        }
        let moving = (0..<120).map { index in
            let time = Double(index) / 15
            return ServeActivityDetector.Frame(time: time, near: pose(at: time, near: true, moving: true),
                                               far: pose(at: time, near: false, moving: true))
        }
        let waiting = moving.map { frame in
            ServeActivityDetector.Frame(time: frame.time, near: pose(at: frame.time, near: true, moving: false),
                                        far: pose(at: frame.time, near: false, moving: false))
        }
        let movement = (0..<96).map { index in
            let time = Double(index) / 12
            let playing = (1.25...4.35).contains(time)
            return PlayerMotion(time: time, near: playing ? 0.29 : 0.04, far: playing ? 0.11 : 0.02)
        }
        let sound = [1.58, 2.3, 3.04, 3.78, 4.2, 5.7, 6.32]
        let clips = ServeActivityDetector.find(poses: moving, movement: movement, sound: sound,
                                               scope: scope, bounds: bounds)
        try check(clips.count == 1 && clips[0].start < 1.5 && clips[0].end > 4 && clips[0].end < 5.4 &&
                  clips[0].motionEnd == clips[0].end && clips[0].isAutomatic && !clips[0].visualVerified,
                  "a visible exchange ends before isolated post-point sounds")
        let noise = ServeActivityDetector.find(poses: waiting, movement: movement, sound: sound,
                                               scope: scope, bounds: bounds)
        try check(noise.isEmpty, "audio and general movement without a visual swing cannot open a rally")
        let partial = movement.map { sample in
            (2.25...3.18).contains(sample.time) ?
                PlayerMotion(time: sample.time, near: 0.14, far: 0.038) : sample
        }
        let bridged = ServeActivityDetector.find(poses: moving, movement: partial, sound: [2.74],
                                                 scope: scope, bounds: bounds)
        let muted = ServeActivityDetector.find(poses: moving, movement: partial, sound: [],
                                               scope: scope, bounds: bounds)
        try check(bridged.count == 1 && bridged[0].start < 1.5 && bridged[0].end > 4 &&
                  !muted.contains(where: { $0.start < 1.5 && $0.end > 4 }),
                  "a sound links matching visible activity across a brief gap")
        if var clip = clips.first {
            let point = clip.pointTime
            clip.extendForReaction(to: clip.end + 1.2)
            try check(clip.pointTime == point && clip.defaultScoreTime <= clip.latestDefaultScoreTime,
                      "display lead time never changes the detected point")
        }
    }

    static func checkLateHitAndLossStage() throws {
        let start = Rally(start: 0.74, end: 4.34, score: 8, impulseCount: 2, lastImpact: 3.36,
                          detectedImpacts: [1.89, 3.36])
        let tail = Rally(start: 4.42, end: 6.40, score: 2, impulseCount: 1, lastImpact: 5.39,
                         detectedImpacts: [5.39])
        let scope = AnalysisRange(start: 0, end: 10)
        let bridged = PointDetector.combineRallies(signals: [], audio: [start, tail], scope: scope)
        try check(bridged.count == 1 && bridged[0].start == start.start && bridged[0].end == tail.end,
                  "an isolated late impact with no visible restart stays in the current rally")
        let distinct = PointDetector.combineRallies(signals: [RallySignal(time: 4.8, kind: .serve)],
                                                   audio: [start, tail], scope: scope)
        try check(distinct.count == 2, "a visible new serve keeps separate points")
        for (index, stage) in LossStage.allCases.filter({ $0 != .unclear }).enumerated() {
            let crossings = (0...index).map { hit in
                RallySignal(time: 1.4 + Double(hit) * 0.46, kind: .crossing, fromSide: hit.isMultiple(of: 2) ? .left : .right)
            }
            let signals = [RallySignal(time: 1, kind: .serve)] + crossings +
                [RallySignal(time: crossings.last!.time + 0.45, kind: .finish)]
            // Short points need corroboration. Test stroke classification with a
            // synchronized contact instead of bypassing the visual-only safeguard.
            let contact = Rally(start: 1.1, end: 1.6, score: 1, impulseCount: 1,
                                lastImpact: 1.35, detectedImpacts: [1.35])
            let clip = PointDetector.combineRallies(signals: signals, audio: [contact], scope: scope).first
            try check(clip?.suggestedLossStage == stage && clip?.lossStage == nil, "loss stage is suggested from continuous alternating strokes")
        }
    }

    static func checkForeshortenedTable() throws {
        let image = TableCorners(points: [
            CGPoint(x: 0.60988, y: 0.59308), CGPoint(x: 0.66382, y: 0.40408),
            CGPoint(x: 0.53885, y: 0.32449), CGPoint(x: 0.52063, y: 0.44672)
        ], frameAspect: 0.475)
        for rotation in 0..<4 {
            var table = image.rotated(rotation)
            try check(table.layout?.ends == .firstAndThird, "compressed sidelines must not become player ends")
            table = TableCorners(points: Array(table.points.dropFirst()) + [table.points[0]], frameAspect: table.frameAspect)
            try check(table.layout?.ends == .secondAndFourth, "end inference does not depend on the starting corner")
            table.ends = .firstAndThird
            try check(table.layout?.ends == .firstAndThird, "manual choice is authoritative")
        }
        let cuts = (0..<7).map { i in
            let start = Double(i * 6)
            return Rally(start: start, end: start + 4, score: 1, impulseCount: 2)
        }
        let scope = AnalysisRange(start: 0, end: 60)
        var tracks: [EndingFlight] = []
        for cut in cuts.prefix(4) {
            tracks.append(EndingFlight(start: cut.start + 1, end: cut.start + 1.2, from: .left))
            tracks.append(EndingFlight(start: cut.start + 1.6, end: cut.start + 1.8, from: .right))
        }
        tracks.append(EndingFlight(start: 45, end: 45.5, from: .right))
        let hits = [TimelineEvent(time: 44.9, kind: .strike, side: .right),
                    TimelineEvent(time: 45.6, kind: .strike, side: .left)]
        func run(_ data: [EndingFlight], reviewed: [AnalysisRange] = []) -> [Rally] {
            PointDetector.reconcileObliqueCuts(cuts, scopes: [scope], protected: [cuts[5]], events: hits,
                flights: data, retained: [TimelineEvent(time: 37, kind: .crossing).id], reviewed: reviewed)
        }
        let checked = run(tracks)
        try check(checked.count == 7 && checked.prefix(4).elementsEqual(cuts.prefix(4)) &&
                  !checked.contains(cuts[4]) && checked.contains(cuts[5]) && checked.contains(cuts[6]),
                  "discard unsupported audio but keep protected and explicitly retained cuts")
        try check(checked.last?.reconstruction?.requiresReview == true && checked.last?.included == false,
                  "untracked crossing with two contacts needs review and cannot silently enter the export")
        try check(run(tracks, reviewed: [.init(start: 42, end: 48)]).count == 6,
                  "do not reinsert a reviewed gap")
        try check(run([]) == cuts, "poor visibility is not evidence against a rally")
        var long = cuts
        long[6].end = 48
        long[6].motionEnd = 47
        let chain = (0..<4).map { i in
            let start = Double(i) * 0.7 + 37
            return EndingFlight(start: start, end: start + 0.3, from: i.isMultiple(of: 2) ? .left : .right)
        }
        let contact = TimelineEvent(time: 39.4, kind: .softImpact)
        func ending(extra: [TimelineEvent]) -> Rally? {
            PointDetector.reconcileObliqueCuts(long, scopes: [scope], protected: [], events: [contact] + extra,
                flights: Array(tracks.dropLast()) + chain, retained: [], reviewed: []).last
        }
        try check((ending(extra: [])?.end ?? 48) < 42 &&
                  ending(extra: [TimelineEvent(time: 41, kind: .impact)]) == long[6],
                  "trim a silent retrieval tail only if the exchange has stopped")
        let gapTracks = Array(tracks.dropLast()) + [
            EndingFlight(start: 45, end: 45.2, from: .left),
            EndingFlight(start: 46, end: 46.3, from: .right)
        ]
        let crossing = TimelineEvent(time: 45.1, kind: .crossing, side: .left)
        let recovered = PointDetector.reconcileObliqueCuts(cuts, scopes: [scope], protected: [], events: [crossing],
            flights: gapTracks, retained: [], reviewed: [])
        try check(recovered.last?.reconstruction?.requiresReview == true, "recover short serve with a tracked reply")
        let impact = TimelineEvent(time: 47.4, kind: .softImpact)
        let strike = TimelineEvent(time: 47.45, kind: .strike, side: .left)
        func recoveryTail(_ events: [TimelineEvent], blocked: [AnalysisRange] = []) -> Rally? {
            PointDetector.reconcileObliqueCuts(cuts, scopes: [scope], protected: [], events: [crossing] + events,
                flights: gapTracks, retained: [], reviewed: blocked).last
        }
        let extended = recoveryTail([impact, strike])
        try check((extended?.end ?? 0) > 48.5 && extended?.pointTime == recovered.last?.pointTime,
                  "extend for a corroborated contact at the cut without shifting the scoring cue")
        let restart = TimelineEvent(time: 48, kind: .serve, side: .right)
        try check(recoveryTail([impact])?.end == recovered.last?.end &&
                  recoveryTail([impact, strike, restart])?.end == recovered.last?.end &&
                  recoveryTail([impact, strike], blocked: [.init(start: 48, end: 49)])?.end == recovered.last?.end,
                  "noise alone, a new serve or a reviewed gap must not prolong the prior rally")
        let pass = TimelineEvent(time: 48.2, kind: .crossing, side: .right)
        let bounce = TimelineEvent(time: 48.3, kind: .bounce, side: .left)
        try check((recoveryTail([pass, bounce])?.end ?? 0) > 49 &&
                  recoveryTail([pass])?.end == recovered.last?.end,
                  "require the receiving-side landing for a late crossing without sound")
        let split = PointDetector.reconcileObliqueCuts(cuts, scopes: [.init(start: 0, end: 45.5), .init(start: 45.5, end: 60)],
            protected: [], events: [crossing], flights: gapTracks, retained: [], reviewed: [])
        try check(split.allSatisfy { $0.end < 45 }, "do not join evidence across game boundaries")
    }

    static func checkObliqueTable() throws {
        // Reproduce the narrow horizontal projection of the reported four-point outline.
        let corners = [
            CGPoint(x: 0.473, y: 0.554), CGPoint(x: 0.612, y: 0.587),
            CGPoint(x: 0.432, y: 0.736), CGPoint(x: 0.229, y: 0.669),
        ]
        let aspect: CGFloat = 16.0 / 9
        let table = TableCorners(points: corners, frameAspect: aspect)
        guard let layout = table.layout else { throw TestFailure("oblique table must allow scoring") }
        try check(layout.ends == .firstAndThird, "find the two player ends in the oblique view")
        let left = CGPoint(x: 0.3305, y: 0.7025)
        let right = CGPoint(x: 0.5425, y: 0.5705)
        try check(layout.side(at: left) == .left && layout.side(at: right) == .right, "classify across the net")
        let reversed = TableCorners(points: Array(corners.reversed()), frameAspect: aspect)
        try check(reversed.layout?.side(at: left) == .left, "clockwise or counterclockwise marking gives the same end")
        let crossed = TableCorners(points: [corners[0], corners[2], corners[1], corners[3]], frameAspect: aspect)
        try check(crossed.layout == nil, "crossed edges must be corrected before scoring")
        let flipped = TableCorners(points: corners, frameAspect: aspect, ends: layout.ends.other)
        try check(flipped.layout?.ends == .secondAndFourth, "manual net direction overrides the guess")

        let trace = (0...26).map { i -> BallSample in
            let fraction = CGFloat(i) / 20
            let lift = min(0.052, 0.28 * abs(fraction - 0.70))
            return BallSample(time: 1 + Double(i) / 30, point: CGPoint(
                x: left.x + (right.x - left.x) * fraction,
                y: left.y + (right.y - left.y) * fraction - lift
            ))
        }
        try check(PointDetector.winner(in: trace, table: layout, rallyEnd: 1.72) == .left,
                  "an oblique crossing, bounce and exit scores for the left player")
        try check(PointDetector.winner(in: Array(trace.prefix(18)), table: layout, rallyEnd: 1.72) == nil,
                  "an oblique trace without a visible exit still needs review")
    }

    static func checkPlayerActivity(_ source: URL) async throws {
        let table = TableCorners(points: [
            CGPoint(x: 0.473, y: 0.554), CGPoint(x: 0.612, y: 0.587),
            CGPoint(x: 0.432, y: 0.736), CGPoint(x: 0.229, y: 0.669),
        ], frameAspect: 5.0 / 3)
        let isolated = Rally(start: 4.8, end: 6.6, score: 3, impulseCount: 1,
                             lastImpact: 5.7, detectedImpacts: [5.7])
        let candidates = try await PointDetector.findRallies(
            source, duration: 12, ranges: [], audio: [isolated],
            softImpacts: [2.4, 3.0, 3.6, 5.7, 7.6], table: table
        ) { _ in }
        try check(candidates.count == 1 && candidates[0].start < 2.4 && candidates[0].end > 3.6,
                  "recover quiet timed impacts with players moving and exclude the isolated sound during a pause")
        try check(!candidates[0].visualVerified && !candidates[0].isBoundaryConfirmed,
                  "player movement does not confirm the ball trajectory or score")
    }

    static func checkClipSpeed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("silent.mov")
        let audio = folder.appendingPathComponent("hits.wav")
        let source = folder.appendingPathComponent("source.mp4")
        try await makeVideo(video)
        try makeAudio(audio, hits: [1, 3, 6])
        try await mux(video: video, audio: audio, to: source)
        var clips = [0.0, 2, 5].map { Rally(start: $0, end: $0 + 2, score: 0, impulseCount: 0) }
        clips[1].clipSpeed = .double
        clips[1].framing = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let available = CMTimeRange(start: .zero, duration: CMTime(value: 12, timescale: 1))
        let slices = ClipExporter.slices(clips, within: available)
        try check(slices.map { $0.duration.seconds } == [2, 1, 2], "touching clips retain independent speeds")
        var overlap = clips
        overlap[1].start = 1.5
        try check(ClipExporter.slices(overlap, within: available).map { $0.duration.seconds } == [2, 1, 2],
                  "do not duplicate overlapping frames")
        var board = Scoreboard()
        board.enabled = true
        board.showsPointReasons = true
        board.setWinner(.left, for: clips[1], automatic: false)
        board.setStrokeReview(StrokeReview(stroke: .third, scenario: "擦边得分", position: .backhand),
                              for: clips[1].id, player: .left)
        board.moveAward(for: clips[1], to: 3)
        board.setWinner(.right, for: clips[2], automatic: false)
        board.moveAward(for: clips[2], to: 6)
        let awards = board.awards
        try check(board.timeline(slices: slices).map(\.time) == [0, 2.5, 4], "scaled score times")
        try check(board.pointReasonCues(slices: slices).first?.start == 2.5, "scaled reason time")
        let movie = folder.appendingPathComponent("mixed.mp4")
        try await ClipExporter.export(clips, source: source, to: movie, scoreboard: board) { _ in }
        let asset = AVURLAsset(url: movie)
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first else { throw TestFailure("missing track") }
            let range = try await track.load(.timeRange)
            try check(abs(range.end.seconds - 5) < 0.1, "mixed-speed track length: \(range.end.seconds)")
        }
        try check(awards == board.awards && awards.map(\.time) == [3, 6], "manual times stay on source clock")
        print("PASS: mixed speed, framing, score and reason timing, video and audio")
    }

    static func checkGIFSpeed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.mov")
        try await makeVideo(source)
        let range = AnalysisRange(start: 1, end: 2.5)
        let crop = FrameCrop(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), aspect: .free)
        for speed in ClipSpeed.allCases {
            let file = dir.appendingPathComponent("clip-\(speed.rawValue).gif")
            try await ClipExporter.exportGIF(range, source: source, to: file, crop: crop, turns: 0,
                                             speed: speed) { _ in }
            guard let gif = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let first = CGImageSourceCreateImageAtIndex(gif, 0, nil) else { throw TestFailure("GIF readback") }
            try check(first.width == 160 && first.height == 96, "GIF keeps crop size")
            let count = CGImageSourceGetCount(gif)
            var duration = 0.0
            for index in 0..<count {
                let properties = CGImageSourceCopyPropertiesAtIndex(gif, index, nil) as? [String: Any]
                let times = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                duration += times?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? 0
            }
            try check(abs(duration - range.duration / speed.rawValue) < 0.011, "GIF duration follows preview speed")
            print("GIF \(speed.label) · \(first.width)×\(first.height) · \(count) frames · \(duration) s")
        }
    }

    static func makeVideo(_ url: URL, trackable: Bool = false, rotated: Bool = false,
                          visualServes: Bool = false, playerMovement: Bool = false) async throws {
        let width = trackable ? 480 : 320
        let height = trackable ? 288 : 192
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        if rotated {
            input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else {
            throw TestFailure("start fixture video: \(String(describing: writer.error))")
        }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw TestFailure("fixture pixel buffer pool") }
        for frame in 0..<360 {
            while !input.isReadyForMoreMediaData {
                try check(writer.status == .writing, "fixture video writer stopped")
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixel: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
            guard let pixel else { throw TestFailure("fixture pixel buffer") }
            CVPixelBufferLockBaseAddress(pixel, [])
            if let address = CVPixelBufferGetBaseAddress(pixel) {
                let bytes = address.assumingMemoryBound(to: UInt8.self)
                let stride = CVPixelBufferGetBytesPerRow(pixel)
                let seconds = Double(frame) / 30
                let point = visualServes ? serveFixturePoint(at: seconds) :
                    (seconds >= 1 && seconds <= 1.64
                        ? CGPoint(x: 0.20 + (seconds - 1) * 1.12, y: 0.58 - abs(seconds - 1.4) * 0.50)
                        : nil)
                let moving = point != nil
                let xTrack = point?.x ?? 0
                let yTrack = point?.y ?? 0
                let ballX = trackable ? Int(xTrack * Double(width)) : 14 + frame % 132
                let ballY = trackable ? Int(yTrack * Double(height)) : 39 + Int(19 * sin(Double(frame) * 0.045))
                let movePlayers = playerMovement && ((2...4.1).contains(seconds) || (7...9.1).contains(seconds))
                let playerShift = movePlayers && (frame / 3).isMultiple(of: 2) ? 26 : 0
                for y in 0..<height {
                    for x in 0..<width {
                        let color: (UInt8, UInt8, UInt8)
                        let artX = trackable ? x : x / 2
                        let artY = trackable ? y : y / 2
                        let distance = (artX - ballX) * (artX - ballX) + (artY - ballY) * (artY - ballY)
                        if trackable {
                            if playerMovement && y > 117 && y < 235 &&
                                ((x > 38 + playerShift && x < 77 + playerShift) ||
                                 (x > 284 + playerShift && x < 324 + playerShift)) {
                                color = (150, 144, 147)
                            } else if !playerMovement && moving && distance <= 5 {
                                color = (255, 255, 255)
                            } else if x > 106 && x < 369 && y > 126 && y < 190 {
                                color = (120, 95, 25)
                            } else {
                                color = (66, 82, 69)
                            }
                        } else if distance <= 22 {
                            color = (30, 151, 255)
                        } else if artX == 79 || artX == 80 || artY == 24 || artY == 71 {
                            color = (255, 248, 230)
                        } else if artY > 24 && artY < 71 {
                            color = (199, 139, 39)
                        } else {
                            color = (135, 176, 93)
                        }
                        let index = y * stride + x * 4
                        bytes[index] = color.0
                        bytes[index + 1] = color.1
                        bytes[index + 2] = color.2
                        bytes[index + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel, [])
            try check(adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)),
                      "append fixture frame")
        }
        input.markAsFinished()
        await writer.finishWriting()
        try check(writer.status == .completed, "finish fixture video")
    }

    private static func serveFixturePoint(at seconds: Double) -> CGPoint? {
        let offset = seconds < 5 ? seconds - 2.2 : seconds - 5.6
        let path: [(Double, CGFloat, CGFloat)] = [
            (0.00, 0.145, 0.535), (0.17, 0.150, 0.480), (0.32, 0.160, 0.420),
            (0.46, 0.170, 0.475), (0.55, 0.210, 0.515), (0.67, 0.310, 0.560),
            (0.78, 0.460, 0.485), (0.94, 0.620, 0.550), (1.03, 0.690, 0.600),
            (1.12, 0.765, 0.555), (1.35, 0.940, 0.440),
        ]
        for (a, b) in zip(path, path.dropFirst()) where a.0 <= offset && offset < b.0 {
            let fraction = (offset - a.0) / (b.0 - a.0)
            return CGPoint(x: a.1 + (b.1 - a.1) * fraction, y: a.2 + (b.2 - a.2) * fraction)
        }
        return nil
    }

    static func makeAudio(_ url: URL,
                          hits: [Double] = [1.20, 1.68, 2.15, 2.62, 3.18, 6.10, 6.50, 7.05, 7.52, 8.0, 8.50, 8.88]) throws {
        let sampleRate = 16_000
        var samples = [Int16](repeating: 0, count: sampleRate * 12)
        for hit in hits {
            let start = Int(hit * Double(sampleRate))
            for index in 0..<108 {
                let decay = exp(-Double(index) / 25)
                samples[start + index] = Int16(20_000 * decay * sin(Double(index) * 1.27))
            }
        }

        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + samples.count * 2))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(samples.count * 2))
        for sample in samples { append(sample) }
        try wav.write(to: url)
    }

    static func mux(video: URL, audio: URL, to result: URL) async throws {
        let composition = AVMutableComposition()
        let length = CMTimeRange(start: .zero, duration: CMTime(value: 12, timescale: 1))
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        defer { withExtendedLifetime((videoAsset, audioAsset)) {} }
        for (asset, type) in [(videoAsset, AVMediaType.video), (audioAsset, AVMediaType.audio)] {
            guard let input = try await asset.loadTracks(withMediaType: type).first,
                  let output = composition.addMutableTrack(withMediaType: type,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw TestFailure("fixture track")
            }
            try output.insertTimeRange(length, of: input, at: .zero)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw TestFailure("fixture exporter")
        }
        try await exporter.export(to: result, as: .mp4)
    }
}

private struct TestFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

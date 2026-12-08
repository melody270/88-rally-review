import AVFoundation
import Foundation

@main
struct MediaSmoke {
    static func main() async throws {
        try checkObliqueTable()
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
        try check(rallyBoard.score(at: 2.79) == MatchScore() && rallyBoard.score(at: 2.95).left == 1,
                  "the displayed score keeps the previous count until the ball ends")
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
                                      crop: shareCrop, highQualityBoard: true, analysisCards: [sourceFrame]) { _ in }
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

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message) }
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
        let clips = PointDetector.combineRallies(signals: signals, audio: [],
                                               scope: AnalysisRange(start: 0, end: 5))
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
            try check(clip.pointTime == point && clip.defaultScoreTime > point,
                      "the score changes after the inferred finish, while the reaction is still playing")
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
            let clip = PointDetector.combineRallies(signals: signals, audio: [], scope: scope).first
            try check(clip?.suggestedLossStage == stage && clip?.lossStage == nil, "loss stage is suggested from continuous alternating strokes")
        }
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

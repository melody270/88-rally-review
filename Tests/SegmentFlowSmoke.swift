import Foundation

@main
struct SegmentFlowSmoke {
    @MainActor static func main() throws {
        try checkFriendlyGames()
        try checkResultApproval()
        try checkThirdBall()
        checkListScope()
        var board = Scoreboard(format: .raceTo60)
        board.games = [GameMark(start: 0), GameMark(start: 10, resumePoints: GamePoints(left: 42, right: 34))]
        let segment = board.games[1].id
        var clips: [Rally] = []
        for (i, point) in "RRLRLLLLRRLLRLRRLL".enumerated() {
            let start = Double(12 + i * 2)
            let clip = Rally(start: start, end: start + 1, score: 0, impulseCount: 1)
            board.setWinner(point == "L" ? .left : .right, for: clip, automatic: false)
            clips.append(clip)
        }
        let replay = Rally(start: 15, end: 15.8, score: 0, impulseCount: 1)
        board.markServiceLet(replay)
        clips.append(replay)
        try verify(board, clips, segment)
        let whole = MatchAnalysis(board: board, rallies: clips, games: board.games)
        precondition(whole.gameFlows[segment]?.phases[.late]?.total == 18, "keep cumulative thresholds for match")
        board.format = .raceTo100
        try verify(board, clips, segment)
        board.format = .singleGame
        let regular = MatchAnalysis(board: board, rallies: clips, games: board.games, game: segment)
        precondition(regular.gameFlows[segment]?.phases[.opening]?.total == 6)
        precondition(regular.gameFlows[segment]?.phases[.late]?.total == 4)
        print("Segment and whole-match checks passed")
    }

    @MainActor static func checkListScope() {
        var board = Scoreboard(format: .friendly, onlyConfirmedPoints: true)
        board.games = [GameMark(start: 0), GameMark(start: 30), GameMark(start: 60)]
        board.games[0].openingServer = .right
        board.games[2].openingServer = .left
        let clips = [1.0, 6, 32, 61, 66].map {
            Rally(start: $0, end: $0 + 3, score: 1, impulseCount: 3, boundariesConfirmed: true)
        }
        for (index, clip) in clips.enumerated() {
            board.setWinner(index < 3 ? .right : .left, for: clip, automatic: false)
        }
        let scoped = RallyListScope(board: board, rallies: clips, gameIDs: [60, 0])
        precondition(scoped.rows.map(\.number) == [1, 2, 1, 2])
        precondition(scoped.rows.map { $0.rally.id } == [0, 1, 3, 4].map { clips[$0].id })
        precondition(scoped.turns[clips[2].id] == nil)
        let filtered = scoped.rows.filter { scoped.turns[$0.rally.id]?.player == .left }
        precondition(filtered.map { $0.rally.id } == [clips[3].id, clips[4].id])
        let scores = RallyListScores(board: board, rallies: clips, game: board.games[0])
        precondition(scores.after(clips[1]) == GamePoints(left: 0, right: 2))
        precondition(scores.after(clips[4]) == GamePoints(left: 2, right: 0))
        precondition(RallyListScope(board: board, rallies: clips, gameIDs: []).rows.isEmpty)
        precondition(RallyListScope(board: board, rallies: clips, gameIDs: nil).rows.map(\.number) == [1,2,3,4,5])
    }

    @MainActor static func checkThirdBall() throws {
        var board = Scoreboard(format: .friendly, onlyConfirmedPoints: true)
        board.games = [GameMark(start: 0), GameMark(start: 50)]
        board.games[0].openingServer = .right
        board.games[1].openingServer = .right
        var rallies: [Rally] = []
        for index in 0..<8 {
            let start = Double(index * 4 + (index >= 5 ? 50 : 0) + 1)
            var clip = Rally(start: start, end: start + 2, score: 1, impulseCount: 3, boundariesConfirmed: true)
            clip.serverOverride = index == 7 ? .left : .right
            board.setWinner(.left, for: clip, automatic: false)
            rallies.append(clip)
        }
        let before = MatchAnalysis(board: board, rallies: rallies, games: board.games)
        let initial = before.thirdBall[.right]!
        precondition(initial.percentage == nil && initial.attempts == 0 && initial.queue.count == 7)
        board.setStrokeReview(StrokeReview(stroke: .third, scenario: "拉球失误", position: .forehand), for: rallies[0].id, player: .right)
        board.setStrokeReview(StrokeReview(stroke: .third, scenario: "防守失误", position: .backhand), for: rallies[1].id, player: .right)
        let auto = MatchAnalysis(board: board, rallies: rallies, games: board.games).thirdBall[.right]!
        precondition(auto.attempts == 1 && auto.missed == [rallies[0].id] && auto.estimated == 1)
        precondition(auto.at(.forehand).attempts == 1 && auto.at(.backhand).attempts == 0)
        var longBoard = board
        let later = StrokeReview(stroke: .later, scenario: "拉球失误", position: .backhand)
        for i in 2...7 {
            longBoard.setStrokeReview(later, for: rallies[i].id, player: .right, inferred: i == 6)
        }
        longBoard.setStrokeReview(StrokeReview(stroke: .third, scenario: "搓球失误"), for: rallies[3].id, player: .right)
        longBoard.setStrokeReview(StrokeReview(stroke: .later, scenario: "拉球得分"), for: rallies[3].id, player: .left)
        // A push on the final stroke says nothing about the third stroke.
        longBoard.setStrokeReview(StrokeReview(stroke: .later, scenario: "搓球失误"), for: rallies[4].id, player: .right)
        longBoard.setInitiative(InitiativeReview(thirdBall: .passed), for: rallies[5].id)
        let extended = MatchAnalysis(board: longBoard, rallies: rallies, games: board.games)
        let serving = extended.thirdBall[.right]!
        precondition(serving.extendedLanded == [rallies[2].id, rallies[4].id])
        precondition(serving.attempts == 3 && serving.landed.count == 2 && serving.estimated == 3)
        precondition(serving.at(.backhand).attempts == 0 && serving.at(.forehand).attempts == 1)
        precondition(extended.thirdBall[.left]?.extendedLanded == [rallies[7].id])
        for outcome in InitiativeReview.Landing.allCases {
            longBoard.setInitiative(InitiativeReview(landing: .init(server: .right, outcome: outcome)), for: rallies[2].id)
            let updated = MatchAnalysis(board: longBoard, rallies: rallies, games: board.games).thirdBall[.right]!
            precondition(updated.extendedLanded == [rallies[4].id])
            precondition(updated.samples.first { $0.id == rallies[2].id }?.outcome == outcome)
        }
        let outcomes: [InitiativeReview.Landing] = [.landed, .missed, .unclear, .didNotAttack, .missed, .missed, .landed, .landed]
        for (clip, outcome) in zip(rallies, outcomes) {
            var review = InitiativeReview()
            review.landing = .init(server: clip.serverOverride!, outcome: outcome)
            board.setInitiative(review, for: clip.id)
        }
        let decoded = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        let report = MatchAnalysis(board: decoded, rallies: rallies, games: board.games)
        let metric = report.thirdBall[.right]!
        precondition(report.players[.right]?.points == 0 && metric.landed.count == 2)
        precondition(metric.estimated == 0 && metric.attempts == 5 && metric.percentage == 40 && metric.nextTen == 4)
        precondition(report.thirdBall[.left]?.attempts == 1 && metric.queue.count == 0)
        let first = MatchAnalysis(board: decoded, rallies: rallies, games: board.games, game: 0)
        precondition(first.thirdBall[.right]?.attempts == 3 && first.thirdBall[.right]?.nextTen == 5)
        print("Third-ball landing: lost rallies still count, 2/5, scoped games and Codable passed")
    }

    @MainActor static func checkResultApproval() throws {
        var board = Scoreboard(format: .bestOfThree, onlyConfirmedPoints: true)
        board.games = [GameMark(start: 0)]
        let point = Rally(start: 1, end: 3, score: 1, impulseCount: 3, boundariesConfirmed: true)
        let extra = Rally(start: 5, end: 7, score: 1, impulseCount: 3)
        let clips = [point, extra]
        board.setWinner(.right, for: point, automatic: false)
        let before = board.awards
        func report(_ rallies: [Rally]) -> MatchAnalysis {
            MatchAnalysis(board: board, rallies: rallies, games: board.games)
        }
        let offered = report(clips).result.games[0]
        precondition(offered.needsReview && offered.approval?.candidates == [extra.id])
        board.games[0].approvedResult = offered.approval
        let saved = try JSONEncoder().encode(board)
        board = try JSONDecoder().decode(Scoreboard.self, from: saved)
        let accepted = report(clips)
        precondition(accepted.result.games[0].approved && accepted.result.games[0].winner == .right)
        precondition(accepted.result.wins.right == 1 && accepted.pending == 0 && accepted.points == 1)
        precondition(board.awards == before && !board.isNonPoint(extra))
        var real = extra
        real.boundariesConfirmed = true
        let unresolved = report([point, real]).result.games[0]
        precondition(unresolved.needsReview && unresolved.approval == nil)
        board.setWinner(.left, for: extra, automatic: true)
        precondition(report(clips).result.games[0].approval == nil)
        board = try JSONDecoder().decode(Scoreboard.self, from: saved)
        board.setWinner(.left, for: point, automatic: false)
        precondition(!report(clips).result.games[0].approved)
        board.games[0].expected = GamePoints(left: 11, right: 8)
        precondition(report(clips).result.games[0].approval == nil)
        board.games[0].expected = nil
        board.format = .raceTo60
        precondition(report(clips).result.games[0].approval == nil)
        print("Game result approval, save/load, pending score and stale decision checks passed")
    }

    @MainActor static func checkFriendlyGames() throws {
        let ordinary = Scoreboard(format: .singleGame)
        precondition(ordinary.swapsEnds(at: 6, score: MatchScore(left: 5)) != ordinary.swapsEnds(at: 0, score: .init()))
        var board = Scoreboard(format: .friendly, onlyConfirmedPoints: true)
        board.games = (0..<12).map { GameMark(start: Double(40 * $0)) }
        board.games[0].openingServer = .right
        var rallies = [Rally]()
        for (index, game) in board.games.enumerated() {
            precondition(board.score(at: game.start) == MatchScore())
            precondition(board.opener(for: game) == (index.isMultiple(of: 2) ? .right : .left))
            for n in 0..<11 {
                let start = game.start + Double(2*n + 1)
                let clip = Rally(start: start, end: start + 1, score: 0, impulseCount: 1)
                rallies.append(clip)
                board.setWinner(.left, for: clip, automatic: false)
            }
            let final = board.score(at: game.start + 30)
            precondition(final == MatchScore(left: 11, right: 0))
            precondition(final.matchWinner(in: .friendly) == nil)
            precondition(board.swapsEnds(at: game.start, score: .init()) == board.swapsEnds(at: game.start + 30, score: final))
        }
        precondition(board.canMarkMultiple && !board.format.showsGames)
        let summary = MatchAnalysis.ResultSummary(board: board, games: board.games, rallies: rallies)
        precondition(summary.winner == nil && !summary.showsWins(board: board))
        precondition(summary.games.count == 12 && summary.games.allSatisfy { $0.winner == .left })
        let single = MatchAnalysis.ResultSummary(board: board, games: board.games, rallies: rallies, selectedGame: 40)
        precondition(single.winner == .left && single.games.count == 1)
        let decoded = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        precondition(decoded == board)
        let saved = board.awards
        precondition(!board.canDivide(at: 41.5, rallies: rallies))
        precondition(board.canDivide(at: 41, rallies: rallies))
        let change = board.gameStartChange(from: 40, to: 43, number: 2, rallies: rallies)!
        precondition(change.moved == [rallies[11].id])
        board.games[1] = change.replacement
        precondition(board.awards == saved && board.score(at: 43) == MatchScore())
        print("Friendly games, boundary protection and round trip passed")
    }

    @MainActor static func verify(_ board: Scoreboard, _ clips: [Rally], _ segment: Double) throws {
        let report = MatchAnalysis(board: board, rallies: clips, games: board.games, game: segment)
        let flow = report.gameFlows[segment]!
        let totals = MatchAnalysis.Phase.allCases.map { flow.phases[$0]?.total ?? 0 }
        print("phase counts", totals)
        precondition(totals == [6, 6, 6], "split by local points")
        precondition(MatchAnalysis.Phase.allCases.map { flow.phases[$0]?.won } == [3, 4, 3])
        precondition(flow.close.total == 6 && flow.close.won == 3)
        precondition(flow.chases[.left]?.before == GamePoints(left: 0, right: 2))
        precondition(flow.conversions.isEmpty)
        let html = report.document(board: board, scope: "本段")
        precondition(html.contains("13–18") && !html.contains("低于 20 分"))
    }
}

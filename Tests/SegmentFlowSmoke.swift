import Foundation

@main
struct SegmentFlowSmoke {
    @MainActor static func main() throws {
        try checkFriendlyGames()
        try checkResultApproval()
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

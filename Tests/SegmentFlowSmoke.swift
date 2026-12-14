import Foundation

@main
struct SegmentFlowSmoke {
    @MainActor static func main() throws {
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

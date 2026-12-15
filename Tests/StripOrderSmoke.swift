import AVFoundation
import Foundation

// Run standalone with the same sources as GameFramingSmoke.
@main struct StripOrderSmoke {
    static func main() throws {
        var board = Scoreboard(format: .raceTo60)
        board.matchKind = .team
        board.enabled = true
        board.position = .topCenter
        board.leftName = "小八队"
        board.rightName = "小黄队"
        board.showsPointReasons = true
        board.games = [GameMark(start: 0), GameMark(start: 10, openingServer: .left), GameMark(start: 30)]
        let a = Rally(start: 11, end: 14, score: 1, impulseCount: 2, boundariesConfirmed: true)
        let b = Rally(start: 15, end: 18, score: 1, impulseCount: 2, boundariesConfirmed: true)
        for clip in [a, b] {
            board.setWinner(.left, for: clip, automatic: false)
            board.setStrokeReview(StrokeReview(stroke: .serve, scenario: "对方接发下网", position: .forehand),
                                  for: clip.id, player: .left)
        }
        board.moveAward(for: b, to: 16.5)
        let original = board
        let service = [Scoreboard.ServiceSpan(start: 17, end: 29, player: .right)]
        func range(_ start: Int, _ end: Int) -> CMTimeRange {
            CMTimeRange(start: CMTime(value: Int64(start), timescale: 1),
                        duration: CMTime(value: Int64(end - start), timescale: 1))
        }
        let score = board.displayScore(at: 19)
        precondition(score.left == 2 && score.right == 0)
        board.toggleStripOrder(in: 10, at: 30)
        precondition(board == original)
        board.toggleStripOrder(in: 10, at: 10)
        precondition(!board.stripIsSwapped(at: 9, score: score))
        precondition(board.stripIsSwapped(at: 19, score: score))
        precondition(!board.stripIsSwapped(at: 30, score: score))
        board.toggleStripOrder(in: 10, at: 20)
        board.toggleStripOrder(in: 10, at: 25)
        let cues = board.timeline(for: [range(18, 32)], service: service)
        precondition(cues.map(\.time) == [0, 2, 7, 11, 12])
        precondition(cues.map(\.swapped) == [true, false, true, true, false])
        precondition(cues.prefix(3).allSatisfy { $0.score == score && $0.server == .right })
        let jumps = board.timeline(for: [range(18, 19), range(21, 22), range(26, 27)], service: service)
        precondition(jumps.map(\.swapped) == [true, false, true] && jumps.map(\.time) == [0, 1, 2])
        precondition(board.awards == original.awards && board.allChanges == original.allChanges)
        precondition(board.pointReasonCues() == original.pointReasonCues())
        precondition(board.swapsEnds(at: 19, score: score) == original.swapsEnds(at: 19, score: score))
        precondition(board.serviceSpans(for: [a,b]).map(\.player) == original.serviceSpans(for: [a,b]).map(\.player))
        let saved = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        precondition(saved == board)
        for time in [25.0, 10, 20] { board.toggleStripOrder(in: 10, at: time) }
        precondition(board == original)
        print("Strip order, score ownership, service, reasons, export and round trip passed")
    }
}

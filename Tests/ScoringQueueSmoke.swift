import Foundation

@main struct ScoringQueueSmoke {
    static func main() {
        var clips = (0..<6).map { i in Rally(start: Double(i) * 5, end: Double(i)*5+4, score: 0, impulseCount: 1) }
        clips[0].boundariesConfirmed = true
        clips[3].included = false
        clips[4].excludedAsDuplicate = true
        var board = Scoreboard(format: .bestOfThree,onlyConfirmedPoints: true)
        board.setWinner(.left, for: clips[0], automatic: false)
        board.setWinner(.right, for: clips[1], automatic: true)
        board.setNonPoint(clips[5], ignored: true)
        let batch = ScoringQueue(clips: clips, board: board)
        precondition(batch.confirmed == [clips[0]] && batch.pending == [clips[1],clips[2]])
        precondition(batch.nonPoints == [clips[5]] && batch.toConfirm == 2)
        precondition(batch.next(after: clips[2].id)?.id == clips[1].id)
        precondition(batch.next(after: clips[0].id)?.id == clips[1].id)
        precondition(batch.next(after: nil)?.id == clips[1].id)
        precondition(batch.number(for: clips[2].id) == 3)
        precondition(ScoringQueue(clips: [],board:board).next(after:nil) == nil)
        let first = clips[2]
        let review = PointSequence.Review(shots: [], ending: nil, reason: "不完整", conflict: false)
        let good = FinalStrokeDetector.Finding(winner: .right, time: 12.2, reason: "下网")
        let opposite = FinalStrokeDetector.Finding(winner: .left, time: 12.2, reason: "未接回")
        func advice(_ detail: FinalStrokeDetector.Finding?, legacy: MatchSide? = nil, source: MatchSide? = nil,
                    veto: Bool = false) -> ScoreAdvice {
            .resolve(id: UUID(), clip: first, review: review, classic: legacy, original: good,
                     detail: detail, source: source, conflict: veto, gap: 1.7, region: nil)
        }
        precondition(!advice(good).corroborated)
        precondition(advice(good, legacy: .right).corroborated)
        precondition(advice(opposite).winner(for: first, board: board) == nil)
        precondition(advice(nil, legacy: .right, veto: true).winner(for: first, board: board) == nil)
        precondition(advice(good, source: .left).winner(for: first, board: board) == nil)
        var adjusted = first
        adjusted.end -= 0.1
        precondition(advice(good).winner(for: adjusted, board: board) == nil)
        print("PASS: 局部和全图不重复计票，冲突、后续回击及剪点变化均拒判")
        print("PASS: 只选已勾选，排除重复与不计分，人工已判无需填写技术标签")
    }
}

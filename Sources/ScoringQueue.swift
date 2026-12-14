import Foundation

/// 单独核对比分。已判得分方即完成该分，得失分技术标注仍可在原编辑器继续。
struct ScoringQueue: Sendable {
    let selected: [Rally]
    let confirmed: [Rally]
    let nonPoints: [Rally]
    let pending: [Rally]
    let toConfirm: Int
    private let numbers: [UUID: Int]

    init(clips: [Rally], board: Scoreboard) {
        numbers = Dictionary(uniqueKeysWithValues: clips.enumerated().map { ($0.element.id, $0.offset + 1) })
        selected = clips.filter { $0.included && !$0.excludedAsDuplicate }
        nonPoints = selected.filter(board.isNonPoint)
        confirmed = selected.filter { !board.isNonPoint($0) && board.isConfirmed($0) }
        pending = selected.filter { !board.isConfirmed($0) }
        toConfirm = pending.count { !$0.isBoundaryConfirmed }
    }

    func number(for id: UUID) -> Int { numbers[id] ?? 0 }

    func next(after id: UUID?) -> Rally? {
        guard let id else { return pending.first }
        return pending.first { number(for: $0.id) > number(for: id) } ?? pending.first
    }
}

/// 以画面方位记录视觉结果，直到用户确认时才按当时的换边状态映射为选手。
struct ScoreAdvice: Codable, Equatable, Sendable {
    let scanID: UUID
    let gap: Double
    let region: SourceScoreRegion?
    let start: Double
    let end: Double
    let visual: MatchSide?
    let sourceWinner: MatchSide?
    let reason: String
    let moment: Double
    let corroborated: Bool
    let conflict: Bool

    func winner(for clip: Rally, board: Scoreboard) -> MatchSide? {
        guard !conflict, clip.start == start, clip.end == end else { return nil }
        let swapped = board.swapsEnds(at: start, score: board.score(at: start))
        let fromVideo = visual.map { swapped ? $0.opposite : $0 }
        if let sourceWinner, let fromVideo, sourceWinner != fromVideo { return nil }
        return fromVideo ?? sourceWinner
    }

    static func resolve(id: UUID, clip: Rally, review: PointSequence.Review, classic: MatchSide?,
                        original: FinalStrokeDetector.Finding?, detail: FinalStrokeDetector.Finding?,
                        source: MatchSide?, conflict: Bool,
                        gap: Double, region: SourceScoreRegion?) -> Self {
        let ending = review.ending
        let candidates = [ending?.winner, classic, original?.winner, detail?.winner].compactMap { $0 }
        let different = Set(candidates).count > 1
        let veto = conflict || review.conflict || different
        let result = veto ? nil : candidates.first
        let reason: String
        if conflict { reason = "末板之后仍有回击线索，请核对结束位置。" }
        else if review.conflict { reason = review.reason }
        else if different { reason = "逐板球路与末板追踪判断不一致，请回看。" }
        else if ending != nil { reason = review.reason }
        else if let detail { reason = "局部复查：" + detail.reason }
        else if let original { reason = original.reason }
        else if classic != nil { reason = "末段追踪到落台、越过端线，未见回击。" }
        else if source != nil { reason = "原片比分发生变化，尚无明确的末板证据。" }
        else { reason = review.reason }
        let time = ending?.time ?? detail?.time ?? original?.time ?? review.shots.last?.last ?? clip.pointTime
        // 同一白球模型的两次裁切不能算独立证据。逐板事件须在时间上也与末板吻合。
        let timedMatch = [original, detail].compactMap { $0 }.contains { finding in
            guard let ending else { return false }
            return abs(finding.time - ending.time) <= 0.20
        }
        let agrees = result != nil && (source != nil || timedMatch ||
            (classic != nil && (detail != nil || original != nil || ending != nil)))
        return Self(scanID: id, gap: gap, region: region, start: clip.start, end: clip.end, visual: result, sourceWinner: source,
                    reason: reason, moment: min(clip.end,max(clip.start,time)), corroborated: agrees, conflict: veto)
    }
}

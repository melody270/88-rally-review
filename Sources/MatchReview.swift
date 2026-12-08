import Foundation

struct MatchReviewReceipt: Codable, Equatable {
    let games: [Double]
    let added: [UUID]
    let usedSourceScore: Bool
    let sourceScoreFailed: Bool
    var ranges: [AnalysisRange]?
    var checked: [UUID]?
}

enum MatchPointEvidence: Equatable {
    case agreed(MatchSide)
    case visual(MatchSide)
    case source(MatchSide)
    case conflict
    case unclear

    init(visual: MatchSide?, source: MatchSide?) {
        switch (visual, source) {
        case let (visual?, source?): self = visual == source ? .agreed(visual) : .conflict
        case let (side?, nil): self = .visual(side)
        case let (nil, side?): self = .source(side)
        case (nil, nil): self = .unclear
        }
    }
}

struct MatchReviewGame: Identifiable {
    var id: Double { game.id }
    let game: GameMark
    let candidates: Int
    let pendingCuts: [Rally]
    var unconfirmedCuts: Int { pendingCuts.count }
    let findings: [CoverageFinding]
    let pendingPoints: [Rally]
    let agreed: [Rally]
    let conflicts: [Rally]
    let checkedScore: GamePoints
    let serviceConflicts: Int
}

enum MatchVideoReview {
    struct Plan: Sendable {
        let source: URL
        let duration: Double
        let table: TableCorners
        let ranges: [AnalysisRange]
        let gaps: [AnalysisRange]
        let board: Scoreboard
        let existing: [Rally]
        let sensitivity: Double
        let rallyGap: Double
        let rejected: [RejectedRally]
    }

    struct RejectedRally: Sendable {
        let range: AnalysisRange
        let point: Double
    }

    struct Result: Sendable {
        let candidates: [Rally]
        let reviews: [UUID: RallyReviewSuggestion]
        let sourceScoreFailed: Bool
    }

    static func run(_ plan: Plan, progress: @escaping @Sendable (String, Double) async -> Void) async throws -> Result {
        let board = plan.board
        let hasScore = board.sourceRegion != nil
        let stage2End = hasScore ? 0.81 : 1
        let coverageEnd = 0.56
        var clips: [Rally] = []
        if !plan.gaps.isEmpty {
            await progress("检查回合和开局", 0)
            let audio: RallyDetector.AudioEvidence
            do {
                audio = try await RallyDetector.analyzeEvidence(plan.source, duration: plan.duration,
                                                                sensitivity: plan.sensitivity, ranges: plan.gaps,
                                                                rallyGap: plan.rallyGap, gameStarts: board.gameStarts) {
                    await progress("检查回合和开局", $0 * 0.12)
                }
            } catch MediaError.noAudio { audio = .init() }
            let detected = try await PointDetector.findRallies(plan.source, duration: plan.duration, ranges: plan.gaps,
                                                              audio: audio.rallies, softImpacts: audio.softImpacts,
                                                              table: plan.table, gameStarts: board.gameStarts,
                                                              openingServes: board.games.compactMap(\.openingServeTime),
                                                              rallyGap: plan.rallyGap, checkingShortRallies: true,
                                                              addIsolatedExchanges: true, turns: board.turns) {
                await progress("检查回合和开局", 0.12 + $0 * (coverageEnd - 0.12))
            }
            clips = draftCandidates(detected, existing: plan.existing, in: plan.gaps, rejected: plan.rejected)
        }
        try Task.checkCancellation()
        let combined = (plan.existing + clips).sorted { $0.start < $1.start }
        let eligible = combined.filter { clip in
            !clip.excludedAsDuplicate && !board.isNonPoint(clip) &&
                plan.ranges.contains { $0.start <= clip.pointTime && clip.pointTime < $0.end }
        }
        await progress("核对回合末尾", coverageEnd)
        var reviews = try await PointDetector.reviewConfirmedRallies(plan.source, rallies: eligible,
                                                                      table: plan.table, turns: board.turns) {
            await progress("核对回合末尾", coverageEnd + (stage2End - coverageEnd) * $0)
        }
        var sourceScoreFailed = false
        if hasScore && !eligible.isEmpty {
            await progress("交叉核对原片比分", stage2End)
            do {
                let reads = try await SourceScoreReader.scan(plan.source, board: board, rallies: combined,
                                                             duration: plan.duration, only: Set(eligible.map(\.id))) {
                    await progress("交叉核对原片比分", stage2End + (1 - stage2End) * $0)
                }
                for (id, winner) in reads { reviews[id]?.sourceWinner = winner }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                sourceScoreFailed = true
            }
        }
        try Task.checkCancellation()
        await progress("整理待核对回合", 1)
        return Result(candidates: clips, reviews: reviews, sourceScoreFailed: sourceScoreFailed)
    }

    static func draftCandidates(_ detected: [Rally], existing: [Rally], in gaps: [AnalysisRange],
                                rejected: [RejectedRally]) -> [Rally] {
        var result: [Rally] = []
        for var clip in detected.sorted(by: { $0.start < $1.start }) {
            let point = clip.pointTime
            guard let gap = gaps.first(where: { $0.start <= point && point < $0.end }),
                  !rejected.contains(where: { rejection in
                      abs(rejection.point - point) <= 0.45 &&
                          min(rejection.range.end, clip.endWithoutReaction) - max(rejection.range.start, clip.start) >=
                          (clip.endWithoutReaction - clip.start) * 0.70
                  }) else { continue }
            clip.start = max(clip.start, gap.start)
            clip.end = min(clip.end, gap.end)
            guard clip.duration >= Rally.minimumLength, clip.start < point, point < clip.end,
                  !existing.contains(where: { !$0.excludedAsDuplicate && $0.start < clip.end - 0.001 && clip.start < $0.end - 0.001 }),
                  !result.contains(where: {
                      abs($0.pointTime - point) < 0.5 || ($0.start < clip.end - 0.001 && clip.start < $0.end - 0.001)
                  }) else { continue }
            clip.included = false
            result.append(clip)
        }
        return result
    }
}

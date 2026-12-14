import Foundation

struct MatchReviewReceipt: Codable, Equatable {
    let games: [Double]
    let added: [UUID]
    let usedSourceScore: Bool
    let sourceScoreFailed: Bool
    var ranges: [AnalysisRange]?
    var checked: [UUID]?
    var filled: [UUID]?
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
    static let title = "自动剪辑+复盘"

    struct Plan: Sendable {
        let source: URL
        let duration: Double
        let table: TableCorners
        let ranges: [AnalysisRange]
        let board: Scoreboard
        let rallies: [Rally]
    }

    struct Result: Sendable {
        let reviews: [UUID: RallyReviewSuggestion]
        let sourceScoreFailed: Bool
    }

    static func run(_ plan: Plan, progress: @escaping @Sendable (String, Double) async -> Void) async throws -> Result {
        let board = plan.board
        let hasScore = board.sourceRegion != nil
        let stage2End = hasScore ? 0.70 : 1
        let eligible = plan.rallies.filter { clip in
            !clip.excludedAsDuplicate && !board.isConfirmed(clip) &&
                plan.ranges.contains { $0.start <= clip.pointTime && clip.pointTime < $0.end }
        }
        await progress("核对回合末尾", 0)
        var reviews = try await PointDetector.reviewConfirmedRallies(plan.source, rallies: eligible,
                                                                      table: plan.table, turns: board.turns, automaticReview: true) {
            await progress("核对回合末尾", stage2End * $0)
        }
        var sourceScoreFailed = false
        if hasScore && !eligible.isEmpty {
            await progress("交叉核对原片比分", stage2End)
            do {
                let reads = try await SourceScoreReader.scan(plan.source, board: board, rallies: plan.rallies,
                                                             duration: plan.duration, ranges: plan.ranges, only: Set(eligible.map(\.id))) {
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
        return Result(reviews: reviews, sourceScoreFailed: sourceScoreFailed)
    }
}

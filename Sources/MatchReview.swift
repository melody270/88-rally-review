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

extension RallyReviewSuggestion {
    // Compare the high resolution terminal trace with the original full-rally
    // pass. A stray net contact during retrieval is not the end of a point.
    @discardableResult
    mutating func checkFinalExchange(_ clip: Rally, flights: [EndingFlight], events: [TimelineEvent]) -> Bool {
        guard restart == nil, let time = ending?.time ?? finish else { return false }
        let tracks = EndingFlight.coalesced(flights.filter {
            clip.start <= $0.start && $0.end <= clip.end
        }).filter { $0.end - $0.start >= 0.18 }
        guard !tracks.isEmpty else { return false }
        let prior = tracks.filter { $0.start < time }
        let later = tracks.contains { $0.start > time + 0.12 }
        let isolated = prior.last.map { time - $0.end > 1.35 } ?? false
        let separated = zip(prior, prior.dropFirst()).contains { $1.start - $0.end > 1.5 }
        let continued = events.contains { $0.status == .observed && $0.kind == .crossing &&
            time + 0.22 < $0.time && $0.time < clip.endWithoutReaction }
        // An excluded crossing alone is inconclusive. A later landing and
        // exit on the table together indicate that the point was still live.
        let laterLanding = events.contains { bounce in
            bounce.kind == .bounce && bounce.status == .observed && bounce.time > time + 0.25 &&
            bounce.time < clip.endWithoutReaction && events.contains {
                $0.kind == .tableExit && $0.status == .observed && (0...0.35).contains($0.time - bounce.time)
            }
        }
        if later || isolated || separated || continued || laterLanding {
            winnerEnd = nil
            finish = nil
            ending = nil
            verifiedNet = nil
            return false
        }
        guard var terminal = ending, terminal.kind == .unreturned,
              winnerEnd == terminal.winner, prior.count >= 3,
              let first = prior.first, let last = prior.last, last.from == terminal.hitter,
              abs(time - last.end) <= 0.35, abs(time - clip.pointTime) <= 0.45,
              clip.end - time >= 0.45, first.start - clip.start <= 3,
              clip.reconstruction?.requiresReview != true, clip.reconstruction?.trajectoryGaps?.isEmpty != false,
              zip(prior, prior.dropFirst()).allSatisfy({ a, b in
                  a.from != b.from && (0.22...1.25).contains(b.start - a.start) &&
                  (-0.04...0.85).contains(b.start - a.end)
              }),
              events.contains(where: { $0.status == .observed && $0.kind == .bounce &&
                  $0.side == last.from.opposite && last.start <= $0.time && $0.time <= time &&
                  abs($0.time - last.end) <= 0.25 }),
              !events.contains(where: { $0.status == .excluded || $0.kind == .serviceLet ||
                  ($0.time > time && $0.followedByReturn == true) }),
              terminal.strokes == nil || terminal.strokes == prior.count,
              terminal.server == nil || terminal.server == first.from,
              observedServer == nil || observedServer == first.from else { return false }
        terminal.server = first.from
        terminal.strokes = prior.count
        ending = terminal
        return true
    }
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

import Foundation

/// Run with an earlier project and a copy with reviewed cuts for the same footage.
/// Both files stay untouched. Counts measure agreement with the reviewed time ranges.
@main @MainActor
struct ReviewRegression {
    private struct Reference: Decodable {
        struct Edit: Decodable {
            let ranges: [AnalysisRange]?
            let rallies: [Rally]
            let scoreboard: Scoreboard
            let lastAnalysisUsedVideo: Bool?
        }
        let source: URL
        let edit: Edit
    }

    private struct Metrics {
        let paired: Int
        let precise: Int
        let diagnostics: [String]
        let predicted: Int
        let reviewed: Int
        let missed: Int
        let unmatched: Int
        let combined: Int
        let shortStarts: Int
        let shortEnds: Int

        init(_ candidates: [AnalysisRange], reference: [Rally]) {
            func overlap(_ range: AnalysisRange, _ clip: Rally) -> Double {
                max(0, min(range.end, clip.end) - max(range.start, clip.start))
            }
            // Count each reviewed point and each prediction at most once.
            // An oversized cut spanning several points cannot claim them all.
            let expected = reference.sorted { $0.start < $1.start }
            let sorted = candidates.sorted { $0.start < $1.start }
            struct Alignment {
                var count = 0
                var quality = 0.0
                var pairs: [(Int, Int)] = []

                func beats(_ other: Self) -> Bool {
                    count != other.count ? count > other.count : quality > other.quality
                }
            }
            var best = Array(repeating: Alignment(), count: expected.count + 1)
            for (j, range) in sorted.enumerated() {
                let previous = best
                for (i, clip) in expected.enumerated() {
                    let span = max(clip.end, range.end) - min(clip.start, range.start)
                    if best[i].beats(best[i + 1]) { best[i + 1] = best[i] }
                    let quality = span > 0 ? overlap(range, clip) / span : 0
                    guard quality >= 0.5 else { continue }
                    var option = previous[i]
                    option.count += 1
                    option.quality += quality
                    if option.beats(best[i + 1]) {
                        option.pairs.append((i, j))
                        best[i + 1] = option
                    }
                }
            }
            let pairs = best[expected.count].pairs
            paired = pairs.count
            let byPoint = Dictionary(uniqueKeysWithValues: pairs)
            let used = Set(pairs.map { $0.1 })
            var rows: [String] = []
            var close = 0
            for (i, clip) in expected.enumerated() {
                let stamp = String(format: "#%d %.2f–%.2f", i + 1, clip.start, clip.end)
                if let j = byPoint[i] {
                    let a = sorted[j].start - clip.start, b = sorted[j].end - clip.end
                    if abs(a) <= 1 && abs(b) <= 1 { close += 1 }
                    else { rows.append(stamp + String(format: " start %+.2fs end %+.2fs", a, b)) }
                } else {
                    rows.append(stamp + (sorted.contains { overlap($0, clip) >= 0.6 } ? " offset or merged" : " missing"))
                }
            }
            for (j, range) in sorted.enumerated() where !used.contains(j) {
                let kind = expected.contains { overlap(range, $0) >= 0.6 } ? "overlap or split" : "extra"
                rows.append(String(format: "%.2f–%.2f ", range.start, range.end) + kind)
            }
            precise = close
            diagnostics = rows
            predicted = candidates.count
            reviewed = expected.count
            let byCandidate = candidates.map { range in
                reference.indices.filter { index in
                    let clip = reference[index]
                    return overlap(range, clip) >= clip.duration * 0.55
                }
            }
            missed = reference.count - Set(byCandidate.flatMap { $0 }).count
            unmatched = byCandidate.count { $0.isEmpty }
            combined = byCandidate.count { $0.count > 1 }
            var starts = 0
            var ends = 0
            for index in reference.indices {
                let clip = reference[index]
                guard let range = candidates.indices.filter({ byCandidate[$0] == [index] })
                    .map({ candidates[$0] }).max(by: { overlap($0, clip) < overlap($1, clip) }) else { continue }
                if range.start - clip.start >= 0.75 { starts += 1 }
                if clip.end - range.end >= 0.5 { ends += 1 }
            }
            shortStarts = starts
            shortEnds = ends
        }

        var summary: String {
            "IoU >= 0.50: precision \(paired)/\(predicted), recall \(paired)/\(reviewed); " +
            "missed \(missed), unmatched \(unmatched), combined \(combined), short starts \(shortStarts), short ends \(shortEnds)"
        }
    }

    static func main() async throws {
        let oneClick = CommandLine.arguments.contains("--one-click")
        let compareOnly = CommandLine.arguments.contains("--compare-only")
        let paths = CommandLine.arguments.dropFirst().filter { $0 != "--one-click" && $0 != "--compare-only" }
        guard paths.count == 2, !oneClick || !compareOnly else {
            print("Usage: review-regression [--one-click | --compare-only] earlier.rallyproject reviewed.rallyproject")
            return
        }
        let input = URL(fileURLWithPath: paths[0])
        let reviewed = URL(fileURLWithPath: paths[1])
        let decoder = JSONDecoder()
        let original = try decoder.decode(Reference.self, from: Data(contentsOf: input))
        let reference = try decoder.decode(Reference.self, from: Data(contentsOf: reviewed))
        guard original.source.standardizedFileURL == reference.source.standardizedFileURL else {
            throw Failure("The projects refer to different source videos.")
        }
        if compareOnly {
            guard original.edit.ranges == reference.edit.ranges else {
                throw Failure("The projects cover different time ranges.")
            }
            let cuts = original.edit.rallies.filter {
                !$0.excludedAsDuplicate && !original.edit.scoreboard.isNonPoint($0)
            }.map { AnalysisRange(start: $0.start, end: $0.end) }
            let points = reference.edit.rallies.filter {
                reference.edit.scoreboard.isConfirmed($0) && !reference.edit.scoreboard.isNonPoint($0)
            }
            guard !points.isEmpty else { throw Failure("No confirmed points to compare.") }
            let metrics = Metrics(cuts, reference: points)
            print(metrics.summary)
            print("Both boundaries within 1 second on matched points: \(metrics.precise)/\(metrics.reviewed)")
            for row in metrics.diagnostics { print(row) }
            return
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appending(path: "scan.rallyproject")
        try FileManager.default.copyItem(at: input, to: copy)
        let model = StudioModel(recoveryURL: directory.appending(path: "recovery.rallyproject"))
        model.openProject(copy)
        try await wait(model, for: .seconds(40)) { model.showingEditor && model.playbackReady }
        guard model.scoringTable != nil else { throw Failure("The scan project needs a saved table calibration.") }

        let scoreboard = model.scoreboard
        let originalRallies = model.rallies
        let protected = originalRallies.filter { !model.canRepairCoverage($0) }
        if oneClick {
            model.requestMatchReview()
            try await wait(model, for: .seconds(600)) { model.operation == nil }
            guard model.matchReview != nil else { throw Failure("One-click review did not publish a result.") }
        }
        for game in model.selectedGames {
            let scopes = model.selectedSpans(for: game)
            let expected = reference.edit.rallies.filter { rally in
                rally.isBoundaryConfirmed && !rally.excludedAsDuplicate &&
                    scopes.contains { $0.start <= rally.pointTime && rally.pointTime < $0.end }
            }
            let originalCuts = originalRallies.filter {
                scoreboard.gameID(at: $0.pointTime) == game.id && !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0)
            }
                .map { AnalysisRange(start: $0.start, end: $0.end) }
            if !oneClick {
                model.scanCoverage(for: game)
                try await wait(model, for: .seconds(600)) { model.operation == nil }
            }
            let findings = model.coverageFindings(for: game, audit: model.audit(for: game))
            let recovered = findings.filter { $0.kind == .recovered }.map(\.range)
            let restarts = findings.count { $0.kind == .restart }
            let preparation = findings.count { $0.kind == .preparation }
            let proposed = model.rallies(in: game).filter { model.matchReview?.added.contains($0.id) == true }
            let shorts = oneClick ? proposed.count { $0.reviewSuggestion?.shortRally == true } : findings.count { $0.shortRally }
            let firstTwo = Array(expected.sorted { $0.start < $1.start }.prefix(2))
            let shortReferences = expected.filter { $0.endWithoutReaction - $0.start <= 3.5 }
            let withCandidates = oneClick ? model.rallies(in: game).filter {
                !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0)
            }.map { AnalysisRange(start: $0.start, end: $0.end) } : originalCuts + recovered
            let gameNumber = model.selectedGameNumber(at: game.start)
            let coverage = Metrics(withCandidates, reference: expected)
            if oneClick, expected.count >= 11, originalCuts.count < 11, expected.count - coverage.missed < 11 {
                throw Failure("Game \(gameNumber): one-click review recovered fewer than 11 reviewed points in a full game's worth of footage.")
            }
            print("Game \(gameNumber) · \(expected.count) reviewed cuts")
            print("  Before  \(Metrics(originalCuts, reference: expected).summary)")
            print("  With candidates  \(coverage.summary)")
            print("  Opening two missed  \(Metrics(originalCuts, reference: firstTwo).missed) → \(Metrics(withCandidates, reference: firstTwo).missed)")
            print("  Short reviewed cuts missed  \(Metrics(originalCuts, reference: shortReferences).missed) → \(Metrics(withCandidates, reference: shortReferences).missed) of \(shortReferences.count)")
            print("  Added short candidates  \(shorts)")
            print("  Flagged for review  \(restarts) possible combined, \(preparation) possible preparation")
            if oneClick { reportPoints(in: game, model: model, expected: expected, board: reference.edit.scoreboard) }
        }
        let filled = Set(oneClick ? model.matchReview?.filled ?? [] : [])
        var restored = model.scoreboard
        for id in filled {
            guard let clip = model.rallies.first(where: { $0.id == id }),
                  !scoreboard.isReviewed(clip), let award = restored.award(for: clip),
                  !award.automatic, let review = clip.reviewSuggestion,
                  award.time == (review.ending?.time ?? review.finish),
                  award.winner == model.visualWinnerSuggestion(for: clip) else {
                throw Failure("Review inserted an inconsistent or duplicate point.")
            }
            restored.removeAward(id)
            if scoreboard.sourceUnclear?.contains(id) == true { restored.sourceUnclear?.insert(id) }
        }
        let unchanged = protected.allSatisfy { previous in
            guard var current = model.rallies.first(where: { $0.id == previous.id }) else { return false }
            if oneClick && !scoreboard.isConfirmed(previous) {
                if previous.observedServeSide == nil && current.observedServeSide == current.reviewSuggestion?.observedServer {
                    current.observedServeSide = nil
                }
                if filled.contains(current.id) { current.boundariesConfirmed = previous.boundariesConfirmed }
                current.reviewSuggestion = previous.reviewSuggestion
            }
            return current == previous
        }
        guard scoreboard == restored, unchanged else {
            throw Failure("A protected score or cut changed during coverage review.")
        }
        if oneClick, original.edit.lastAnalysisUsedVideo != nil, !originalRallies.isEmpty {
            let previous = originalRallies.map { AnalysisRange(start: $0.start, end: $0.end) }
            let current = model.rallies.map { AnalysisRange(start: $0.start, end: $0.end) }
            guard originalRallies.map(\.id) == model.rallies.map(\.id), previous == current else {
                throw Failure("One-click review changed the automatic cut list instead of reusing it.")
            }
        }
        print("Preserved \(scoreboard.awards.count) score entries and \(protected.count) protected cuts.")
    }

    private static func reportPoints(in game: GameMark, model: StudioModel, expected: [Rally], board: Scoreboard) {
        var graded: Set<UUID> = []
        var wrong = 0
        var right = 0
        var noSuggestion = 0
        let filled = Set(model.matchReview?.filled ?? [])
        for clip in model.rallies(in: game) where filled.contains(clip.id) || model.scoreboard.award(for: clip)?.automatic != false {
            let overlap: (Rally) -> Double = { min(clip.end, $0.end) - max(clip.start, $0.start) }
            guard let truth = expected.filter({ overlap($0) >= $0.duration * 0.55 && !graded.contains($0.id) })
                .max(by: { overlap($0) < overlap($1) }), let award = board.award(for: truth), !award.automatic else { continue }
            graded.insert(truth.id)
            let proposal = filled.contains(clip.id) ? model.scoreboard.award(for: clip)?.winner : model.suggestedRallyWinner(clip)
            if let proposal {
                if proposal == award.winner { right += 1 } else { wrong += 1 }
            } else { noSuggestion += 1 }
        }
        print("  On matched cuts with reference scores  \(right) correct suggestions, \(wrong) wrong, \(noSuggestion) without suggestion")
        if let review = model.matchReviewGames().first(where: { $0.id == game.id }) {
            print("  Review  \(review.unconfirmedCuts) pending cuts, \(review.pendingPoints.count) pending scores, \(review.conflicts.count) conflicts, \(review.agreed.count) dual-source")
        }
    }

    private static func wait(_ model: StudioModel, for timeout: Duration, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let error = model.errorMessage { throw Failure(error) }
            if done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure("Timed out waiting for the review workflow.")
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

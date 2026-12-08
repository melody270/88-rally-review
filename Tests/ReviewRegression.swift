import Foundation

/// Run with an earlier project and a copy with reviewed cuts for the same footage.
/// Both files stay untouched. Counts measure agreement with the reviewed time ranges.
@main @MainActor
struct ReviewRegression {
    private struct Reference: Decodable {
        struct Edit: Decodable { let rallies: [Rally] }
        let source: URL
        let edit: Edit
    }

    private struct Metrics {
        let missed: Int
        let unmatched: Int
        let combined: Int
        let shortStarts: Int
        let shortEnds: Int

        init(_ candidates: [AnalysisRange], reference: [Rally]) {
            func overlap(_ range: AnalysisRange, _ clip: Rally) -> Double {
                max(0, min(range.end, clip.end) - max(range.start, clip.start))
            }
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
            "missed \(missed), unmatched \(unmatched), combined \(combined), short starts \(shortStarts), short ends \(shortEnds)"
        }
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: review-regression earlier.rallyproject reviewed.rallyproject")
            return
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let reviewed = URL(fileURLWithPath: CommandLine.arguments[2])
        let decoder = JSONDecoder()
        let original = try decoder.decode(Reference.self, from: Data(contentsOf: input))
        let reference = try decoder.decode(Reference.self, from: Data(contentsOf: reviewed))
        guard original.source.standardizedFileURL == reference.source.standardizedFileURL else {
            throw Failure("The projects refer to different source videos.")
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
        let protected = model.rallies.filter { !model.canRepairCoverage($0) }
        for game in model.selectedGames {
            let scopes = model.selectedSpans(for: game)
            let expected = reference.edit.rallies.filter { rally in
                rally.isBoundaryConfirmed && !rally.excludedAsDuplicate &&
                    scopes.contains { $0.start <= rally.pointTime && rally.pointTime < $0.end }
            }
            let originalCuts = model.rallies(in: game).filter { !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0) }
                .map { AnalysisRange(start: $0.start, end: $0.end) }
            model.scanCoverage(for: game)
            try await wait(model, for: .seconds(600)) { model.operation == nil }
            let findings = model.coverageFindings(for: game, audit: model.audit(for: game))
            let recovered = findings.filter { $0.kind == .recovered }.map(\.range)
            let restarts = findings.count { $0.kind == .restart }
            let preparation = findings.count { $0.kind == .preparation }
            let shorts = findings.count { $0.shortRally }
            let firstTwo = Array(expected.sorted { $0.start < $1.start }.prefix(2))
            let shortReferences = expected.filter { $0.endWithoutReaction - $0.start <= 3.5 }
            let withCandidates = originalCuts + recovered
            print("Game \(model.selectedGameNumber(at: game.start)) · \(expected.count) reviewed cuts")
            print("  Before  \(Metrics(originalCuts, reference: expected).summary)")
            print("  With candidates  \(Metrics(withCandidates, reference: expected).summary)")
            print("  Opening two missed  \(Metrics(originalCuts, reference: firstTwo).missed) → \(Metrics(withCandidates, reference: firstTwo).missed)")
            print("  Short reviewed cuts missed  \(Metrics(originalCuts, reference: shortReferences).missed) → \(Metrics(withCandidates, reference: shortReferences).missed) of \(shortReferences.count)")
            print("  Added short candidates  \(shorts)")
            print("  Flagged for review  \(restarts) possible combined, \(preparation) possible preparation")
        }
        guard scoreboard == model.scoreboard, protected.allSatisfy({ model.rallies.contains($0) }) else {
            throw Failure("A protected score or cut changed during coverage review.")
        }
        print("Preserved \(scoreboard.awards.count) score entries and \(protected.count) protected cuts.")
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

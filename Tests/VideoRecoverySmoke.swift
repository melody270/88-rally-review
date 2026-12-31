import AVFoundation

// Supply a local recording with one decoder failure and readable frames on both
// sides, the enclosing interval, and an interval wholly within the bad frames.
@main
struct VideoRecoverySmoke {
    static func main() async throws { try await run() }

    nonisolated static func run() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 6, "video start end unreadableStart unreadableEnd")
        let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let start = Double(args[2])!, end = Double(args[3])!
        let badStart = Double(args[4])!, badEnd = Double(args[5])!
        precondition(start < badStart && badStart < badEnd && badEnd < end)

        func scan(_ lower: Double, _ upper: Double, _ report: AnalysisVideoReport) throws -> [Double] {
            try AnalysisVideoReport.$current.withValue(report) {
                let reader = AnalysisVideoReader(asset, track: track, start: lower, end: upper)
                var times: [Double] = []
                var restarts: [Double] = []
                while let frame = try reader.next() {
                    let t = frame.presentationTimeStamp.seconds
                    precondition(t >= lower - 0.0001 && t < upper && t >= (times.last ?? 0))
                    if reader.discontinuity { restarts.append(t) }
                    times.append(t)
                }
                if !times.isEmpty {
                    precondition(restarts == report.gaps.map(\.end))
                }
                return times
            }
        }

        let report = AnalysisVideoReport()
        let times = try scan(start, end, report)
        try report.checkReadable()
        precondition(times.first! < badStart && times.last! > badEnd)
        precondition(report.gaps.count == 1 && report.gaps[0].start <= badStart && report.gaps[0].end >= badEnd)
        precondition(!report.notice.isEmpty)
        let bad = AnalysisVideoReport()
        let missing = try scan(badStart, badEnd, bad)
        precondition(missing.isEmpty)
        do {
            try bad.checkReadable()
            fatalError("Do not replace an edit with empty results")
        } catch MediaError.unreadableSelection {}
        let healthy = AnalysisVideoReport()
        let tail = try scan(report.gaps[0].end + 1, end, healthy)
        try healthy.checkReadable()
        precondition(!tail.isEmpty && healthy.notice.isEmpty)
        print("Recovered \(times.count) frames. \(report.notice)")
    }
}

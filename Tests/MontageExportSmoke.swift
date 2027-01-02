import AppKit
import AVFoundation

// Use a local source with audio and a hardware-only decoding failure.
// Supply two non-overlapping source ranges, bad first, then readable.
@main
struct MontageExportSmoke {
    static func main() async throws {
        _ = NSApplication.shared
        try await run()
    }

    nonisolated static func run() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 6, "video badStart badEnd goodStart goodEnd")
        let source = URL(fileURLWithPath: args[1])
        let asset = AVURLAsset(url: source)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let cuts = [2, 4].map {
            Rally(start: Double(args[$0])!, end: Double(args[$0 + 1])!, score: 0, impulseCount: 0)
        }
        let bounds = try await video.load(.timeRange)
        let slices = ClipExporter.slices(cuts, within: bounds, preserveOrder: true)
        precondition(slices.count == 2)
        for (index, slice) in slices.enumerated() {
            let failed = try VideoDecodeRecovery.needsRepair(asset, video: video, range: slice.source)
            precondition(failed == (index == 0), "Expected exactly one hardware decode failure")
            precondition(abs(slice.source.start.seconds - cuts[index].start) < 0.001)
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        try await ClipExporter.export(cuts, source: source, to: output, preserveOrder: true) { _ in }
        let result = AVURLAsset(url: output)
        let expected = cuts.reduce(0.0) { $0 + $1.end - $1.start }
        for type in [AVMediaType.video, .audio] {
            let track = try await result.loadTracks(withMediaType: type)[0]
            let range = try await track.load(.timeRange)
            precondition(abs(range.duration.seconds - expected) < 0.1)
            if type == .video {
                let failed = try VideoDecodeRecovery.needsRepair(result, video: track, range: range)
                precondition(!failed)
            }
        }
        print("Recovered ordered export with original duration and audio")
    }
}

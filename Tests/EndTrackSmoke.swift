import AVFoundation
import Foundation

@main
struct EndTrackSmoke {
    struct Project: Decodable {
        struct Edit: Decodable { let rallies: [Rally] }
        struct Scan: Decodable {
            let turns: Int
            let ballTracks: [[BallSample]]
            let table: TableCorners
        }
        let source: URL
        let edit: Edit
        let timelineEventScan: Scan
    }

    static func main() async throws {
        let table = TableCorners(points: [.init(x: 0.25, y: 0.4), .init(x: 0.25, y: 0.6),
            .init(x: 0.75, y: 0.6), .init(x: 0.75, y: 0.4)], frameAspect: 16.0/9.0).layout!
        let clip = Rally(start: 3, end: 11, score: 0, impulseCount: 0)
        func flight(_ start: Double, reverse: Bool = false) -> [BallSample] {
            (0...12).map { i in
                let x = Double(reverse ? 12 - i : i) * 0.04 + 0.25
                return BallSample(time: start + Double(i)/30, point: CGPoint(x: x, y: 0.5))
            }
        }
        let tracks = [flight(4), flight(4.7, reverse: true), flight(10)]
        let range = EndTrackRefiner.window(for: clip, tracks: tracks, table: table)
        precondition(range.start >= clip.start && range.start < 4.2 && range.end > 5.1 && range.end < 10)
        let crop = EndTrackRefiner.crop(for: table)
        precondition(crop.width < 1 && crop.height < 1 && table.points.allSatisfy { crop.contains($0) })
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fallback = try await EndTrackRefiner.refine(missing, modelURL: missing, clips: [clip],
            tracks: tracks, table: table, turns: 0) { precondition($0 == 1) }
        precondition(fallback.isEmpty)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await EndTrackRefiner.refine(missing, modelURL: missing, clips: [clip],
                tracks: tracks, table: table, turns: 0) { _ in }
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("取消后不应返回结果")
        } catch is CancellationError {}
        print("PASS: 交手窗口、孤立回送、裁切范围、无模型和取消")
        guard CommandLine.arguments.count >= 2 else { return }
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: file))
        let index = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! - 1 : 4
        let rally = project.edit.rallies[index]
        let scan = project.timelineEventScan
        let layout = scan.table.rotated(scan.turns).layout!
        let window = EndTrackRefiner.window(for: rally, tracks: scan.ballTracks, table: layout)
        let model = URL.applicationSupportDirectory.appending(path: "local.rallystudio.editor/Models/BlurBallFP16.mlmodelc")
        let results = try await EndTrackRefiner.refine(project.source, modelURL: model, clips: [rally],
            tracks: scan.ballTracks, table: layout, turns: scan.turns) { precondition((0...1).contains($0)) }
        let points = results[rally.id]?.flatMap { $0 } ?? []
        precondition(results.count == 1 && !points.isEmpty)
        let asset = AVURLAsset(url: project.source)
        let video = try await asset.loadTracks(withMediaType: .video).first!
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: rally.start, preferredTimescale: 1_000_000),
                                      end: CMTime(seconds: rally.end, preferredTimescale: 1_000_000))
        // 编辑器使用解码后的 PTS。压缩包的 PTS 在带编辑列表的视频中可能存在偏移。
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        precondition(reader.startReading())
        var times = Set<Double>()
        while let sample = output.copyNextSampleBuffer() { times.insert(sample.presentationTimeStamp.seconds) }
        precondition(reader.status == .completed)
        precondition(points.allSatisfy { times.contains($0.time) && $0.time >= window.start && $0.time < window.end })
        precondition(zip(points, points.dropFirst()).allSatisfy { $0.time < $1.time })
        let prior = scan.ballTracks.flatMap { $0 }.filter { window.start <= $0.time && $0.time < window.end }
        let distances = points.compactMap { sample -> Double? in
            guard let old = prior.first(where: { $0.time == sample.time }) else { return nil }
            return hypot(sample.point.x - old.point.x, sample.point.y - old.point.y)
        }.sorted()
        precondition(!distances.isEmpty && distances[distances.count/2] < 0.01)
        print("PASS: 第\(index+1)球", window, "原观测", prior.count, "重扫", points.count,
              "新增", points.count - distances.count, "坐标中位偏差", distances[distances.count/2])
    }
}

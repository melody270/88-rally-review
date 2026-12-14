import AVFoundation

@main
struct ContactAudioSmoke {
    static func main() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeToneBursts(to: url)
        let scope = AnalysisRange(start: 0.2, end: 1.3)
        let peaks = try await ContactAudio.scan(url, scopes: [scope, scope]) { _ in }
        precondition(peaks.count == 3, "\(peaks)")
        for (peak, target) in zip(peaks, [(0.4, ContactAudio.Kind.racket), (0.7, .table), (1.0, .unknown)]) {
            precondition(abs(peak.time - target.0) < 0.01 && peak.kind == target.1, "\(peak)")
            precondition((0...1).contains(peak.strength) && (0...1).contains(peak.confidence))
        }
        let silent = try await ContactAudio.scan(url, scopes: [
            AnalysisRange(start: 0, end: 0.35), AnalysisRange(start: 1.1, end: 1.5)
        ]) { _ in }
        precondition(silent.isEmpty)
        do {
            _ = try await Task {
                try await ContactAudio.scan(url, scopes: [scope]) { fraction in
                    if fraction < 1 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }.value
            preconditionFailure("取消扫描后仍返回了结果")
        } catch is CancellationError {}
        print("合成信号、单点尖峰、静音、区间去重、取消通过")

        // 可选参数：原片路径及若干组起止秒数，或 --silent 和无音轨视频路径。
        let args = CommandLine.arguments
        guard args.count > 1 else { return }
        if args[1] == "--silent" {
            let empty = try await ContactAudio.scan(URL(fileURLWithPath: args[2]), scopes: [scope]) { _ in }
            precondition(empty.isEmpty)
            print("无音轨通过")
            return
        }
        precondition(args.count >= 4 && args.count.isMultiple(of: 2))
        let ranges = stride(from: 2, to: args.count, by: 2).map {
            AnalysisRange(start: Double(args[$0])!, end: Double(args[$0 + 1])!)
        }
        let real = try await ContactAudio.scan(URL(fileURLWithPath: args[1]), scopes: ranges) { _ in }
        for p in real {
            precondition(ranges.contains { p.time >= $0.start && p.time < $0.end })
            print(String(format: "%.3f %@ %.2f %.2f", p.time, p.kind.rawValue, p.strength, p.confidence))
        }
        print("peaks", real.count)
    }

    private static func writeToneBursts(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        samples.initialize(repeating: 0, count: Int(buffer.frameLength))
        samples[8840] = 0.9 // 单个采样点的异常不应判为触球
        for (start, frequencies) in [(6400, [1600]), (11200, [6000]), (16000, [1600, 6000])] {
            for i in 0..<160 {
                for frequency in frequencies {
                    samples[start + i] += Float(0.3 * sin(2 * .pi * Double(frequency * i) / 16_000))
                }
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

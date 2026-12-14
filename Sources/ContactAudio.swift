import AVFoundation

/// 独立的声音候选。音色受球拍、球馆和录音设备影响，不能单凭它确认主桌触球。
enum ContactAudio {
    enum Kind: String, Codable, Sendable { case racket, table, unknown }

    struct Peak: Sendable, Codable {
        let time: Double
        let kind: Kind
        let strength: Double
        let confidence: Double
    }

    private static let rate = 16_000.0
    private static let size = 80 // 5 ms，每个频点间隔 200 Hz
    private static let hann = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size - 1)) }
    private static let coefficients = (5..<37).map { 2 * cos(2 * .pi * Double($0) / Double(size)) }

    // Goertzel 只取 1–7.2 kHz，抑制低频环境声。三段分别覆盖中频共振、中高频和尖锐的起音。
    private static func spectrum(_ samples: [Double]) -> SIMD3<Double> {
        var power = SIMD3<Double>.zero
        for (index, coefficient) in coefficients.enumerated() {
            var a = 0.0, b = 0.0
            for sample in samples {
                let next = sample + coefficient * a - b
                b = a
                a = next
            }
            let band = index < 5 ? 0 : (index < 18 ? 1 : 2)
            power[band] += a * a + b * b - coefficient * a * b
        }
        for i in 0..<3 {
            power[i] = 10 * log10(max(1e-11, power[i] / 1600))
        }
        return power
    }

    private struct Detector {
        var samples: [Double] = []
        var windows: [SIMD3<Double>] = []
        var nextSample: Int?
        var peaks: [Peak] = []

        mutating func append(_ pcm: ArraySlice<Float>, at pts: Double) {
            // 将窗口对齐原片采样网格。容忍重采样时两个采样点以内的舍入误差，断点处重建背景。
            var start = Int((pts * rate).rounded())
            if let nextSample, abs(start - nextSample) <= 2 {
                start = nextSample
            } else {
                samples.removeAll(keepingCapacity: true)
                windows.removeAll(keepingCapacity: true)
            }
            nextSample = start + pcm.count
            for (offset, raw) in pcm.enumerated() {
                if samples.isEmpty && !(start + offset).isMultiple(of: size) { continue }
                samples.append(Double(raw) * hann[samples.count])
                guard samples.count == size else { continue }
                windows.append(spectrum(samples))
                samples.removeAll(keepingCapacity: true)
                // 只保留 105 ms。候选窗前留 60 ms 估计背景，后留 40 ms 确认衰减。
                guard windows.count == 21 else { continue }
                let time = Double(start + offset + 1 - 8 * size - size / 2) / rate
                classify(at: time)
                windows.removeFirst()
            }
        }

        private mutating func classify(at time: Double) {
            let level = windows[12]
            let rise = level - windows[0..<10].reduce(.zero, +) / 10
            let fall = level - windows[15...20].reduce(.zero, +) / 6
            var score = 0.0
            for i in 0..<3 where level[i] > -60 && rise[i] >= 7 && fall[i] >= 3 {
                // 排除只存在于单个窗口、没有相邻能量的尖峰。
                guard max(windows[11][i], windows[13][i]) >= level[i] - 15 else { continue }
                score = max(score, rise[i] + 0.5 * min(12, fall[i]))
            }
            guard score >= 11 else { return }
            let kind: Kind
            // 短促高频起音偏向落台，中频共振且高频较弱偏向触拍。混合峰留给球路复核。
            if rise.z >= 12, fall.z >= 6, rise.z - rise.x >= 6, level.z > level.x - 10 {
                kind = .table
            } else if rise.x >= 10, fall.x >= 6, level.x - level.y >= 6,
                      level.x - level.z >= 15, rise.x - rise.z >= 5 {
                kind = .racket
            } else {
                kind = .unknown
            }
            let strength = min(1, score / 32)
            let confidence = kind == .unknown ? 0 : 0.35 + 0.4 * strength
            if let last = peaks.last, ((time - last.time) * rate).rounded() < rate * 0.05 {
                guard strength > last.strength else { return }
                peaks.removeLast()
            }
            peaks.append(Peak(time: time, kind: kind, strength: strength, confidence: confidence))
        }
    }

    static func scan(
        _ source: URL, scopes: [AnalysisRange],
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Peak] {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: source)
        var ranges: [AnalysisRange] = []
        for range in scopes.sorted(by: { $0.start < $1.start }) where range.start.isFinite && range.end.isFinite && range.duration > 0 {
            if let prior = ranges.last, range.start < prior.end {
                ranges[ranges.count - 1] = AnalysisRange(start: prior.start, end: max(prior.end,range.end))
            } else { ranges.append(range) }
        }
        guard !ranges.isEmpty, let track = try await asset.loadTracks(withMediaType: .audio).first else {
            await progress(1)
            return []
        }
        let total = ranges.reduce(0.0) { $0 + $1.duration }
        var done = 0.0, reported = 0.0
        var result: [Peak] = []
        for range in ranges {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: range.start, preferredTimescale: 60_000),
                end: CMTime(seconds: range.end, preferredTimescale: 60_000)
            )
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false
            ])
            guard reader.canAdd(output) else { throw MediaError.cannotReadAudio }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? MediaError.cannotReadAudio }
            defer { if reader.status == .reading { reader.cancelReading() } }
            var detector = Detector()
            var pcm = [Float](repeating: 0, count: 4096)
            let bytesPerSample = MemoryLayout<Float>.size
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let pts = buffer.presentationTimeStamp.seconds
                guard pts.isFinite, let block = buffer.dataBuffer else { continue }
                let count = CMBlockBufferGetDataLength(block) / bytesPerSample
                for offset in stride(from: 0, to: count, by: pcm.count) {
                    try Task.checkCancellation()
                    let length = min(count - offset, pcm.count)
                    let status = pcm.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(block, atOffset: offset * bytesPerSample, dataLength: length * bytesPerSample,
                                                   destination: $0.baseAddress!)
                    }
                    guard status == kCMBlockBufferNoErr else { throw MediaError.cannotReadAudio }
                    detector.append(pcm.prefix(length), at: pts + Double(offset) / rate)
                }
                let fraction = min(1, (done + min(range.duration, max(0, pts - range.start))) / total)
                if fraction - reported >= 0.02 {
                    await progress(fraction)
                    reported = fraction
                }
            }
            try Task.checkCancellation()
            guard reader.status == .completed else { throw reader.error ?? MediaError.cannotReadAudio }
            result += detector.peaks.filter { $0.time >= range.start && $0.time < range.end }
            done += range.duration
        }
        await progress(1)
        return result
    }
}

import Foundation

/// 判分专用的末板观测。整场缓存只负责定位，二次检测的结果不写回时间轴。
enum EndTrackRefiner {
    static func refine(
        _ source: URL, modelURL: URL, clips: [Rally], tracks: [[BallSample]], table: TableLayout, turns: Int,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [UUID: [[BallSample]]] {
        try Task.checkCancellation()
        guard source.isFileURL, modelURL.isFileURL, FileManager.default.fileExists(atPath: modelURL.path),
              !clips.isEmpty else {
            await progress(1)
            try Task.checkCancellation()
            return [:]
        }
        var jobs: [(id: UUID, range: AnalysisRange)] = []
        for clip in clips where clip.start.isFinite && clip.end.isFinite && clip.duration > 0 {
            try Task.checkCancellation()
            jobs.append((clip.id, window(for: clip, tracks: tracks, table: table)))
        }

        let samples: [[BallSample]]
        do {
            samples = try await BlurBallDetector.scan(source, modelURL: modelURL, scopes: jobs.map(\.range),
                table: table, turns: turns, crop: crop(for: table), progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 模型未编译、版本不匹配或原片暂时无法读取时，保留已有观测。
            try Task.checkCancellation()
            await progress(1)
            try Task.checkCancellation()
            return [:]
        }
        var result: [UUID: [[BallSample]]] = [:]
        for (job, local) in zip(jobs, samples) where !local.isEmpty {
            try Task.checkCancellation()
            let runs = observedRuns(in: job.range, tracks: [local], table: table)
            if !runs.isEmpty { result[job.id] = runs }
        }
        try Task.checkCancellation()
        return result
    }

    // 直接沿用逐板分析的断轨、跳点与最少帧数规则，不跨遮挡补球。
    private static func observedRuns(in range: AnalysisRange, tracks: [[BallSample]], table: TableLayout) -> [[BallSample]] {
        PointSequence.collect(table: table, scopes: [range], raw: [], tracks: tracks,
                              contacts: [], decisions: [:], lets: []).first?.tracks ?? []
    }

    static func window(for clip: Rally, tracks: [[BallSample]], table: TableLayout) -> AnalysisRange {
        let play = AnalysisRange(start: clip.start, end: clip.endWithoutReaction)
        let runs = observedRuns(in: play, tracks: tracks, table: table)
        let input = PointSequence.Evidence(range: play, table: table, events: [], tracks: runs, rejected: [])
        let groups = PointSequence.exchanges(input, gap: 1.7)
        // 反应画面可能很长，也可能出现孤立的回送。优先看最后一次连续交手。
        let group = groups.last { $0.passes.count >= 2 } ?? groups.last
        let anchor = group?.last ?? PointDetector.endingFlights(runs, table: table, obstructions: []).last?.end
            ?? clip.pointTime
        return AnalysisRange(start: max(clip.start, anchor - 1.35), end: min(clip.end, anchor + 1.55))
    }

    static func crop(for table: TableLayout) -> CGRect {
        let bounds = table.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        // 端线外保留接球空间，台面上方为高球留白。长宽按实际画面比例换算。
        let dx = table.length * 0.30
        let dy = table.length * table.frameAspect
        return CGRect(x: bounds.minX - dx, y: bounds.minY - dy * 0.35,
                      width: bounds.width + 2 * dx, height: bounds.height + dy * 0.55)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

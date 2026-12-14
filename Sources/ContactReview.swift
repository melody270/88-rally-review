import Foundation

/// 保留原始观测。每次人工复核后重新做时间匹配，避免把推断当成独立证据。
struct ContactReview: Codable, Sendable {
    let range: AnalysisRange
    let swings: [SwingDetector.Swing]
    let peaks: [ContactAudio.Peak]

    static func scan(_ source: URL, scopes: [AnalysisRange], table: TableLayout, turns: Int,
                     progress: @escaping @Sendable (Double) async -> Void) async throws -> [Self] {
        let sounds = try await ContactAudio.scan(source, scopes: scopes) { await progress($0 * 0.15) }
        try Task.checkCancellation()
        let swings = try await SwingDetector.scan(source, scopes: scopes, table: table, turns: turns) {
            await progress(0.15 + $0 * 0.85)
        }
        try Task.checkCancellation()
        return scopes.map { range in
            Self(range: range, swings: swings.filter { range.start <= $0.time && $0.time < range.end },
                 peaks: sounds.filter { range.start <= $0.time && $0.time < range.end })
        }
    }

    /// 重扫某一回合只替换选中区间内的数据，留在边界两侧的结果独立匹配。
    static func replacing(_ old: [Self], with updated: [Self], gameStarts: [Double]) -> [Self] {
        var result = old
        for item in updated {
            result = result.flatMap { prior -> [Self] in
                guard prior.range.end > item.range.start, prior.range.start < item.range.end else { return [prior] }
                return [AnalysisRange(start: prior.range.start, end: item.range.start),
                        AnalysisRange(start: item.range.end, end: prior.range.end)].compactMap { r in
                    guard r.duration > 0 else { return nil }
                    return Self(range: r, swings: prior.swings.filter { r.start <= $0.time && $0.time < r.end },
                                peaks: prior.peaks.filter { r.start <= $0.time && $0.time < r.end })
                }
            }
            result.append(item)
        }
        // 缓存切点不应变成物理边界。不同局和不连续的用户选段仍然分开。
        var joined: [Self] = []
        for part in result.sorted(by: { $0.range.start < $1.range.start }) {
            if let last = joined.last, last.range.end == part.range.start, !gameStarts.contains(part.range.start) {
                joined[joined.count-1] = Self(range: AnalysisRange(start: last.range.start, end: part.range.end),
                                             swings: last.swings + part.swings, peaks: last.peaks + part.peaks)
            } else { joined.append(part) }
        }
        return joined
    }

    func events(visual: [TimelineEvent], decisions: [TimelineEvent.Key: RallyReconstruction.Decision]) -> [TimelineEvent] {
        typealias Event = TimelineEvent
        let observed = visual.filter {
            range.start <= $0.time && $0.time < range.end && ($0.kind == .bounce || $0.kind == .strike)
                && $0.status != .excluded && $0.status != .inferred && decisions[$0.id] != .exclude
        }
        var motion = swings.map { swing in
            Event(time: swing.time, kind: .swing, side: swing.side, status: .uncertain,
                  reason: "手腕或手肘相对躯干快速向前或向上移动。挥拍动作不一定触球。")
        }
        // 一个瞬态最多解释一次动作或一次落台。先处理时间接近且有音色佐证的配对。
        struct Pair {
            let peak: Int
            let cue: Event
            let distance: Double
        }
        let available = motion.filter { decisions[$0.id] != .exclude }
        let cues = (observed.filter { event in
            event.kind != .strike || !available.contains { $0.side == event.side && abs($0.time - event.time) <= 0.16 }
        } + available).sorted(by: Event.chronological)
        var pairs: [Pair] = []
        for (i, peak) in peaks.enumerated() {
            if decisions[Event.Key(time: peak.time, kind: .unknownSound, side: nil)] == .exclude { continue }
            let lower = cues.firstIndex(atOrAfter: peak.time - 0.20, by: \.time)
            for cue in cues[lower...] {
                if cue.time > peak.time + 0.14 { break }
                let delta = abs(cue.time - peak.time)
                let bounce = cue.kind == .bounce
                let agrees = peak.kind == (bounce ? .table : .racket)
                let tolerance = bounce ? 0.06 : (cue.kind == .swing ? (peak.time > cue.time ? 0.20 : 0.12) : 0.08)
                guard delta <= tolerance else { continue }
                let score = delta / tolerance - (agrees ? 0.35 : 0) - 0.25 * peak.strength
                pairs.append(Pair(peak: i, cue: cue, distance: score))
            }
        }
        var matches: [Int: Event] = [:]
        var used = Set<Event.Key>()
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) {
            guard matches[pair.peak] == nil, used.insert(pair.cue.id).inserted else { continue }
            matches[pair.peak] = pair.cue
        }
        var sounds: [Event] = []
        for (i, peak) in peaks.enumerated() {
            let cue = matches[i]
            let tone: String = switch peak.kind {
            case .table: "高频起音明显，音色接近落台。"
            case .racket: "中频共振明显，音色接近击球。"
            case .unknown: "检测到短促声响，音色不足以区分。"
            }
            var kind: Event.Kind = .unknownSound
            var reason = tone
            var status: Event.Status = .uncertain
            if let cue {
                let bounce = cue.kind == .bounce
                let delta = abs(cue.time - peak.time)
                let agreement = peak.kind == (bounce ? .table : .racket)
                reason += String(format: "与%@相距 %.0f 毫秒。", cue.kind.rawValue, delta * 1000)
                if agreement || peak.kind == .unknown {
                    kind = bounce ? .bounceSound : .racketSound
                    if agreement && (cue.status == .observed || cue.kind == .swing) {
                        status = .observed
                    } else {
                        reason += "仅作候选，需回听确认。"
                    }
                } else {
                    reason += "音色和画面有冲突，暂不分类。"
                }
            } else if peak.kind != .unknown {
                kind = peak.kind == .table ? .bounceSound : .racketSound
                reason += "缺少同一时刻的画面佐证，可能来自邻桌。"
            } else if peak.strength < 0.72, decisions[Event.Key(time: peak.time, kind: .unknownSound, side: nil)] == nil {
                continue
            }
            let sound = Event(time: peak.time, kind: kind, side: cue?.side, status: status,
                              reason: reason, sources: cue.map { [$0.id] } ?? [])
            sounds.append(sound)
            if let cue, cue.kind == .swing, kind == .racketSound, decisions[sound.reviewKey] != .exclude,
               let j = motion.firstIndex(where: { $0.id == cue.id }) {
                motion[j].reason += "附近有短促声响。"
                if status == .observed { motion[j].status = .observed }
            }
        }
        for i in motion.indices {
            let swing = motion[i]
            if let strike = observed.first(where: {
                $0.kind == .strike && $0.status == .observed && $0.side == swing.side && abs($0.time - swing.time) <= 0.16
            }) {
                motion[i].reason += "同侧球路在端线附近反向。"
                motion[i].sources = [strike.id]
                motion[i].status = .observed
            }
        }
        return (motion + sounds).map { raw in
            guard let choice = decisions[raw.reviewKey] else { return raw }
            var event = raw
            event.status = choice == .retain ? .observed : .excluded
            event.reason = (choice == .retain ? "人工保留。 " : "人工排除。 ") + raw.reason
            return event
        }.sorted(by: Event.chronological)
    }
}

/// 用交替过网、动作和声音核对剪点。单声、单次挥拍或一次孤立过网都不决定边界。
enum ContactBoundaries {
    static func hints(events: [TimelineEvent], ranges: [AnalysisRange], rallies: [Rally],
                      gap: Double) -> [TimelineEvent] {
        var hints: [TimelineEvent] = []
        let clips = rallies.filter { !$0.excludedAsDuplicate }.sorted { $0.start < $1.start }
        let ordered = events.filter {
            $0.status != .excluded && $0.status != .inferred &&
            ($0.kind == .crossing || $0.kind == .swing || $0.kind == .racketSound || $0.kind == .bounce)
        }.sorted(by: TimelineEvent.chronological)
        for scope in ranges {
            let start = ordered.firstIndex(atOrAfter: scope.start, by: \.time)
            let local = Array(ordered[start...].prefix { $0.time < scope.end })
            let passes = local.filter { $0.kind == .crossing && $0.status == .observed && $0.side != nil }
            guard passes.count >= 2 else { continue }
            var exchanges: [[TimelineEvent]] = []
            var segment: [TimelineEvent] = []
            func finish() {
                defer { segment = [] }
                guard let first = segment.first, let last = segment.last,
                      segment.contains(where: { $0.side != first.side }) else { return }
                let index = local.firstIndex(atOrAfter: first.time - 0.7, by: \.time)
                let evidence = local[index...].prefix { $0.time <= last.time + 0.45 }
                let support = evidence.first { cue in
                    guard cue.kind == .swing || (cue.kind == .racketSound && cue.status == .observed) else { return false }
                    return segment.contains { pass in
                        pass.side == cue.side && (-0.12...0.7).contains(pass.time - cue.time)
                    }
                }
                guard let support else { return }
                exchanges.append([first, last, support])
            }
            for pass in passes {
                if let previous = segment.last, pass.time - previous.time > gap { finish() }
                segment.append(pass)
            }
            finish()
            for (a,b) in zip(exchanges, exchanges.dropFirst()) {
                let end = a[1].time, restart = b[0].time
                guard clips.contains(where: { $0.start <= a[0].time && $0.end >= b[1].time }) else { continue }
                hints.append(TimelineEvent(time: (end + restart) / 2, kind: .boundaryCheck, status: .uncertain,
                    reason: String(format: "疑似合并。片段内有两段往返过网及同侧动作或球声，中间 %.2f 秒未见过网。回看后再决定是否拆分。", restart-end),
                    interval: end...restart, sources: [a[1].id, a[2].id, b[0].id, b[2].id]))
            }
            for exchange in exchanges {
                let first = exchange[0].time, last = exchange[1].time
                guard !clips.contains(where: { $0.start <= first && last <= $0.end }) else { continue }
                let overlaps = clips.filter { $0.end >= first && $0.start <= last }
                let message: String, time: Double
                if overlaps.count >= 2 {
                    message = "疑似误切。连续交手跨过相邻剪点，请核对是否需要合并。"
                    time = overlaps[0].end
                } else if let clip = overlaps.first {
                    message = first < clip.start ? "疑似截头。剪点前仍有连续交手，请核对入点。" : "疑似截尾。剪点后仍有连续交手，请核对出点。"
                    time = first < clip.start ? clip.start : clip.end
                } else {
                    message = "疑似漏球。空档有往返过网和挥拍或击球声，请回看确认。"
                    time = first
                }
                hints.append(TimelineEvent(time: time, kind: .boundaryCheck, status: .uncertain,
                    reason: message, interval: first...last, sources: exchange.map(\.id)))
            }
        }
        return hints.sorted(by: TimelineEvent.chronological)
    }
}

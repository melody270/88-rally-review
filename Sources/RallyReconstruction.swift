import Foundation

func sequenceTime(_ seconds: Double) -> String {
    let hundredths = Int((seconds * 100).rounded())
    return String(format: "%02d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
}

struct RallyDecision: Codable, Equatable, Sendable {
    let time: Double
    let title: String
    let detail: String
    var sources: [TimelineEvent.Key] = []
}

struct ServiceStartRepair: Codable, Equatable, Sendable {
    let earlier: TimelineEvent.Key
    let toss: TimelineEvent.Key
    let impact: TimelineEvent.Key?

    static let exchangeSummary = "原画复查 · 已看到往返球路"
}

/// Evidence used for the last automatic cut. Older projects have no explanation.
struct RallyExplanation: Codable, Equatable, Sendable {
    let existence: String
    var start: String
    var end: String
    var outcome: String
    let transitions: [String]
    var first: Double
    var last: Double
    var requiresReview: Bool?
    var decisions: [RallyDecision]?
    var qualification: RallyDecision?
    var proposedRange: AnalysisRange?
    var cutNotes: [String]?
    var hasExchange: Bool?
    var continuation: RallyDecision?
    var endingReview: [RallyDecision]?
    var originalAudioPoint: Double?
    var originalAudioEnd: Double?
    var nextService: Double?
    var serviceStartRepair: ServiceStartRepair?
    var trajectoryGaps: [AnalysisRange]?
    var reactionEndLimit: Double?
    // Extra context for a weak finish, never an award or a new point.
    var followThroughEnd: Double?
    var recoveredReturn: Bool?
    var joinedAt: Double?
}

extension Rally {
    func verifiedServiceStart(_ decisions: [TimelineEvent.Key: RallyReconstruction.Decision]) -> ServiceStartRepair? {
        guard !excludedAsDuplicate, let reconstruction, let repair = reconstruction.serviceStartRepair,
              start <= repair.toss.time, repair.toss.time < reconstruction.last, reconstruction.last <= end,
              decisions[repair.earlier] != .retain, decisions[repair.toss] != .exclude,
              repair.impact.map({ decisions[$0] != .exclude }) ?? true else { return nil }
        return repair
    }
}

extension TimelineEvent {
    static func chronological(_ a: Self, _ b: Self) -> Bool {
        if a.time != b.time { return a.time < b.time }
        if a.kind != b.kind {
            // A crossing and a bounce can share a video frame.
            if a.kind == .crossing { return true }
            if b.kind == .crossing { return false }
            return a.kind.rawValue < b.kind.rawValue
        }
        if a.side != b.side { return (a.side?.rawValue ?? "") < (b.side?.rawValue ?? "") }
        return a.status.rawValue < b.status.rawValue
    }

    var sideLabel: String {
        guard let side else { return "" }
        if kind == .crossing { return side == .left ? " · 左→右" : " · 右→左" }
        return side == .left ? " · 画面左侧" : " · 画面右侧"
    }

    static func flight(_ signal: RallySignal, samples: ArraySlice<BallSample>, table: TableLayout) -> Self {
        var event = Self(time: signal.time, kind: .crossing, side: signal.fromSide)
        let velocities = zip(samples, samples.dropFirst()).map { a, b in
            let dt = max(0.001, b.time - a.time)
            return CGPoint(x: (b.point.x - a.point.x) / dt, y: (b.point.y - a.point.y) / (dt * table.frameAspect))
        }
        let speeds = velocities.map { hypot($0.x, $0.y) }
        guard let slow = speeds.min(), let fast = speeds.max(), slow > 0 else {
            event.status = .uncertain
            event.reason = "网区轨迹缺少稳定速度。"
            return event
        }
        let mean = speeds.reduce(0, +) / CGFloat(speeds.count)
        let jump = zip(velocities, velocities.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0
        let ratio = fast / slow
        let detail = String(format: "网区速度最大与最小之比 %.1f，最大速度变化为均速的 %.1f 倍。", ratio, jump / mean)
        if ratio >= 5 || (ratio >= 3.5 && jump > mean) {
            event.status = .excluded
            event.reason = detail + "速度突变，可能串到手臂或背景，排除这条轨迹。"
        } else if jump > mean || (mean > table.length * 3.5 && jump > mean * 0.55) {
            event.status = .uncertain
            event.reason = detail + "飞行速度或方向变化较大，需核对球点。"
        } else {
            event.reason = "连续亮点从球网上方通过，按画面网区中心估时。" + detail
        }
        return event
    }

    var observationReason: String {
        if !reason.isEmpty { return reason }
        switch kind {
        case .serve: return "检测到端线附近的上抛、下降和后续过网。标记在抛球附近。"
        case .crossing: return "轨迹穿越投影网段附近，沿台长轴的运动方向与穿越方向一致。"
        case .bounce: return "球点在台面投影内先降后升，落台侧由画面估计。"
        case .tableExit: return "落台后越过端线。仍需观察是否被救回。"
        case .net: return "球靠近网后折返并下降。"
        case .long: return "球过网后持续下降并越过端线，未识别到反弹。"
        case .impact, .softImpact: return "录音中的短促峰值，来源可能是击球、触台或环境声。"
        case .strike: return "端线附近的球路发生反向变化。"
        case .toss: return "端线附近出现上升后下降的短轨迹，需结合后续击球核对。"
        case .start, .end: return "根据交手顺序估计的边界。"
        case .activity: return "主桌两端出现持续活动。"
        case .pause: return "主桌两端的活动减弱。"
        case .doubleBounce: return "同侧连续两次落台，需确认中间有没有回击。"
        case .serviceLet: return "该片段已标为重发球，不计分。"
        }
    }
}

struct RallyReconstruction: Sendable {
    typealias Event = TimelineEvent
    enum Decision: String, Codable, Sendable { case retain, exclude }
    struct BallTransfer: Sendable {
        let crossing: Event.Key
        let exit: Double
        let nextExchange: Double
    }
    var events: [Event] = []
    var proposals: [Rally] = []
    var rejectedSequences: [RallyExplanation] = []
    private(set) var ballTransfers: [BallTransfer] = []

    static func evaluate(_ raw: [Event], scopes: [AnalysisRange], gap: Double,
                         decisions: [Event.Key: Decision] = [:], lets: [AnalysisRange] = [],
                         recheckedCuts: [Rally] = []) -> Self {
        let eventIDs = recheckedCuts.isEmpty ? [] : Set(raw.map(\.id))
        let rechecked = recheckedCuts.compactMap { rally -> (Rally, RallyExplanation, ServiceStartRepair)? in
            guard let explanation = rally.reconstruction, let repair = rally.verifiedServiceStart(decisions),
                  eventIDs.contains(repair.earlier), eventIDs.contains(repair.toss) else { return nil }
            return (rally, explanation, repair)
        }
        let superseded = Set(rechecked.map { $0.2.earlier })
        let observations = superseded.isEmpty ? raw : raw.map { event -> Event in
            guard superseded.contains(event.id) else { return event }
            var cue = event
            cue.status = .uncertain
            cue.reason = "原画复查发现随后才进入这一分的发球准备，此线索未用于剪点。"
            return cue
        }
        var result = Self()
        for scope in scopes {
            // A reviewed let is a hard boundary. Its observations remain available for inspection.
            var cursor = scope.start
            for replay in lets.sorted(by: { $0.start < $1.start }) where replay.end > cursor && replay.start < scope.end {
                let start = max(cursor, replay.start), end = min(scope.end, replay.end)
                if cursor < start {
                    result.process(observations, scope: .init(start: cursor, end: start), gap: gap, decisions: decisions)
                }
                result.events += observations.filter { start <= $0.time && $0.time < end }
                result.events.append(Event(time: start, kind: .serviceLet, interval: start...end))
                cursor = end
            }
            if cursor < scope.end {
                result.process(observations, scope: .init(start: cursor, end: scope.end), gap: gap, decisions: decisions)
            }
        }
        for (rally, explanation, repair) in rechecked {
            result.events.removeAll { event in
                event.status == .inferred && [.serve, .start, .end].contains(event.kind) &&
                    repair.earlier.time - 0.55 <= event.time && event.time < rally.end
            }
            let sources = [repair.toss] + [repair.impact].compactMap { $0 }
            result.events.append(Event(time: rally.start, kind: .start, status: .inferred,
                reason: explanation.start, interval: rally.start...repair.toss.time, sources: sources))
            result.events.append(Event(time: repair.toss.time, kind: .serve, side: repair.toss.side, status: .inferred,
                reason: "抛球、击球声与后续往返球路互相支持。", sources: sources))
            result.events.append(Event(time: explanation.last, kind: .end, status: .inferred, reason: explanation.end))
        }
        result.events.sort(by: Event.chronological)
        return result
    }

    // A quiet interval followed by renewed activity is a proxy for a reset.
    // Apply the same boundary to inferences and cuts, including opposite passes.
    fileprivate static func breaksExchange(_ cues: [Event]) -> Bool {
        var stopped: Double?
        for cue in cues where cue.status == .observed {
            switch cue.kind {
            case .serve, .toss, .serviceLet, .net, .long: return true
            case .pause: stopped = cue.time
            case .activity:
                if let stopped, cue.time - stopped >= 0.85 { return true }
            default: break
            }
        }
        return false
    }

    private mutating func process(_ raw: [Event], scope: AnalysisRange, gap: Double,
                                  decisions: [Event.Key: Decision]) {
        var observations = raw.filter { scope.start <= $0.time && $0.time < scope.end && $0.status != .inferred }
            .sorted(by: Event.chronological)
        for i in observations.indices {
            if observations[i].followedByReturn == true {
                observations[i].followedByReturn = nil
                observations[i].sources.removeAll()
                observations[i].reason = ""
            }
            guard let decision = decisions[observations[i].id] else { continue }
            let reason = observations[i].observationReason
            observations[i].status = decision == .retain ? .observed : .excluded
            observations[i].reason = (decision == .retain ? "人工保留。 " : "人工排除。 ") + reason
        }
        var lastPass: Event?
        for i in observations.indices where observations[i].kind == .crossing && observations[i].status == .observed {
            let e = observations[i]
            if let earlier = lastPass, decisions[e.id] == nil,
               e.time - earlier.time < (earlier.side == e.side ? 0.28 : 0.14) {
                observations[i].status = .uncertain
                observations[i].reason = "相邻过网过于接近，可能重复或串轨。"
                observations[i].sources = [earlier.id]
            } else {
                lastPass = e
            }
        }
        let visible = observations.filter { $0.status == .observed }
        for i in observations.indices where observations[i].transientFlight == true &&
            observations[i].status == .observed && decisions[observations[i].id] == nil {
            let pass = observations[i]
            let supported = visible.contains { cue in
                guard cue.id != pass.id, abs(cue.time - pass.time) <= 1.7 else { return false }
                switch cue.kind {
                case .crossing, .bounce, .tableExit: return true
                case .serve, .toss: return cue.side == pass.side && cue.time < pass.time
                case .activity: return cue.time <= pass.time
                default: return false
                }
            }
            if !supported {
                observations[i].status = .uncertain
                observations[i].reason += "附近缺少主桌交手支持，可能是邻桌或传球。"
            }
        }
        let direct = observations.filter { $0.status == .observed }
        for i in observations.indices where observations[i].kind == .strike && decisions[observations[i].id] == nil {
            let hit = observations[i]
            let incoming = direct.contains { $0.kind == .crossing && $0.side == hit.side?.opposite &&
                (0.06...1.20).contains(hit.time - $0.time) }
            let outgoing = direct.contains { $0.kind == .crossing && $0.side == hit.side &&
                (0.05...1.15).contains($0.time - hit.time) }
            let contact = direct.contains { ($0.kind == .bounce && $0.side == hit.side ||
                $0.kind == .impact || $0.kind == .softImpact) && (0...0.65).contains(hit.time - $0.time) }
            if !(incoming && (outgoing || contact)) {
                observations[i].status = .uncertain
                observations[i].reason = "只看到端线附近的轨迹折返，来球、回球或触球证据不足。"
            }
        }
        let supported = observations.filter { $0.status == .observed }
        var lastService: Double?
        for i in observations.indices {
            let e = observations[i]
            guard e.status == .observed, decisions[e.id] == nil else { continue }
            if e.kind == .serve || e.kind == .toss {
                let nearby = supported.filter { e.time - gap <= $0.time && $0.time <= e.time + 1.55 }
                let prior = supported.last { $0.kind == .crossing && $0.time < e.time }
                let priorPlay = prior.map { pass in
                    let since = e.time - pass.time
                    guard since <= gap * 2 else { return false }
                    let between = supported.filter { pass.time < $0.time && $0.time < e.time }
                    let stopped = between.contains { [.pause, .long, .net].contains($0.kind) }
                    return !stopped && (since <= gap || supported.contains { activity in
                        activity.kind == .activity && activity.time <= pass.time &&
                        !supported.contains { $0.kind == .pause && activity.time < $0.time && $0.time < pass.time }
                    })
                } ?? false
                let next = nearby.first { $0.time >= e.time && [.crossing, .net, .long].contains($0.kind) }
                // A short fall in activity can be caused by a player waiting for
                // the incoming ball. Look for the preceding shot and rapid return.
                let returnHit = supported.last { shot in
                    shot.kind == .strike && shot.side == e.side?.opposite &&
                        (0.08...0.60).contains(e.time - shot.time)
                }
                if let side = e.side, let returnHit, let next,
                   next.kind == .crossing, next.side == side, (0.05...0.42).contains(next.time - e.time),
                   let incoming = observations.last(where: {
                       $0.kind == .crossing && $0.side == side.opposite && $0.status != .excluded &&
                       returnHit.time <= $0.time && (0.06...0.44).contains(e.time - $0.time)
                   }),
                   !Self.breaksExchange(supported.filter {
                       returnHit.time < $0.time && $0.time < next.time && $0.id != e.id
                   }) {
                    observations[i].status = .uncertain
                    observations[i].reason = "对面刚击球，随后有来球和快速反向过网。这次上升更符合回击，暂不结束前一分。"
                    observations[i].sources = [returnHit.id, incoming.id, next.id]
                    continue
                }
                let plausible = next.map { $0.side == e.side && ($0.kind != .crossing || $0.time - e.time >= 0.18) } ?? false
                if priorPlay || !plausible || lastService.map({ e.time - $0 < 1.3 }) == true {
                    observations[i].status = .uncertain
                    observations[i].reason = priorPlay ? "前面仍有过网，可能是相持中的普通击球。" : "发球线索重复或与后续出球不吻合。"
                } else {
                    lastService = e.time
                }
            }
        }
        for i in observations.indices where observations[i].kind == .tableExit && observations[i].status == .observed {
            let time = observations[i].time
            guard let before = observations.last(where: { $0.status == .observed && $0.kind == .crossing && $0.time < time }),
                  let after = observations.first(where: { $0.status == .observed && $0.kind == .crossing && $0.time > time }),
                  before.side == after.side?.opposite, after.time - before.time <= gap + 0.25,
                  !Self.breaksExchange(observations.filter { before.time < $0.time && $0.time < after.time }) else { continue }
            observations[i].reason = "球越过端线后又出现反向过网，保留出台记录，继续跟踪这一分。"
            observations[i].followedByReturn = true
            observations[i].sources = [before.id, after.id]
        }
        let trusted = observations.filter { $0.status == .observed }
        let passes = trusted.filter { $0.kind == .crossing }
        var inferred: [Event] = []
        var bridgedPasses = Set<Event.Key>()
        for toss in trusted where toss.kind == .toss {
            let following = trusted.filter { toss.time < $0.time && $0.time <= toss.time + 1.55 }
            guard !following.contains(where: { $0.kind == .serve }),
                  let next = following.first(where: { [.crossing, .net, .long].contains($0.kind) && $0.side == toss.side }),
                  let side = toss.side else { continue }
            inferred.append(inference(.serve, side: side, from: toss.time, to: next.time, evidence: [toss, next],
                reason: "端线附近抛球后，同侧出现出球或发球失误迹象。发球合法性待核对。", estimate: toss.time))
        }
        var doubleEvidence: [Event.Key: [Event.Key]] = [:]
        let bounces = trusted.filter { $0.kind == .bounce }
        for (a, b) in zip(bounces, bounces.dropFirst()) where a.side == b.side && (0.15...0.95).contains(b.time - a.time) {
            guard let side = b.side, let incoming = passes.last(where: { $0.time <= a.time }), a.time - incoming.time < 1, incoming.side == side.opposite,
                  !trusted.contains(where: { incoming.time < $0.time && $0.time <= b.time + 0.25 && [.strike,.crossing,.serve,.toss,.pause].contains($0.kind) }) else { continue }
            let continuation = trusted.first { b.time < $0.time && $0.time <= b.time + gap &&
                [.crossing, .strike, .serve, .toss, .pause].contains($0.kind) }
            guard b.previousLanding == a.time, continuation?.kind != .crossing, continuation?.kind != .strike else {
                if let i = observations.firstIndex(where: { $0.id == b.id }) {
                    observations[i].reason = b.previousLanding != a.time
                        ? "两次同侧落台缺少连续同向轨迹，暂不判二跳。"
                        : "后续仍有交手线索，暂不判二跳。"
                }
                continue
            }
            doubleEvidence[b.id] = [incoming.id, a.id, b.id]
            inferred.append(inference(.doubleBounce, side: side, from: a.time, to: b.time, evidence: [incoming,a,b],
                reason: "同一条连续同向轨迹两次落在接球侧，未见后续回击，待核对。", estimate: b.time))
        }
        // Every inference cites original observations. The machine never feeds inferred
        // events back as fresh observations, even when several events are missing.
        for (a, b) in zip(passes, passes.dropFirst()) {
            guard let side = a.side?.opposite, b.time - a.time >= 0.16, b.time - a.time <= gap + 0.25 else { continue }
            let between = trusted.filter { a.time < $0.time && $0.time < b.time }
            guard !Self.breaksExchange(between) else { continue }
            let landings = between.filter { $0.kind == .bounce }
            if b.side == a.side {
                if let first = landings.first(where: { $0.side == side }),
                   let second = landings.first(where: { $0.time > first.time && $0.side == a.side }),
                   second.time - first.time >= 0.18 {
                    bridgedPasses.insert(b.id)
                    inferred.append(inference(.crossing, side: side, from: first.time, to: second.time,
                        evidence: [a, first, second, b], reason: "两次同向过网之间，两侧依次出现落台，可能漏掉一次反向回球。"))
                }
                continue
            }
            guard b.side == side else { continue }
            let bounce = trusted.first { $0.kind == .bounce && $0.side == side && $0.time >= a.time && $0.time < b.time }
            let strike = between.first { $0.kind == .strike && $0.side == side }
            let exit = between.first { $0.kind == .tableExit }
            let evidence = [a] + [bounce, strike, exit].compactMap { $0 } + [b]
            let lower = bounce?.time ?? a.time
            let sound = between.filter { ($0.kind == .impact || $0.kind == .softImpact) && $0.time > lower }
                .min { abs($0.time - (lower + b.time) / 2) < abs($1.time - (lower + b.time) / 2) }
            if strike == nil {
                inferred.append(inference(.strike, side: side, from: lower, to: b.time,
                    evidence: evidence + [sound].compactMap { $0 },
                    reason: "来球与下一次过网方向相反，推测接球方在此区间回击。" +
                        (sound == nil ? "标记取区间中点。" : "标记靠近区间内的声音峰值。"), estimate: sound?.time))
            }
            if bounce == nil && (strike != nil || sound != nil || exit != nil ||
                passes.contains(where: { $0.time > b.time && $0.time - b.time <= gap && $0.side == a.side })) {
                let upper = strike?.time ?? b.time
                inferred.append(inference(.bounce, side: side, from: a.time, to: upper,
                    evidence: evidence, reason: "依据两次反向过网，按正常回球顺序推测接球侧曾触台。落点和触台时刻待核对。",
                    estimate: a.time + (upper - a.time) * 0.33))
            }
        }
        events += observations + inferred
        let retained = Set(decisions.compactMap { $0.value == .retain ? $0.key : nil })
        var machine = RallyMachine(scope: scope, gap: gap, observations: observations, retained: retained)
        for event in trusted { machine.observe(event, missingReturn: bridgedPasses.contains(event.id), doubleEvidence: doubleEvidence[event.id]) }
        machine.finish(reason: "到达选段或分局边界")
        rejectedSequences += machine.rejected
        ballTransfers += machine.ballTransfers
        for transfer in machine.ballTransfers {
            if let index = events.lastIndex(where: { $0.id == transfer.crossing }) {
                let note = "这次过网后的球路一直朝同一侧，缺少发球或回击证据。随后接球侧另起交手，本段按疑似递球处理。"
                events[index].reason = events[index].observationReason + " " + note
            }
        }
        for clip in machine.clips {
            guard let summary = clip.reconstruction else { continue }
            let evidence = trusted.filter { summary.first <= $0.time && $0.time <= summary.last &&
                ![.activity, .pause, .impact, .softImpact].contains($0.kind) }.map(\.id)
            events.append(Event(time: (clip.start + summary.first) / 2, kind: .start, status: .inferred, reason: summary.start,
                                interval: clip.start...summary.first, sources: Array(evidence.prefix(3))))
            events.append(Event(time: (summary.last + clip.end) / 2, kind: .end, status: .inferred, reason: summary.end,
                                interval: summary.last...clip.end, sources: Array(evidence.suffix(3))))
        }
        proposals += machine.clips
    }

    private func inference(_ kind: Event.Kind, side: MatchSide, from start: Double, to end: Double,
                           evidence: [Event], reason: String, estimate: Double? = nil) -> Event {
        Event(time: estimate ?? (start + end) / 2, kind: kind, side: side, status: .inferred,
              reason: reason, interval: start...end, sources: evidence.sorted { $0.time < $1.time }.map(\.id))
    }
}

private struct RallyMachine {
    enum Phase { case idle, preparing, playing, pendingEnd, ended }
    let scope: AnalysisRange
    let gap: Double
    private(set) var clips: [Rally] = []
    private(set) var rejected: [RallyExplanation] = []
    private(set) var ballTransfers: [RallyReconstruction.BallTransfer] = []
    private var phase = Phase.idle
    private var activity: Double?
    private var lastPause: Double?
    private var sequence: [TimelineEvent] = []
    private var steps: [RallyDecision] = []
    private var terminal: TimelineEvent?
    private var extended = false
    private var trajectoryGaps: [AnalysisRange] = []
    private var secondBounce = false
    private var missingReturnEvidence: [TimelineEvent.Key] = []

    private let observations: [TimelineEvent]
    private let retained: Set<TimelineEvent.Key>
    init(scope: AnalysisRange, gap: Double, observations: [TimelineEvent], retained: Set<TimelineEvent.Key>) {
        self.observations = observations
        self.scope = scope
        self.gap = gap
        self.retained = retained
    }

    private func stamp(_ time: Double) -> String {
        String(format: "%02d:%05.2f", Int(time / 60), time.truncatingRemainder(dividingBy: 60))
    }

    private func continuity(from last: TimelineEvent, to next: TimelineEvent) -> [TimelineEvent.Key] {
        let duration = next.time - last.time
        guard duration <= gap * 2, terminal == nil,
              [.crossing, .strike, .bounce].contains(next.kind) else { return [] }
        let cues = observations.filter { $0.status == .observed && last.time < $0.time && $0.time < next.time }
        if RallyReconstruction.breaksExchange(cues) { return [] }
        if let moving = observations.last(where: { $0.status == .observed && $0.kind == .activity && $0.time <= last.time }) {
            if (next.kind == .crossing && moving.continuity.map({ $0.contains(last.time) && $0.contains(next.time) }) == true) ||
                moving.time > (lastPause ?? -1) { return [moving.id] }
            if duration <= gap * 1.65, next.kind == .crossing,
               let previous = sequence.last(where: { $0.kind == .crossing }), previous.side == next.side?.opposite,
               let pause = cues.last(where: { $0.kind == .pause }), next.time - pause.time < 1,
               let sound = cues.last(where: { [.impact, .softImpact].contains($0.kind) && next.time - $0.time < 0.55 }) {
                return [previous.id, pause.id, sound.id]
            }
        }
        return []
    }

    mutating func observe(_ event: TimelineEvent, missingReturn: Bool, doubleEvidence: [TimelineEvent.Key]?) {
        switch event.kind {
        case .activity:
            activity = event.time
            if sequence.isEmpty { phase = .preparing }
            return
        case .pause:
            lastPause = event.time
            if phase == .playing {
                phase = .pendingEnd
                steps.append(.init(time: event.time, title: "疑似结束", detail: "两端活动减弱，等待后续回球。", sources: [event.id]))
            }
            return
        case .impact, .softImpact, .start, .end: return
        default: break
        }

        if let last = sequence.last {
            let pause = event.time - last.time
            if let stopped = lastPause, stopped > last.time, let resumed = activity, resumed - stopped >= 0.85 {
                finish(reason: "两端活动减弱后重新开始，疑似复位。", trigger: event)
            } else if pause > gap + 0.25 {
                let support = continuity(from: last, to: event)
                if !support.isEmpty {
                    extended = true
                    trajectoryGaps.append(AnalysisRange(start: last.time, end: event.time))
                    steps.append(.init(time: event.time, title: "跨过漏检区间",
                        detail: String(format: "球路线索相隔 %.2f 秒。两端活动或反向回球支持接续，未见明确复位或新发球。中间板数待核对。", pause),
                        sources: [last.id] + support + [event.id]))
                } else {
                    finish(reason: String(format: "相隔 %.2f 秒，超过常规窗口 %.2f 秒，缺少接续依据或已有重新准备迹象。", pause, gap + 0.25), trigger: event)
                }
            }
        }

        switch event.kind {
        case .serviceLet:
            finish(reason: "重发球")
            return
        case .toss, .serve:
            if event.kind == .serve && sequence.last?.kind == .toss && event.side == sequence.last?.side {
                phase = .playing
            } else {
                finish(reason: "出现新的发球动作。", trigger: event)
                phase = event.kind == .toss ? .preparing : .playing
                let note = event.kind == .toss ? "出现抛球候选，结合后续球路判断是否发球。" : "出现发球候选。"
                steps.append(.init(time: event.time, title: "开始跟踪", detail: note, sources: [event.id]))
            }
        case .crossing, .strike, .bounce:
            let priorPass = sequence.last { $0.kind == .crossing }
            if missingReturn {
                let since = priorPass?.time ?? event.time
                missingReturnEvidence = sequence.filter { $0.time >= since && [.crossing, .bounce].contains($0.kind) }.map(\.id) + [event.id]
                steps.append(.init(time: event.time, title: "接续交手", detail: "两侧依次落台，可能漏掉一次反向过网。", sources: missingReturnEvidence))
            } else if let terminal, event.kind == .crossing, priorPass?.side == event.side,
                      (terminal.kind != .tableExit || event.time - terminal.time > 0.65),
               !sequence.contains(where: { $0.time > terminal.time && $0.kind == .strike }) {
                finish(reason: "疑似结束后出现同向新球，分界待核对。", trigger: event)
            } else if event.kind == .crossing, let priorPass, priorPass.side == event.side,
                      let lastPause, lastPause > priorPass.time, let activity, activity > lastPause {
                finish(reason: "同向来球之间有停顿和重新准备，暂分成两段。", trigger: event)
            }
            if sequence.isEmpty {
                steps.append(.init(time: event.time, title: "开始跟踪", detail: "从首个交手线索向前估计起点。", sources: [event.id]))
            } else if phase == .pendingEnd && event.kind != .bounce {
                steps.append(.init(time: event.time, title: "撤销疑似结束", detail: "后续出现回击线索，继续同一回合。",
                                   sources: [terminal?.id, event.id].compactMap { $0 }))
                terminal = nil
                secondBounce = false
            }
            if let doubleEvidence {
                secondBounce = true
                terminal = event
                steps.append(.init(time: event.time, title: "疑似二跳", detail: "同一轨迹两次同向落台，暂未见回击。", sources: doubleEvidence))
            }
            phase = terminal == nil ? .playing : .pendingEnd
        case .tableExit, .net, .long, .doubleBounce:
            guard !sequence.isEmpty else { return }
            terminal = event
            phase = .pendingEnd
            steps.append(.init(time: event.time, title: "疑似结束", detail: event.observationReason, sources: [event.id]))
        case .activity, .pause, .impact, .softImpact, .start, .end: return
        }
        sequence.append(event)
    }

    mutating func finish(reason: String, trigger: TimelineEvent? = nil) {
        defer {
            sequence.removeAll()
            steps.removeAll()
            terminal = nil
            secondBounce = false
            extended = false
            trajectoryGaps.removeAll()
            missingReturnEvidence.removeAll()
            phase = .ended
        }
        guard let first = sequence.first, let last = sequence.last else { return }
        let passes = sequence.filter { $0.kind == .crossing }
        let pair = zip(passes, passes.dropFirst()).first { a, b in
            a.side != nil && a.side == b.side?.opposite && b.time - a.time >= 0.16
        }
        let served = first.kind == .serve || first.kind == .toss
        let hit = sequence.first { hit in
            hit.kind == .strike && passes.contains { $0.time > hit.time && $0.side == hit.side }
        }
        let landing = sequence.first { $0.kind == .bounce }
        let active = activity.map { $0 <= last.time && $0 >= first.time - 1.4 } ?? false
        var weakRange: ClosedRange<Double>?
        let basis: RallyDecision
        if let (a, b) = pair {
            basis = .init(time: b.time, title: "双向过网",
                          detail: String(format: "相邻两次有效过网方向相反，相隔 %.2f 秒，满足至少 0.16 秒的间隔。", b.time - a.time),
                          sources: [a.id, b.id])
        } else if let hit, let pass = passes.first(where: { $0.time > hit.time && $0.side == hit.side }) {
            basis = .init(time: pass.time, title: "击球后过网", detail: "击球侧与随后过网的出球侧一致。", sources: [hit.id, pass.id])
        } else if let key = missingReturnEvidence.last {
            basis = .init(time: key.time, title: "落台支持接续", detail: "两次同向过网之间出现两侧落台，支持中间漏掉了一次回击。", sources: missingReturnEvidence)
        } else if served, let next = terminal ?? passes.first ?? landing {
            basis = .init(time: next.time, title: "发球及后续球路", detail: "发球候选后出现了" + next.title + "，可能是短回合。", sources: [first.id, next.id])
        } else if let pass = passes.first, let landing, terminal != nil || active {
            if let terminal, let transfer = ballTransfer(pass: pass, landing: landing, exit: terminal) {
                ballTransfers.append(transfer)
                let decision = RallyDecision(time: terminal.time, title: "疑似递球 · 跳过",
                    detail: "单向过网后球离台，随后由接球侧另起交手。未发现本段的发球或回击。",
                    sources: [pass.id, landing.id, terminal.id])
                rejected.append(RallyExplanation(existence: decision.title, start: "", end: reason, outcome: "不计分",
                    transitions: [], first: first.time, last: last.time, decisions: steps + [decision], qualification: decision))
                return
            }
            var sources = [pass.id, landing.id]
            if let terminal { sources.append(terminal.id) }
            else if let activity { sources.append(.init(time: activity, kind: .activity, side: nil)) }
            basis = .init(time: sources.map(\.time).max() ?? last.time, title: "局部球路",
                          detail: terminal == nil ? "过网、落台和双方活动互相支持。" : "过网和落台之后出现结束线索。", sources: sources)
        } else if passes.count == 1, let pass = passes.first,
                  let onset = observations.last(where: { $0.status == .observed && $0.kind == .activity &&
                      (0...1.4).contains(pass.time - $0.time) }),
                  let stop = observations.first(where: { $0.status == .observed && $0.kind == .pause && $0.time > onset.time }),
                  (0.45...2.4).contains(stop.time - pass.time),
                  let turn = observations.first(where: { $0.status == .uncertain && $0.kind == .strike &&
                      $0.side == pass.side?.opposite && (0.08...1.15).contains($0.time - pass.time) && $0.time < stop.time }) {
            // The weak reversal is context for review only. It never becomes a hit or a score.
            weakRange = onset.time...stop.time
            basis = .init(time: turn.time, title: "单次过网与接球侧动作",
                detail: "双方活动期间出现一次过网，接球端随后有存疑折返。保留片段供核对，发球、回击和得分均未确认。",
                sources: [onset.id, pass.id, turn.id, stop.id])
        } else {
            let failed = RallyDecision(time: last.time, title: "未独立成段",
                detail: "这段有 \(passes.count) 次过网。发球、往返或落台与后续动作的组合均未满足成段条件。",
                sources: sequence.map(\.id))
            rejected.append(RallyExplanation(existence: failed.title, start: "", end: reason, outcome: "",
                transitions: [], first: first.time, last: last.time, decisions: steps + [failed]))
            return
        }

        let lead = activity.flatMap { $0 <= first.time && first.time - $0 <= 2 ? $0 : nil } ?? first.time
        let start = max(scope.start, weakRange.map { $0.lowerBound - 1.9 } ?? (lead - (served ? 0.55 : 1.25)))
        let end = min(scope.end, weakRange?.upperBound ?? (last.time + (terminal == nil ? 0.85 : 0.45)))
        guard end - start >= Rally.minimumLength else { return }
        let supportedPlayWithGap = pair.map { confirmedExchangeAcrossGaps(from: $0.0, to: $0.1) } ?? false
        let strength = supportedPlayWithGap ? "双向过网 · 中间球路待核对" :
            pair != nil && !extended ? "较高 · 双向过网" : basis.title + "，待核对"
        var outcome = "待判分"
        if let terminal, let side = terminal.side, secondBounce || terminal.kind == .net || terminal.kind == .long {
            outcome = "疑似画面" + (side == .left ? "右侧" : "左侧") + "得分，需确认"
        }
        steps.append(basis)
        let finalTime = weakRange?.upperBound ?? last.time
        steps.append(.init(time: finalTime, title: "结束本段", detail: reason, sources: [last.id, trigger?.id].compactMap { $0 }))
        let explanation = RallyExplanation(existence: strength, start: served ? "发球动作附近" : "向前估计，待核对",
            end: weakRange != nil ? "按两端活动减弱估计，待核对" : (terminal == nil ? "末次球路附近，待核对" : "疑似结束，待核对"), outcome: outcome,
            transitions: steps.map { stamp($0.time) + " " + $0.detail }, first: first.time, last: finalTime,
            requiresReview: pair == nil || (extended && !supportedPlayWithGap), decisions: steps, qualification: basis,
            proposedRange: .init(start: start, end: end), hasExchange: pair != nil,
            trajectoryGaps: supportedPlayWithGap ? trajectoryGaps : nil)
        clips.append(Rally(start: start, end: end, score: Double(passes.count) * 3, impulseCount: 0,
                           isHighlightCandidate: passes.count >= 3, reactionStart: finalTime, motionEnd: finalTime,
                           reconstruction: explanation))
    }

    private func ballTransfer(pass: TimelineEvent, landing: TimelineEvent, exit: TimelineEvent) -> RallyReconstruction.BallTransfer? {
        guard let sender = pass.side, landing.side == sender.opposite, exit.kind == .tableExit,
              (0.10...0.65).contains(landing.time - pass.time), (0.06...0.40).contains(exit.time - landing.time),
              let activity = observations.last(where: {
                  $0.kind == .activity && $0.status == .observed && $0.time <= pass.time
              }), pass.time - activity.time <= 0.20,
              !sequence.contains(where: { retained.contains($0.id) }) else { return nil }
        let local = observations.filter { (pass.time - 1.95...exit.time + 0.24).contains($0.time) }
        // Activity begins as the ball is delivered. Earlier same-direction
        // tracks were obstructed and there is no independent serve contact.
        guard local.count(where: { $0.kind == .crossing && $0.side == sender && $0.status == .excluded &&
            (0.65...1.95).contains(pass.time - $0.time) }) >= 2,
            !local.contains(where: {
                if $0.kind == .serve || $0.kind == .toss { return $0.status != .excluded }
                return $0.kind == .impact && $0.status == .observed && $0.time >= pass.time - 0.55
            }) else { return nil }
        let following = Array(observations.lazy.filter {
            $0.kind == .crossing && $0.status == .observed && (exit.time...exit.time + 5.2).contains($0.time)
        }.prefix(3))
        guard following.count == 3, (1.45...4.3).contains(following[0].time - exit.time),
              following[0].side == sender.opposite, following[1].side == sender, following[2].side == sender.opposite,
              zip(following, following.dropFirst()).allSatisfy({ earlier, later in
                  (0.20...1.20).contains(later.time - earlier.time)
              }) else { return nil }
        return .init(crossing: pass.id, exit: exit.time, nextExchange: following[0].time)
    }

    private func confirmedExchangeAcrossGaps(from incoming: TimelineEvent, to reply: TimelineEvent) -> Bool {
        guard !trajectoryGaps.isEmpty, trajectoryGaps.allSatisfy({ incoming.time <= $0.start && $0.end <= reply.time }),
              sequence.contains(where: { $0.kind == .strike && $0.side == reply.side &&
                  incoming.time < $0.time && $0.time < reply.time }) else { return false }
        return trajectoryGaps.allSatisfy { gap in
            let impacts = observations.filter { $0.kind == .impact && $0.status == .observed &&
                (gap.start...gap.end).contains($0.time) }.map(\.time)
            return impacts.count >= 3 && zip(impacts, impacts.dropFirst()).allSatisfy { earlier, later in
                (0.17...1.10).contains(later - earlier)
            }
        }
    }
}

struct EndingFlight: Codable, Equatable, Sendable {
    let start: Double
    var end: Double
    let from: MatchSide

    static func coalesced(_ windows: [Self]) -> [Self] {
        var result: [Self] = []
        for side in [MatchSide.left, .right] {
            for window in windows.filter({ $0.from == side }).sorted(by: { $0.start < $1.start }) {
                if let last = result.last, last.from == side, window.start <= last.end {
                    result[result.count - 1].end = max(last.end, window.end)
                } else {
                    result.append(window)
                }
            }
        }
        return result.sorted { $0.start < $1.start }
    }
}

extension RallyReconstruction {
    enum ObservedPlay: String {
        case exchange = "画面已有往返球路"
        case shortPoint = "画面与击球声支持短回合"
    }

    static func hasGapEvidence(in gap: AnalysisRange, events: [Event], decisions: [Event.Key: Decision]) -> Bool {
        let observed = events.filter {
            gap.start <= $0.time && $0.time < gap.end && decisions[$0.id] != .exclude &&
                ($0.status == .observed || decisions[$0.id] == .retain)
        }
        if observed.contains(where: { [.crossing, .serve, .net, .long, .tableExit].contains($0.kind) }) { return true }
        // Player movement and toss-shaped objects also occur during retrieval. Keep
        // visually weak sections in review when the recording has a rally-like beat.
        let impacts = observed.filter { $0.kind == .impact }.map(\.time).sorted()
        let paired = zip(impacts, impacts.dropFirst()).filter { (0.16...1.1).contains($1 - $0) }
        return paired.count >= 2 || (paired.count == 1 && observed.contains { $0.kind == .activity })
    }

    static func isObstructedRecovery(in range: AnalysisRange, events: [Event],
                                     decisions: [Event.Key: Decision]) -> Bool {
        guard !hasGapEvidence(in: range, events: events, decisions: decisions) else { return false }
        let blocked = events.filter {
            range.start <= $0.time && $0.time < range.end && $0.status == .excluded &&
                decisions[$0.id] != .retain && $0.reason.hasPrefix("网下前景连续大面积移动")
        }
        return blocked.contains { serve in
            guard serve.kind == .serve, let side = serve.side else { return false }
            return blocked.count {
                $0.kind == .crossing && $0.side == side && (0.08...1.1).contains($0.time - serve.time)
            } >= 2
        }
    }

    /// Reassess existence independently of the suggested cut and point outcome.
    static func observedPlay(in clip: Rally, events: [Event], flights: [EndingFlight],
                             decisions: [Event.Key: Decision]) -> ObservedPlay? {
        let end = min(clip.end, clip.pointTime + 0.65)
        // Only a return already in flight may finish beyond the estimated point window.
        let receiveLimit = min(clip.end, end + 0.35)
        let window = events.filter { clip.start <= $0.time && $0.time <= receiveLimit && decisions[$0.id] != .exclude }
        let local = window.filter { $0.time <= end }
        let observed = local.filter { $0.status == .observed || decisions[$0.id] == .retain }
        let passes = observed.filter { $0.kind == .crossing }
        let hits = observed.filter { $0.kind == .impact }.map(\.time)

        func supports(_ flight: EndingFlight, pass: Event) -> Bool {
            pass.side == flight.from && flight.start - 0.04 <= pass.time && pass.time <= flight.end + 0.08
        }

        func separatePlays(from start: Double, to end: Double) -> Bool {
            var pause: Double?
            for cue in observed where start <= cue.time && cue.time <= end {
                if [.net, .long, .serviceLet, .serve].contains(cue.kind) { return true }
                if cue.kind == .pause { pause = cue.time }
                if cue.kind == .activity, let pause, cue.time - pause >= 0.8 { return true }
            }
            return false
        }

        let rejectedPasses = events.filter { $0.kind == .crossing && decisions[$0.id] == .exclude }
        let tracks = flights.filter { flight in
            clip.start <= flight.start && flight.start <= end && flight.end <= receiveLimit &&
                flight.end - flight.start >= 0.12 &&
                !rejectedPasses.contains { supports(flight, pass: $0) }
        }
        let localFlights = tracks.filter { $0.end <= end }
        // A quiet serve can produce just one crossing in the recording. Require
        // the whole visible sequence around it instead of accepting a crossing alone.
        for pass in passes {
            guard let sender = pass.side,
                  let flight = localFlights.first(where: {
                      $0.from == sender && $0.start - 0.07 <= pass.time && pass.time <= $0.end &&
                          $0.end - $0.start >= 0.15
                  }),
                  let contact = observed.last(where: {
                      $0.kind == .strike && $0.side == sender && (0.04...0.24).contains(pass.time - $0.time)
                  }),
                  observed.contains(where: {
                      [.toss, .serve].contains($0.kind) && $0.side == sender && (0.18...0.85).contains(contact.time - $0.time)
                  }),
                  let landing = observed.first(where: {
                      $0.kind == .bounce && $0.side == sender.opposite &&
                          (0.10...0.42).contains($0.time - pass.time) && abs($0.time - flight.end) <= 0.15
                  }),
                  let exit = observed.first(where: {
                      $0.kind == .tableExit && (0.06...0.22).contains($0.time - landing.time) &&
                          abs($0.time - clip.pointTime) <= 0.24
                  }),
                  !separatePlays(from: pass.time, to: exit.time),
                  !passes.contains(where: { $0.side == sender.opposite && (pass.time...exit.time).contains($0.time) })
            else { continue }
            return .shortPoint
        }
        for flight in localFlights {
            let pass = passes.first { supports(flight, pass: $0) }
            let launch = hits.last { (-0.20...0.12).contains($0 - flight.start) }
            let returning = localFlights.contains { reply in
                guard reply.from == flight.from.opposite, (0.03...0.92).contains(reply.start - flight.end),
                      !separatePlays(from: flight.end, to: reply.start) else { return false }
                let replyPass = passes.contains { supports(reply, pass: $0) }
                let replyHit = hits.contains { (-0.26...0.12).contains($0 - reply.start) }
                return (pass != nil && replyPass) || (launch != nil && (replyPass || (pass != nil && replyHit)))
            }
            if returning { return .exchange }

            // A noisy crossing can be missed by the shape filter while several
            // moving ball samples and a nearby impact still support its direction.
            if launch != nil, flight.end - flight.start >= 0.24,
               local.contains(where: { $0.kind == .crossing && supports(flight, pass: $0) }),
               passes.contains(where: { reply in
                   reply.side == flight.from.opposite && (0.10...0.82).contains(reply.time - flight.end) &&
                       !separatePlays(from: flight.end, to: reply.time)
               }) { return .exchange }

            guard let pass, let launch, launch < pass.time, flight.end - flight.start >= 0.27,
                  let active = observed.first(where: {
                      $0.kind == .activity && $0.time <= pass.time &&
                          $0.continuity.map { $0.contains(launch) && $0.upperBound >= flight.end + 0.25 } == true
                  }) else { continue }
            let landing = observed.first { $0.kind == .bounce && $0.side == flight.from.opposite &&
                (0.08...0.52).contains($0.time - pass.time) }
            let receiving = observed.contains { $0.kind == .strike && $0.side == flight.from.opposite &&
                (0.18...0.58).contains($0.time - pass.time) }
            let exitsAfterLanding = landing.map { landing in
                observed.contains { $0.kind == .tableExit && (0.06...0.34).contains($0.time - landing.time) }
            } ?? false
            let toss = observed.contains { ($0.kind == .toss || $0.kind == .serve) && $0.side == flight.from &&
                (0.18...0.85).contains(launch - $0.time) }
            if toss && (receiving || exitsAfterLanding) { return .shortPoint }

            // Some serves have no tracked toss. Keep a short point only when two
            // later contacts add evidence while both players are still active.
            let nextHits = hits.filter { (0.45...1.10).contains($0 - pass.time) }
            if launch - active.time >= 0.65, let first = nextHits.first, let last = nextHits.last,
               (0.13...0.45).contains(last - first), let span = active.continuity, span.upperBound >= last + 0.35,
               !separatePlays(from: launch, to: last) { return .shortPoint }
        }

        // A receiving strike and an opposite track can corroborate the return
        // without relying on a second clean crossing or on sound from nearby tables.
        for incoming in localFlights where incoming.end - incoming.start >= 0.24 {
            guard let pass = passes.first(where: { supports(incoming, pass: $0) }),
                  let serve = observed.last(where: {
                      [.toss, .serve].contains($0.kind) && $0.side == incoming.from &&
                          (0.15...0.85).contains(incoming.start - $0.time)
                  }) else { continue }
            for reply in tracks where reply.from == incoming.from.opposite && reply.end - reply.start >= 0.20 &&
                    (0...0.42).contains(reply.start - incoming.end) {
                guard observed.contains(where: {
                    $0.kind == .strike && $0.side == reply.from && abs($0.time - reply.start) <= 0.16 &&
                        (0.15...0.68).contains($0.time - pass.time)
                }), observed.contains(where: {
                    $0.kind == .activity && $0.continuity.map { $0.contains(incoming.start) && $0.contains(reply.end) } == true
                }) else { continue }
                let interrupted = window.contains { event in
                    guard serve.time < event.time && event.time <= reply.end else { return false }
                    if event.kind == .crossing && event.status == .excluded && decisions[event.id] != .retain {
                        return supports(reply, pass: event) || supports(incoming, pass: event)
                    }
                    return (event.status == .observed || decisions[event.id] == .retain) &&
                        [.serve, .pause, .net, .long, .serviceLet].contains(event.kind)
                }
                if !interrupted { return .exchange }
            }
        }
        return nil
    }

    // Only revisit sound-only fallback clips after their neighbours are fixed.
    // A short flight is evidence of continuing play, never an inferred hit or point.
    private func reconsiderEnding(_ clip: inout Rally, flights: [EndingFlight], limit: Double) {
        guard !clip.keepsTimingOnAnalysis, !clip.visualVerified, clip.motionEnd == nil,
              let impact = clip.lastImpact, var explanation = clip.reconstruction else { return }
        let stop = min(limit, impact + 3.2)
        let local = events.filter { impact <= $0.time && $0.time < stop && $0.status != .inferred }
        guard !local.contains(where: { $0.kind == .impact && $0.time == impact && $0.status == .excluded }),
              let pass = local.first(where: { $0.kind == .crossing && $0.status != .excluded &&
                  $0.time <= min(clip.end + 0.20, impact + 1.4) }),
              let anchor = flights.first(where: { $0.from == pass.side && $0.start >= clip.start &&
                  $0.start <= pass.time + 0.12 && $0.end >= pass.time - 0.12 && $0.end < stop }) else { return }

        // Stop at a new service, a reviewed interruption, a rejected crossing,
        // or an observed end. Never connect motion through a sustained reset.
        let boundary = local.first { event in
            if event.kind == .serviceLet || (event.kind == .crossing && event.status == .excluded) { return true }
            guard event.status == .observed else { return false }
            if event.kind == .tableExit { return event.followedByReturn != true }
            if event.kind == .activity {
                return local.contains { $0.status == .observed && $0.kind == .pause &&
                    event.time - $0.time >= 0.85 }
            }
            return [.serve, .toss, .net, .long].contains(event.kind)
        }?.time ?? stop
        // A pause is soft evidence. Allow time for the receiver to finish the
        // stroke, but do not borrow tracks from the lull before a restart.
        let trackLimit = local.first { pause in
            pause.kind == .pause && pause.status == .observed &&
                local.contains { $0.kind == .activity && $0.status == .observed && $0.time - pause.time >= 0.85 }
        }.map { min(boundary, $0.time) } ?? boundary
        guard anchor.end < trackLimit else { return }
        var chain = [anchor]
        var last = anchor
        for flight in flights where flight.start > anchor.end && flight.end < trackLimit {
            guard flight.start - last.end <= 1.25 else { break }
            guard flight.end > last.end else { continue }
            chain.append(flight)
            last = flight
        }
        // An uncertain pass alone cannot move the cut. Require independent
        // opposite travel later, without promoting either observation to a hit.
        guard pass.status == .observed || chain.contains(where: { $0.from != pass.side }) else { return }
        let estimate = min(boundary, last.end + 0.45)
        guard estimate > clip.endWithoutReaction, estimate > clip.pointTime + 0.35 else { return }
        let sound = local.first { $0.kind == .impact && $0.time == impact && $0.status == .observed }
        let sources = [sound?.id, pass.id].compactMap { $0 }
        var steps = [RallyDecision(time: clip.pointTime, title: "原声音结束估计",
            detail: "末次声音峰值在 " + sequenceTime(impact) + "，原估计结束于 " + sequenceTime(clip.pointTime) + "。后续仍有主桌附近的移动轨迹。",
            sources: sources)]
        for flight in chain {
            let direction = flight.from == .left ? "左→右" : "右→左"
            steps.append(.init(time: flight.end, title: "末段短轨迹 · " + direction,
                detail: sequenceTime(flight.start) + " – " + sequenceTime(flight.end) +
                    "，连续亮点沿球台长轴移动。仅用于检查是否截尾，无法单独确认过网或击球。"))
        }
        let note = "最后一段可用轨迹到 " + sequenceTime(last.end) + "，向后最多预留 0.45 秒供接球，估计结束于 " +
            sequenceTime(estimate) + "。另按设置保留回合后画面。请核对末板和实际得分时刻。"
        steps.append(.init(time: estimate, title: "推迟结束 · 待核对", detail: note, sources: sources))
        explanation.originalAudioPoint = clip.pointTime
        explanation.originalAudioEnd = clip.endWithoutReaction
        explanation.nextService = events.first { event in
            event.time > estimate && event.status == .observed &&
                [.serve, .toss, .serviceLet].contains(event.kind)
        }?.time
        clip.end = max(clip.end, estimate)
        clip.motionEnd = estimate
        clip.reactionStart = estimate
        explanation.last = estimate
        explanation.end = note
        explanation.requiresReview = true
        explanation.endingReview = steps
        explanation.cutNotes = (explanation.cutNotes ?? []) + [note]
        clip.reconstruction = explanation
    }

    private func limitAudioOverhang(_ audio: Rally, in clip: inout Rally) {
        guard !audio.visualVerified, audio.motionEnd == nil, let evidence = clip.reconstruction,
              evidence.hasExchange == true, let originalRange = evidence.proposedRange,
              let pause = events.first(where: {
                  $0.kind == .pause && $0.status == .observed && (0.55...1.55).contains($0.time - evidence.last)
              }),
              audio.end - pause.time >= 2.3 else { return }
        let impactsAfterPause = audio.detectedImpacts.filter { $0 > pause.time }
        guard impactsAfterPause.count >= 2,
              !events.contains(where: {
                  pause.time < $0.time && $0.time < audio.end && $0.status == .observed &&
                      [.activity, .serve, .toss, .crossing, .strike, .bounce].contains($0.kind)
              }) else { return }

        // The sound candidate outlives the exchange and the activity pause.
        // Keep the visual evidence, estimate the boundary, and let the configured
        // reaction time be added separately.
        var explanation = evidence
        let lastSupported = audio.detectedImpacts.last {
            evidence.last <= $0 && $0 <= pause.time
        } ?? evidence.last
        let estimate = max(evidence.last, min(pause.time, lastSupported + 0.30))
        let note = "双方活动在 " + sequenceTime(pause.time) + " 减弱，后续响声缺少新交手证据。原声音候选到 " +
            sequenceTime(audio.end) + "，将结束估计收回至 " + sequenceTime(estimate) + "，另按设置保留回合后画面。"
        let noteSources = [pause.id] + events.filter {
            $0.status == .observed && $0.kind == .impact && impactsAfterPause.contains($0.time)
        }.map(\.id)
        explanation.end = "按结束前活动与声音估计，待核对"
        explanation.requiresReview = true
        explanation.endingReview = [.init(time: estimate, title: "缩短声音候选尾部 · 待核对",
                                           detail: note, sources: noteSources)]
        explanation.cutNotes = (explanation.cutNotes ?? []) + [note]
        clip.reconstruction = explanation
        clip.end = max(originalRange.end, estimate)
        clip.motionEnd = estimate
        clip.reactionStart = estimate
        clip.detectedImpacts = audio.detectedImpacts.filter { $0 <= estimate }
        clip.impulseCount = clip.detectedImpacts.count
        clip.lastImpact = clip.detectedImpacts.last
    }

    // A peak can be a footstep, a ball on the floor, or a real one-shot
    // point. In video mode retain a candidate only if another observation
    // helps distinguish the latter.
    private func isolatedImpact(in clip: Rally, scope: AnalysisRange, flights: [EndingFlight]) -> Event.Key? {
        guard !clip.visualVerified, clip.motionEnd == nil, clip.impulseCount == 1,
              let impact = clip.lastImpact else { return nil }
        let start = max(scope.start, clip.start - 0.5)
        let end = min(scope.end, clip.end + 0.5)
        let local = events.filter { start <= $0.time && $0.time < end && $0.status != .excluded && $0.status != .inferred }
        guard let peak = local.first(where: { $0.kind == .impact && abs($0.time - impact) < 0.12 }),
              !local.contains(where: { event in
                  switch event.kind {
                  case .impact, .softImpact: return abs(event.time - peak.time) > 0.12
                  case .crossing: return true
                  case .serve, .toss, .bounce, .strike, .tableExit, .net, .long:
                      return event.status == .observed
                  default: return false
                  }
              }),
              !flights.contains(where: { start <= $0.start && $0.end < end }) else { return nil }
        return peak.id
    }

    /// Retain legacy candidates with supporting evidence. Bound padding by adjacent evidence.
    func reconcile(_ legacy: [Rally], scopes: [AnalysisRange], protected: [Rally],
                   flights: [EndingFlight] = [], onIsolatedImpact: (Event.Key) -> Void = { _ in }) -> [Rally] {
        var result: [Rally] = []
        for scope in scopes {
            let fixed = protected.filter { $0.end > scope.start && $0.start < scope.end }
            let original = legacy.filter { scope.start <= $0.pointTime && $0.pointTime < scope.end }
            var proposed = proposals.filter { clip in
                guard let evidence = clip.reconstruction, scope.start <= evidence.first, evidence.last < scope.end else { return false }
                return !fixed.contains { $0.start <= evidence.last && evidence.first < $0.end }
            }
            var remaining: [Rally] = []
            for var old in original {
                if fixed.contains(where: {
                    ($0.start <= old.pointTime && old.pointTime <= $0.end) || old.repeatsReviewedExchange($0)
                }) { continue }
                let matches = proposed.indices.filter { i in
                    guard let evidence = proposed[i].reconstruction else { return false }
                    return old.start <= evidence.last && old.end >= evidence.first
                }
                if let first = matches.first, let last = matches.last {
                    let note = "合并原检测片段 " + sequenceTime(old.start) + " – " + sequenceTime(old.end)
                    for i in matches {
                        let notes = proposed[i].reconstruction?.cutNotes ?? []
                        proposed[i].reconstruction?.cutNotes = notes + [note]
                    }
                    proposed[first].start = min(proposed[first].start, old.start)
                    proposed[last].end = max(proposed[last].end, old.end)
                    if first == last {
                        proposed[first].detectedImpacts = old.detectedImpacts
                        proposed[first].impulseCount = old.impulseCount
                        proposed[first].lastImpact = old.lastImpact
                        proposed[first].observedServeSide = old.observedServeSide
                        limitAudioOverhang(old, in: &proposed[first])
                    }
                    continue
                }
                if old.softAudioRecovery == true, !old.visualVerified, ballTransfers.contains(where: { transfer in
                    old.start <= transfer.crossing.time && transfer.exit <= old.end &&
                        abs(old.pointTime - transfer.exit) <= 1.1 && old.end < transfer.nextExchange
                }) { continue }
                let related = events.filter { old.start <= $0.time && $0.time < old.end && $0.status != .inferred }
                if related.contains(where: { $0.status == .excluded }),
                   !related.contains(where: { $0.status == .observed && [.crossing, .strike, .impact, .softImpact].contains($0.kind) }) {
                    continue
                }
                if let peak = isolatedImpact(in: old, scope: scope, flights: flights) {
                    onIsolatedImpact(peak)
                    continue
                }
                old.reconstruction = RallyExplanation(existence: old.visualVerified ? "完整球路" : "原检测候选，待核对",
                    start: "沿用原检测入点", end: "沿用原检测出点", outcome: "待判分",
                    transitions: ["保留画面或声音检测到的片段，未形成更完整的交手序列。"],
                    first: old.start, last: old.pointTime)
                remaining.append(old)
            }
            // An audio clip may start inside a continuing exchange after visual tracking
            // disappears. Require motion across the seam and close to its first impact.
            remaining = remaining.filter { tail in
                guard let hit = tail.detectedImpacts.first, tail.end <= scope.end,
                      !events.contains(where: { $0.kind == .impact && $0.time == hit && $0.status == .excluded }),
                      let i = proposed.lastIndex(where: { ($0.reconstruction?.last ?? .infinity) <= tail.start }),
                      var explanation = proposed[i].reconstruction,
                      explanation.hasExchange == true, explanation.continuation == nil,
                      (0...1.0).contains(tail.start - explanation.last),
                      (0...4.0).contains(hit - explanation.last),
                      !fixed.contains(where: { $0.start < tail.end && $0.end > explanation.last }),
                      !proposed.contains(where: { $0.start > explanation.last && $0.start < tail.end }),
                      let motion = events.last(where: { e in
                          guard e.kind == .activity, e.status == .observed, e.time >= scope.start,
                                e.time <= explanation.last, let span = e.continuity else { return false }
                          return span.contains(explanation.last) && span.upperBound >= max(tail.start + 0.4, hit - 1.0)
                      }),
                      !events.contains(where: { e in
                          explanation.last < e.time && e.time < tail.end &&
                          (e.kind == .serviceLet || (e.status == .observed && [.toss, .serve, .net, .long, .tableExit].contains(e.kind)))
                      }) else { return true }
                let note = "接续待核对 · " + sequenceTime(explanation.last) + " 后球路中断，但两端扩大观察区的活动覆盖原片段交界，未见新发球。接入 " +
                    sequenceTime(tail.start) + " 起的声音片段，首个峰值 " + sequenceTime(hit) + "。未补造中间击球。"
                explanation.requiresReview = true
                explanation.cutNotes = (explanation.cutNotes ?? []) + [note]
                explanation.continuation = .init(time: tail.start, title: "上次剪辑接续声音片段", detail: note,
                    sources: [motion.id] + events.filter { $0.time == hit && $0.kind == .impact && $0.status == .observed }.map(\.id))
                proposed[i].reconstruction = explanation
                proposed[i].end = max(proposed[i].end, tail.end)
                proposed[i].motionEnd = tail.pointTime
                proposed[i].reactionStart = tail.endWithoutReaction
                proposed[i].detectedImpacts += tail.detectedImpacts
                proposed[i].impulseCount += tail.impulseCount
                proposed[i].lastImpact = tail.lastImpact
                return false
            }
            var ordered = (proposed + remaining).sorted { $0.pointTime < $1.pointTime }
            for i in ordered.indices {
                let point = ordered[i].pointTime
                let lower = fixed.filter { $0.end <= point }.map(\.end).max() ?? scope.start
                let upper = fixed.filter { $0.start > point }.map(\.start).min() ?? scope.end
                ordered[i].start = max(scope.start, lower, ordered[i].start)
                ordered[i].end = min(scope.end, upper, ordered[i].end)
                let notes = ordered[i].reconstruction?.cutNotes ?? []
                ordered[i].reconstruction?.cutNotes = notes +
                    ["可用范围受选段、分局和保留剪点限制，范围为 " + sequenceTime(lower) + " – " + sequenceTime(upper)]
            }
            for i in ordered.indices where i > 0 && ordered[i - 1].end > ordered[i].start {
                let a = ordered[i - 1], b = ordered[i]
                let cut = max(b.start, min(a.end, (a.pointTime + max(b.start, b.reconstruction?.first ?? b.start)) / 2))
                ordered[i - 1].end = cut
                ordered[i].start = cut
                ordered[i - 1].reconstruction?.cutNotes?.append("与下一段重叠，在 " + sequenceTime(cut) + " 分开")
                ordered[i].reconstruction?.cutNotes?.append("与上一段重叠，在 " + sequenceTime(cut) + " 分开")
            }
            let fallback = Set(remaining.map(\.id))
            for i in ordered.indices where fallback.contains(ordered[i].id) && !flights.isEmpty {
                let next = i + 1 < ordered.count ? ordered[i + 1].start : scope.end
                let protectedStart = fixed.filter { $0.start > ordered[i].pointTime }.map(\.start).min() ?? scope.end
                reconsiderEnding(&ordered[i], flights: flights, limit: min(next, protectedStart, scope.end))
            }
            result += ordered.filter { $0.duration >= Rally.minimumLength }
        }
        return result.sorted { $0.start < $1.start }
    }
}

/// Refine automatic cuts against the original time-ordered observations. The
/// initial cut is a search hint, not evidence of a serve or of a dead ball.
enum RallyPhaseReview {
    private struct Exchange {
        var flights: [EndingFlight]
        var first: Double { flights[0].start }
        var last: Double { flights[flights.count - 1].end }
        var returned: Bool {
            zip(flights, flights.dropFirst()).contains { a, b in
                a.from != b.from && b.start >= a.end - 0.04 && b.start - a.start >= 0.20
            }
        }
    }

    private static func terminal(_ e: TimelineEvent) -> Bool {
        [.net, .long, .doubleBounce, .tableExit].contains(e.kind)
    }

    // A toss alone is not play. A tracked outgoing ball starts play, a
    // return keeps it live. A terminal event or a fresh serve breaks the run.
    private static func exchanges(_ flights: [EndingFlight], events: [TimelineEvent]) -> [Exchange] {
        var runs: [Exchange] = []
        for flight in flights where flight.end - flight.start >= 0.14 {
            if let last = runs.last?.last, flight.start - last <= 1.35 {
                let reset = events.contains { e in
                    last - 0.08 <= e.time && e.time < flight.start &&
                        (terminal(e) || e.kind == .serve || (e.kind == .pause && flight.start - last > 0.5))
                }
                if !reset {
                    if flight.end > last { runs[runs.count - 1].flights.append(flight) }
                    continue
                }
            }
            runs.append(Exchange(flights: [flight]))
        }
        return runs
    }

    static func refine(_ cuts: [Rally], scopes: [AnalysisRange], observations: [TimelineEvent],
                       paths: [EndingFlight], blocked: [AnalysisRange], movement: [AnalysisRange]) -> [Rally] {
        let barriers = blocked + observations.filter { $0.kind == .serviceLet }.map {
            AnalysisRange(start: $0.time, end: $0.time.nextUp)
        }
        var result: [Rally] = []
        for (i, clip) in cuts.enumerated() {
            guard !clip.keepsTimingOnAnalysis, !clip.excludedAsDuplicate, !clip.visualVerified,
                  let proof = clip.reconstruction, proof.joinedAt == nil, proof.serviceStartRepair == nil,
                  proof.continuation == nil,
                  let scope = scopes.first(where: { $0.start <= clip.start && clip.end <= $0.end }),
                  !barriers.contains(where: { $0.start < clip.end && clip.start < $0.end }) else {
                result.append(clip)
                continue
            }
            var lo = max(scope.start, clip.start - 3.5, result.last?.end ?? scope.start)
            var limit = min(scope.end, proof.nextService ?? scope.end, proof.reactionEndLimit ?? scope.end)
            if i + 1 < cuts.count { limit = min(limit, cuts[i + 1].start) }
            for fence in barriers {
                if fence.end <= clip.start { lo = max(lo, fence.end) }
                if fence.start >= clip.end { limit = min(limit, fence.start) }
            }
            let hi = min(limit, clip.end + 3.5)
            guard lo <= clip.start, hi >= clip.end else { result.append(clip); continue }
            let events = Array(observations[observations.firstIndex(atOrAfter: lo, by: \.time)...].prefix { $0.time < hi })
            let tracks = paths[paths.firstIndex(atOrAfter: lo, by: \.start)...].prefix { $0.start < hi }.filter { $0.end <= hi }
            let motion = movement.filter { $0.start < hi && $0.end > lo }
            if var revised = refine(clip, events: events, tracks: tracks, motion: motion, lower: lo, upper: hi) {
                if revised.end != clip.end { revised.reconstruction?.reactionEndLimit = limit }
                result.append(revised)
            }
        }
        return result
    }

    private static func refine(_ clip: Rally, events: [TimelineEvent], tracks: [EndingFlight],
                               motion: [AnalysisRange], lower: Double, upper: Double) -> Rally? {
        guard var proof = clip.reconstruction else { return clip }
        let local = events.filter { clip.start <= $0.time && $0.time < clip.end }
        let strikes = local.filter { $0.kind == .strike }
        let bouts = motion.filter { $0.start < clip.end && $0.end > clip.start }
        let runs = exchanges(tracks, events: events).filter { $0.first < clip.end && $0.last > clip.start }
        let shortServe = local.contains { $0.kind == .serve || terminal($0) }
        // No table flight, swing, player movement or terminal event. A nearby
        // audio peak or isolated toss cannot establish a scoring point.
        let ballCues = local.filter { $0.kind == .crossing || $0.kind == .bounce }
        let burst = (ballCues.last?.time ?? 0) - (ballCues.first?.time ?? 0)
        let uncorroborated = ballCues.isEmpty ||
            (ballCues.count > 1 && burst < 0.5 && !local.contains { $0.kind == .impact })
        if proof.endingReview == nil, runs.isEmpty, strikes.isEmpty, bouts.isEmpty, !shortServe, local.count > 1, uncorroborated {
            return nil
        }
        guard let run = runs.max(by: { a, b in
            weight(a, in: clip) < weight(b, in: clip)
        }) else { return clip }
        let nearby = events.filter { $0.time >= run.first - 0.7 && $0.time <= run.last + 0.65 }
        let swings = nearby.filter { $0.kind == .strike }
        let active = motion.filter { $0.start < run.last + 0.35 && $0.end > run.first - 0.35 }
        // A sound-based clip may include the pickup before a short serve.
        // Keep extra lead when there is only one tracked pass. Require an
        // actual crossing, a quiet break and support on both sides of contact.
        // A weak audio candidate can end just after the first visible
        // crossing. Do not let a pair of old sounds anchor the whole clip.
        let lateServe = clip.softAudioRecovery == true && proof.qualification == nil &&
            proof.endingReview == nil && runs.count == 1 && run.flights.count == 1 &&
            run.first - clip.start > 4 && run.first > proof.last + 0.7 &&
            (0...1).contains(clip.end - run.last) && ballCues.count == 1 &&
            ballCues[0].kind == .crossing && (run.first...run.last).contains(ballCues[0].time) &&
            !shortServe && !strikes.contains { (0...1.8).contains(run.first - $0.time) } &&
            local.contains { $0.kind == .softImpact && (0.5...1.6).contains(run.first - $0.time) } &&
            nearby.contains { $0.kind == .toss && $0.time >= run.first } &&
            !events.contains { run.last < $0.time && $0.time <= run.last + 1.6 &&
                ($0.kind == .serve || $0.kind == .pause || terminal($0)) }
        let singleAfterBreak = runs.count == 1 && run.flights.count == 1 && run.first - clip.start > 4 &&
            local.contains { $0.kind == .pause && $0.time < run.first - 2 } &&
            !strikes.contains { $0.time < run.first && $0.time > run.first - 2 } &&
            nearby.contains { $0.kind == .crossing } &&
            local.contains { ($0.kind == .impact || $0.kind == .softImpact) && (0...1.6).contains(run.first - $0.time) } &&
            local.contains { ($0.kind == .impact || $0.kind == .softImpact) && (0...1.6).contains($0.time - run.last) }
        // A silent one-way serve with a visible landing is a legitimate
        // short point, but gives no independent evidence for moving its cuts.
        guard lateServe || singleAfterBreak || !swings.isEmpty || (!active.isEmpty && run.flights.count > 1),
              lateServe || singleAfterBreak || run.returned || run.flights.count >= 2 || !active.isEmpty || shortServe else { return clip }

        // Preparation starts just before the final toss that leads into
        // contact. Ignore earlier pickup movement separated by a pause.
        let prep = events.filter { run.first - 1.25 <= $0.time && $0.time <= run.first }
        let toss = prep.last { $0.kind == .toss || $0.kind == .serve }
        let release = toss.flatMap { t in
            prep.contains { $0.kind == .pause && $0.time > t.time } ? nil : t.time
        }
        var start = clip.start
        let lead = run.first - start
        let previousPlay = runs.contains { $0.last < run.first && $0.flights.count >= 2 } ||
            local.contains { $0.time < run.first - 1.3 && ($0.kind == .serve || terminal($0)) }
        let activeLead = bouts.contains { $0.start < run.first - 0.5 && $0.end >= run.first - 0.5 }
        let earlyStroke = strikes.contains { $0.time < run.first - 1.25 }
        if lead > 2.25, !previousPlay, !activeLead, !earlyStroke || lead > 4.0 {
            start = max(start, min(run.first - (singleAfterBreak ? 2.1 : 1.65), (release ?? run.first) - 0.95))
        } else if lead < 1.25, run.first >= lower, lead >= -1.8,
                  lead >= 0 || clip.duration < 3 || active.contains(where: { $0.start < start && $0.end > start }) {
            // If the toss and the first stroke are already in view, do
            // not drag a short independent service into preceding dead time.
            let prepared = proof.requiresReview == false && lead > 0.7 && (release ?? run.first) >= clip.start
            let proposed = prepared ? clip.start : max(lower, min(run.first - 1.65, (release ?? run.first) - 0.9))
            if !events.contains(where: { proposed <= $0.time && $0.time < clip.start &&
                (terminal($0) || $0.kind == .pause || $0.kind == .serve) }) {
                start = min(start, proposed)
            }
        }

        // An audio-only cut can begin after the toss and run on into
        // unrelated sounds. Follow the same uninterrupted movement into
        // a multi-shot exchange, never back through a reset or earlier play.
        let audioExchange = proof.qualification == nil && proof.endingReview == nil &&
            clip.motionEnd == nil && !clip.detectedImpacts.isEmpty && run.returned &&
            run.flights.count >= 3 && !previousPlay && (0...2.4).contains(run.first - start)
        if audioExchange, let bout = active.last(where: {
            (0...1.5).contains(start - $0.start) && $0.end >= run.first && $0.end - $0.start >= 1.5
        }), let earlyToss = events.last(where: {
            $0.kind == .toss && $0.time < start && abs($0.time - bout.start) <= 0.6
        }) {
            let proposed = max(lower, min(bout.start, earlyToss.time) - 0.45)
            if !events.contains(where: { proposed <= $0.time && $0.time < run.first &&
                (terminal($0) || [.pause, .serve, .serviceLet, .crossing].contains($0.kind)) }) {
                start = min(start, proposed)
                proof.start = "按连续动作补回抛球准备"
            }
        }

        // Inspect the actual last exchange, even when it straddles the cut.
        // Reaction padding is still added once by the normal export pipeline.
        let finish = nearby.first { $0.time >= run.last - 0.15 && terminal($0) }
        var last = max(run.last, finish?.time ?? run.last)
        if finish == nil, let swing = swings.last { last = max(last, swing.time) }
        var cut = clip
        let followingPlay = runs.contains { $0.first > run.last && $0.flights.count >= 2 }
        let boundary = min(upper, last + 0.55)
        let fullTail = clip.end - last
        // A previous high-resolution tail check owns only the out point.
        if lateServe && !previousPlay && !activeLead && upper >= run.last + 1.4 {
            // Only a start is visible. Keep the possible short point for
            // review, leaving the actual result and score undecided.
            start = max(lower, run.first - 1.65)
            last = run.last + 1.4
            cut.end = min(upper, last + 0.55)
            proof.requiresReview = true
            proof.hasExchange = false
            proof.cutNotes = (proof.cutNotes ?? []) + ["声音在前，过网在后，短球结尾待核对。"]
        } else if proof.endingReview == nil, !followingPlay,
           clip.end - (audioExchange ? start : clip.start) >= 7.0,
           fullTail > 3.6 || (audioExchange && fullTail > 3 &&
               !bouts.contains { $0.end > last + 0.75 } &&
               !local.contains { $0.time > last + 0.75 &&
                   ([.impact, .crossing, .bounce].contains($0.kind) || ($0.kind == .strike && start == clip.start)) }),
           !local.contains(where: { $0.time > last + 0.75 && $0.kind == .serve }),
           !active.contains(where: { $0.end > last + 1.5 }),
           run.returned || finish != nil || !active.isEmpty {
            cut.end = boundary
        } else if proof.endingReview == nil, last > clip.end - 0.45, run.returned || (!active.isEmpty && run.flights.count >= 2),
                  last <= clip.end + 0.85 || active.contains(where: { $0.end >= last - 0.45 }) ||
                  containsLateReturn(run, past: clip.end) {
            cut.end = max(clip.end, boundary)
        }
        guard cut.end - start >= 1.5 else { return clip }
        if cut.end != clip.end {
            cut.motionEnd = last
            cut.reactionStart = nil
            proof.last = last
            proof.end = lateServe ? "过网后预留接球时间，待核对" : (finish == nil ? "末次连续球路与收拍" : "末次球路后的结束事件")
        }
        guard start != clip.start || cut.end != clip.end else { return clip }
        if start != clip.start {
            guard start < cut.pointTime else { return clip }
            proof.first = max(start, min(last, run.first))
        }
        guard proof.first <= proof.last else { return clip }
        cut.start = start
        cut.detectedImpacts = clip.detectedImpacts.filter { $0 >= start && $0 <= cut.end }
        if let hit = clip.lastImpact, hit < start || hit > cut.end { cut.lastImpact = cut.detectedImpacts.last }
        if !clip.detectedImpacts.isEmpty { cut.impulseCount = cut.detectedImpacts.count }
        if !cut.isAutomatic { cut.motionEnd = last }
        let reason = "根据主桌球路和动作复查回合边界"
        proof.decisions = (proof.decisions ?? []) + [RallyDecision(time: run.first, title: "复查回合边界",
            detail: reason, sources: [toss, swings.first, finish].compactMap { $0?.id })]
        proof.proposedRange = AnalysisRange(start: cut.start, end: cut.end)
        cut.reconstruction = proof
        return cut
    }

    private static func containsLateReturn(_ run: Exchange, past end: Double) -> Bool {
        let tail = run.flights.filter { $0.end > end }
        return tail.count >= 2 && Exchange(flights: tail).returned
    }

    private static func weight(_ run: Exchange, in clip: Rally) -> Double {
        let coverage = min(clip.end, run.last) - max(clip.start, run.first)
        return coverage + (run.returned ? 0.8 : 0) + Double(run.flights.count) * 0.15
    }
}

/// In a poorly tracked game a movement window can include the recovery after
/// a point. Keep the scoring anchor separate from both visible cut edges.
struct MotionBoundaries {
    let events: [TimelineEvent]
    let tracks: [EndingFlight]
    let outer: [AnalysisRange]
    let inner: [AnalysisRange]
    let individual: [AnalysisRange]

    func refine(_ raw: Rally, within bounds: AnalysisRange) -> Rally {
        guard !raw.keepsTimingOnAnalysis, !raw.excludedAsDuplicate, !raw.visualVerified,
              bounds.start <= raw.start, raw.end <= bounds.end,
              var proof = raw.reconstruction, proof.serviceStartRepair == nil,
              proof.endingReview == nil, proof.continuation == nil, proof.nextService == nil,
              let last = raw.motionEnd, last == raw.pointTime,
              raw.start <= proof.first, proof.first < last else { return raw }
        var clip = raw
        let limit = min(bounds.end, proof.reactionEndLimit ?? bounds.end)
        let lower = max(bounds.start, raw.start - 1.7)
        let local = Array(events[events.firstIndex(atOrAfter: lower, by: \.time)...]
            .prefix { $0.time < min(limit, last + 3) })
        let flights = tracks[tracks.firstIndex(atOrAfter: raw.start, by: \.start)...]
            .prefix { $0.start < min(limit, last + 1) }.filter { $0.end <= limit }
        if let proposed = preparation(raw, proof, local, flights), proposed < last - Rally.minimumLength,
           max(bounds.start, proposed) != raw.start {
            let start = max(bounds.start, proposed)
            clip.start = start
            if start > raw.start {
                clip.detectedImpacts.removeAll { $0 < start }
                clip.impulseCount = clip.detectedImpacts.count
                clip.lastImpact = clip.detectedImpacts.last
            }
            let note = start < raw.start ? "迎球动作前已有击球和声音，补回准备" : "前段动作与主桌球路断开，从重新准备开始"
            proof.start = note
            proof.cutNotes = (proof.cutNotes ?? []) + [note]
        }
        if proof.followThroughEnd == nil {
            if let end = continuation(last, proof, local, limit) {
                proof.followThroughEnd = end
                proof.reactionEndLimit = min(limit, local.first { $0.time > end && Self.stops.contains($0.kind) }?.time ?? limit)
                proof.cutNotes = (proof.cutNotes ?? []) + ["球路中断后仍有连续动作和过网证据，保留收尾画面"]
            } else if let end = recoveryLimit(last, proof, local, flights), last <= end, end < limit {
                let cap = proof.joinedAt == nil ? end : max(raw.endWithoutReaction, end)
                clip.end = min(clip.end, cap)
                if let reaction = clip.reactionStart { clip.reactionStart = min(reaction, clip.end) }
                proof.reactionEndLimit = cap
                proof.cutNotes = (proof.cutNotes ?? []) + ["末段已包含回位动作，限制额外留白"]
            }
        }
        clip.reconstruction = proof
        return clip
    }

    private static let stops: Set<TimelineEvent.Kind> = [.serve, .serviceLet, .net, .tableExit, .long, .doubleBounce, .pause]

    private func preparation(_ clip: Rally, _ proof: RallyExplanation, _ local: [TimelineEvent],
                             _ flights: [EndingFlight]) -> Double? {
        let start = clip.start, first = proof.first
        guard proof.joinedAt == nil, proof.requiresReview == true else { return nil }
        if proof.hasExchange == false, first - start <= 1.5,
           let hit = local.last(where: { $0.kind == .strike && $0.time < start && $0.time >= start - 1 }),
           local.contains(where: { $0.kind == .impact && start <= $0.time && $0.time < first }),
           !local.contains(where: { $0.time >= hit.time - 0.7 && $0.time < first && Self.stops.contains($0.kind) }) {
            return hit.time - 0.7
        }
        let head = local.filter { start <= $0.time && $0.time < first }
        guard !head.contains(where: { $0.kind == .serve || $0.kind == .toss }),
              let flight = flights.first, flight.start < proof.last else { return nil }
        // Discard a detached motion burst only if the players reset before the
        // tracked exchange. A long uninterrupted serve keeps its full lead-in.
        if let ready = inner.last(where: { $0.start <= flight.start && flight.start <= $0.end }),
           let previous = inner.last(where: { start < $0.end && $0.end < ready.start }),
           ready.start - previous.end >= 1, ready.start - start > 2.5,
           !local.contains(where: { start <= $0.time && $0.time < ready.start && [.toss, .serve].contains($0.kind) }) {
            if head.contains(where: { Self.stops.contains($0.kind) }) ||
                !local.contains(where: { start <= $0.time && $0.time < ready.start && $0.kind == .impact }) {
                return max(previous.end, ready.start - 2)
            }
        }
        if proof.hasExchange == nil, let ready = outer.first(where: { start <= $0.start && $0.start <= flight.start }),
           ready.start - start > 1.5,
           !local.contains(where: { start <= $0.time && $0.time < ready.start &&
               [.impact, .crossing, .serve, .toss, .bounce].contains($0.kind) }) {
            return ready.start - 1
        }
        return nil
    }

    private func continuation(_ last: Double, _ proof: RallyExplanation, _ local: [TimelineEvent],
                              _ limit: Double) -> Double? {
        guard proof.hasExchange == true, proof.requiresReview == true else { return nil }
        let tail = local.filter { $0.time > last }
        func supported(_ end: Double) -> Bool {
            (1.2...3).contains(end - last) && end < limit &&
                !tail.contains { $0.time <= end && Self.stops.contains($0.kind) }
        }
        if let a = outer.first(where: { $0.start <= last && last < $0.end }),
           let b = inner.first(where: { $0.start <= last && last < $0.end }) {
            let end = min(a.end, b.end)
            let kinds = Set(tail.filter { $0.time <= end }.map(\.kind))
            if supported(end), kinds.isSuperset(of: [.crossing, .strike, .impact]) { return end }
        }
        // One player can stop first. Require an actual landing cue near a
        // pass and a subsequent reversal while the other player is moving.
        if let motion = individual.first(where: { $0.start < last && supported($0.end) }),
           let pass = tail.first(where: { $0.kind == .crossing && $0.side != nil && $0.time < motion.end }),
           tail.contains(where: { $0.kind == .bounce && $0.side == pass.side?.opposite && abs($0.time - pass.time) <= 0.25 }),
           tail.contains(where: { $0.kind == .crossing && $0.side == pass.side?.opposite &&
               $0.time > pass.time + 0.2 && $0.time <= motion.end }) {
            return motion.end
        }
        return nil
    }

    private func recoveryLimit(_ last: Double, _ proof: RallyExplanation, _ local: [TimelineEvent],
                               _ flights: [EndingFlight]) -> Double? {
        let recent = local.filter { $0.time >= last - 0.75 }
        let endOfMovement = outer.first { abs($0.end - last) <= 0.35 }
        if proof.hasExchange == nil {
            // A joined rally keeps the entire second fragment. Only suppress
            // extra padding if its last cue is an unsupported pass.
            if proof.joinedAt != nil, recent.contains(where: { $0.kind == .crossing && abs($0.time - last) < 0.2 }),
               !flights.contains(where: { $0.start < last }),
               !recent.contains(where: { [.impact, .strike, .bounce].contains($0.kind) }) { return last }
            if endOfMovement != nil, inner.contains(where: { abs($0.end - last) <= 0.35 }),
               !recent.contains(where: { $0.time <= last + 0.35 && [.crossing, .bounce].contains($0.kind) }),
               !flights.contains(where: { $0.start <= last && $0.end > last - 0.75 }) { return last }
        }
        if proof.hasExchange == false, proof.requiresReview == true,
           !individual.isEmpty, !individual.contains(where: { $0.start <= last && $0.end >= last - 0.5 }),
           let final = flights.last(where: { $0.start <= last }), abs(final.end - last) < 0.2,
           let previous = flights.last(where: { $0.end < final.start }), previous.from == final.from,
           !recent.contains(where: { $0.kind == .crossing || $0.kind == .impact }) { return last }
        guard proof.hasExchange == true, let stop = endOfMovement,
              !flights.contains(where: { $0.start > last && $0.start < last + 0.8 }),
              !recent.contains(where: { $0.time > last && $0.kind == .crossing }) else { return nil }
        if recent.contains(where: { $0.kind == .bounce && abs($0.time - last) <= 0.2 }),
           recent.contains(where: { $0.kind == .impact && abs($0.time - last) <= 0.4 }) {
            return max(last, stop.end) + 0.3
        }
        return recent.first { $0.kind == .toss && $0.time >= max(stop.end, last) && $0.time < last + 0.8 }?.time
    }
}

/// Review the joins and outer edges of automatic candidates using the
/// independent motion windows. Never use a confirmed score as a prediction.
enum ExchangeCutReview {
    // Both passes use the same partition. With over two thirds of observed
    // crossings untracked, only the separate broken-track review is eligible.
    static func hasFlightSupport(_ passes: [TimelineEvent], tracks: [EndingFlight]) -> Bool {
        var cursor = 0
        let supported = passes.count { pass in
            while cursor < tracks.count && tracks[cursor].end < pass.time - 0.2 { cursor += 1 }
            return cursor < tracks.count && tracks[cursor].start <= pass.time + 0.2
        }
        return !passes.isEmpty && supported * 3 >= passes.count
    }

    static func refine(_ cuts: [Rally], scopes: [AnalysisRange], events: [TimelineEvent],
                       tracks: [EndingFlight], paired: [AnalysisRange], individual: [AnalysisRange],
                       blocked: [AnalysisRange], reaction: Double) -> [Rally] {
        let observations = events.filter { $0.status == .observed }.sorted { $0.time < $1.time }
        let paths = tracks.sorted { $0.start < $1.start }
        let fences = blocked + observations.filter { $0.kind == .serviceLet }.map {
            AnalysisRange(start: $0.time, end: $0.time.nextUp)
        }
        var result = cuts.sorted { $0.start < $1.start }
        for scope in scopes {
            let local = observations[observations.firstIndex(atOrAfter: scope.start, by: \.time)...]
                .prefix { $0.time < scope.end }
            let flights = paths[paths.firstIndex(atOrAfter: scope.start, by: \.start)...]
                .prefix { $0.start < scope.end }.filter { $0.end <= scope.end }
            let passes = local.filter { $0.kind == .crossing }
            // The broken-track pass has its own motion-based edge policy.
            guard passes.count >= 20, !flights.isEmpty else { continue }
            guard hasFlightSupport(passes, tracks: flights) else { continue }
            let game = ExchangeWindow(scope: scope, events: Array(local), tracks: flights,
                motion: paired.filter { $0.start >= scope.start && $0.end <= scope.end },
                individual: individual.filter { $0.start >= scope.start && $0.end <= scope.end },
                fences: fences.filter { $0.end > scope.start && $0.start < scope.end }, reaction: reaction)
            result = game.review(result)
        }
        return result
    }
}

private struct ExchangeWindow {
    let scope: AnalysisRange
    let events: [TimelineEvent]
    let tracks: [EndingFlight]
    let motion: [AnalysisRange]
    let individual: [AnalysisRange]
    let fences: [AnalysisRange]
    let reaction: Double

    private func editable(_ cut: Rally) -> Bool {
        guard scope.start <= cut.start, cut.end <= scope.end, !cut.keepsTimingOnAnalysis,
              !cut.excludedAsDuplicate, !cut.visualVerified, let p = cut.reconstruction,
              !fences.contains(where: { $0.start < cut.end && cut.start < $0.end }) else { return false }
        return p.joinedAt == nil && p.endingReview == nil && p.continuation == nil &&
            p.serviceStartRepair == nil && p.followThroughEnd == nil
    }

    private func signals(_ lo: Double, _ hi: Double) -> [TimelineEvent] {
        Array(events[events.firstIndex(atOrAfter: lo, by: \.time)...].prefix { $0.time < hi })
    }

    private func flights(_ lo: Double, _ hi: Double) -> [EndingFlight] {
        Array(tracks[tracks.firstIndex(atOrAfter: lo, by: \.start)...].prefix { $0.start < hi })
    }

    func review(_ cuts: [Rally]) -> [Rally] {
        var result: [Rally] = []
        for (index, raw) in cuts.enumerated() {
            guard editable(raw), var proof = raw.reconstruction else { result.append(raw); continue }
            let lower = max(scope.start, result.last?.end ?? scope.start,
                            fences.lazy.map(\.end).filter { $0 <= raw.start }.max() ?? scope.start)
            let next = index + 1 < cuts.count ? cuts[index + 1].start : scope.end
            let upper = min(scope.end, next, proof.nextService ?? next, proof.reactionEndLimit ?? next,
                            fences.lazy.map(\.start).filter { $0 >= raw.end }.min() ?? scope.end)
            guard lower <= raw.start, upper >= raw.end else { result.append(raw); continue }
            var clip = raw
            // Consider the final visible length, including the configured tail
            // once. The normal editor pass only extends to this same anchor.
            clip.extendForReaction(to: min(upper, raw.pointTime + reaction))
            if let head = result.last, editable(head), let merged = join(head, clip) {
                result[result.count - 1] = merged
                continue
            }
            let s = clip.start, e = clip.end, duration = clip.duration
            let local = signals(max(lower, s - 1.6), min(upper, e + 2.7))
            func has(_ kinds: Set<TimelineEvent.Kind>, _ a: Double, _ b: Double) -> Bool {
                local.contains { kinds.contains($0.kind) && a <= $0.time && $0.time <= b }
            }
            let ball = flights(s, e - 0.35)
            let firstPass = local.first { $0.kind == .crossing && $0.time >= s && $0.time < e }?.time ?? .infinity
            let first = min(firstPass, ball.first?.start ?? .infinity)
            let moving = motion.filter { min(e, $0.end) - max(s, $0.start) >= 0.5 }
            let active = moving.max {
                min(e, $0.end) - max(s, $0.start) < min(e, $1.end) - max(s, $1.start)
            }
            let onset = active?.start ?? .infinity
            let reset: Set<TimelineEvent.Kind> = [.net, .serve, .pause, .tableExit, .long, .doubleBounce]
            var lead = 0.0
            if !has(reset, s - 1.6, s), duration < 7, onset < s + 0.55, first <= s + 1.8 {
                lead = 1.15
            } else if !has(reset, s - 0.8, s), duration >= 3.4, duration < 6.5,
                      active != nil || has([.activity], s - 1, s + 1) {
                if first <= s + 1.4 && !ball.isEmpty {
                    lead = 0.45
                } else if duration < 5, firstPass < e, has([.impact], s + 0.3, s + 1.3) {
                    lead = 0.6
                }
            }
            if has([.activity], s, s + 0.4), first < s + 2, duration < 8,
               !has([.toss, .serve, .pause], s - 1, s) { lead = max(lead, 0.5) }
            if lead > 0 {
                clip.start = max(lower, s - lead)
                if clip.start < s { proof.start = "入点附近已有双方动作或快速过网，补回发球准备" }
            } else if duration > 8.5, ball.count >= 2, ball[1].start - ball[0].end > 1.3,
                      !has([.serve, .toss, .impact], s, ball[0].end), ball[1].start < clip.pointTime {
                let ready = min(s + 2.7, ball[1].start - 1.65)
                if ready > s && ready <= clip.pointTime - 1 {
                    clip.start = ready
                    proof.start = "前段孤立轨迹和后续对打间有停顿，从再次准备开始"
                }
            } else if duration >= 6, active != nil, first >= s + 3.5, first < s + 6,
                      !has([.impact, .toss, .serve, .bounce], s, s + 3), proof.first >= s + 1.6 {
                clip.start = max(s, min(s + 1.6, clip.pointTime - 1))
                proof.start = "前段无抛球或触球佐证，从主桌重新准备开始"
            }
            if clip.start > s {
                clip.detectedImpacts.removeAll { $0 < clip.start }
                if let last = clip.lastImpact, last < clip.start { clip.lastImpact = clip.detectedImpacts.last }
                clip.impulseCount = clip.detectedImpacts.count
            }

            if reaction > 0 {
                let tail = e - clip.pointTime
                let quiet = !has([.impact], e - 1, e + 0.15)
                let settled = active.map { $0.end <= e - 1.8 } == true
                let lost = ball.last.map { $0.end < e - 2 } == true
                let padded = tail > 2.3 && !has([.crossing], clip.pointTime, e) &&
                    !has([.activity], s - 1.6, e) && upper > e
                // A continuing exchange can outlast the last tracked ball. Multiple
                // soft contacts and swings are useful only after established play.
                let extra = local.filter { $0.time >= e }
                let continuation = duration >= 4.5 && upper - e >= 3 && ball.count >= 3 &&
                    !individual.contains(where: { e < $0.start && $0.start <= e + 2.7 }) &&
                    local.count(where: { $0.time < e && $0.kind == .crossing }) >= 3 &&
                    local.count(where: { $0.time < e && $0.kind == .impact }) <= 1 &&
                    !extra.contains(where: { reset.contains($0.kind) || $0.kind == .serviceLet }) &&
                    extra.count(where: { $0.kind == .strike }) >= 2 &&
                    extra.count(where: { $0.kind == .softImpact }) >= 2
                let short = duration <= 4.5 && upper - e > 1 && !ball.isEmpty &&
                    local.count(where: { $0.time < e && $0.kind == .crossing }) < 2
                if continuation, let swing = extra.last(where: { $0.kind == .strike }) {
                    clip.extendForReaction(to: min(upper, e + 2.6, swing.time + reaction))
                    proof.end = "连续对打后仍有击球声和挥拍动作，补回收尾"
                } else if short && !has(reset, e - 0.2, e + 0.35) {
                    clip.extendForReaction(to: e + min(0.5, reaction))
                    proof.end = "短球只有局部球路，补留末拍反应"
                } else if quiet && (padded || (duration > 6 && tail < 1.8 && (settled || lost) &&
                    !has([.crossing], e - 1.4, e))) {
                    clip.end = max(clip.pointTime, e - min(0.4, reaction))
                    if let start = clip.reactionStart { clip.reactionStart = min(start, clip.end) }
                    proof.reactionEndLimit = clip.end
                    proof.end = "末段过网和声音中断，收短回位留白"
                } else if duration < 5.25, onset < s + 1.5, let active, active.end > e - 1.4,
                          ball.count >= 2, !has([.impact, .serve, .pause], clip.pointTime, e + 0.3) {
                    clip.extendForReaction(to: min(upper, e + min(0.45, reaction)))
                    if clip.end > e { proof.end = "短回合末段仍有双方动作，保留收拍画面" }
                }
            }
            if clip.start != s { proof.cutNotes = (proof.cutNotes ?? []) + [proof.start] }
            if clip.end != e { proof.cutNotes = (proof.cutNotes ?? []) + [proof.end] }
            clip.reconstruction = proof
            // Reframing by itself must never shift the point inferred from the last contact.
            result.append(clip.pointTime == raw.pointTime ? clip : raw)
        }
        return recover(result)
    }

    private func join(_ head: Rally, _ tail: Rally) -> Rally? {
        guard tail.start - head.end <= 0.12, head.end <= tail.start, tail.duration >= 4,
              var proof = head.reconstruction, let second = tail.reconstruction,
              proof.nextService == nil, head.motionEnd != nil, tail.motionEnd != nil || tail.lastImpact != nil,
              !fences.contains(where: { $0.start < tail.end && head.start < $0.end }) else { return nil }
        let lo = head.pointTime - 0.5, hi = tail.start + 1.3
        let marks = signals(lo, hi)
        guard !marks.contains(where: { [.serve, .serviceLet, .pause, .net, .tableExit, .long, .doubleBounce].contains($0.kind) }) else { return nil }
        let paths = tracks.filter { $0.end >= lo && $0.start <= hi }
        let reversed = zip(paths, paths.dropFirst()).contains { a, b in
            a.from != b.from && b.start - a.start >= 0.16 && b.start - a.end <= 1
        }
        let moving = motion.contains { $0.end >= head.end - 0.1 && $0.start <= tail.start + 0.1 }
        guard reversed, marks.contains(where: { $0.kind == .strike }),
              (head.duration < 4 && (moving || paths.count >= 3)) || (moving && paths.count >= 5) else { return nil }
        var joined = head
        joined.end = tail.end
        joined.motionEnd = tail.pointTime
        joined.reactionStart = tail.endWithoutReaction
        joined.detectedImpacts = Array(Set(head.detectedImpacts + tail.detectedImpacts)).sorted()
        joined.impulseCount = joined.detectedImpacts.count
        joined.lastImpact = joined.detectedImpacts.last
        joined.isHighlightCandidate = head.isHighlightCandidate || tail.isHighlightCandidate
        proof.joinedAt = tail.start
        proof.last = second.last
        proof.end = second.end
        proof.outcome = second.outcome
        proof.hasExchange = true
        proof.nextService = second.nextService
        proof.reactionEndLimit = second.reactionEndLimit
        proof.requiresReview = true
        let note = "剪点附近仍有反向球路和击球动作，未见新发球，接回后半段"
        proof.cutNotes = (proof.cutNotes ?? []) + [note] + (second.cutNotes ?? [])
        proof.decisions = (proof.decisions ?? []) + [.init(time: tail.start, title: "连续对打", detail: note,
                                                          sources: marks.map(\.id))] + (second.decisions ?? [])
        joined.reconstruction = proof
        return joined
    }

    // Require two independent witnesses in unoccupied time. Recovered
    // candidates never carry a score or an automatic inclusion decision.
    private func recover(_ cuts: [Rally]) -> [Rally] {
        var additions: [Rally] = []
        for (left, right) in zip(cuts, cuts.dropFirst()) {
            let lo = left.end, hi = right.start
            guard editable(left), editable(right), hi - lo >= 3,
                  !fences.contains(where: { $0.start < hi && lo < $0.end }) else { continue }
            let marks = signals(lo, hi)
            let paths = flights(lo, hi).filter { $0.end <= hi }
            let actions = motion.filter { lo <= $0.start && $0.end <= hi }
            func count(_ kinds: Set<TimelineEvent.Kind>, _ a: Double, _ b: Double) -> Int {
                marks.count { a <= $0.time && $0.time <= b && kinds.contains($0.kind) }
            }
            func add(_ start: Double, _ first: Double, _ last: Double, _ limit: Double, _ note: String) {
                let s = max(lo, start), e = min(hi, limit)
                guard s <= first, first < last, last <= e, e - s >= 3,
                      !additions.contains(where: { $0.start < e && s < $0.end }),
                      count([.serve, .serviceLet, .net, .long, .doubleBounce, .tableExit], s, e) == 0 else { return }
                let ids = marks.filter { s <= $0.time && $0.time <= e }.map(\.id)
                let proof = RallyExplanation(existence: note, start: "主桌动作前", end: "最后一段连续动作后",
                    outcome: "待判分", transitions: [note], first: first, last: last, requiresReview: true,
                    decisions: [.init(time: first, title: "空档复查", detail: note, sources: ids)], reactionEndLimit: e)
                additions.append(Rally(start: s, end: e, score: 0, impulseCount: 0, isHighlightCandidate: false,
                                       included: false, motionEnd: last, reconstruction: proof))
            }
            for (a, b) in zip(paths, paths.dropFirst()) {
                let s = a.start, e = b.end
                guard b.start - s >= 0.25, b.start >= a.end - 0.1, e - s <= 2,
                      !paths.contains(where: { $0.start != s && $0.start != b.start &&
                          s - 1.5 <= $0.start && $0.start <= e + 1.5 }),
                      count([.toss], s - 0.5, e + 0.7) > 0, count([.pause], s, e) == 0 else { continue }
                let response = actions.filter { $0.start < e + 0.4 && $0.end > s - 0.25 }
                let reversal = a.from != b.from && (!response.isEmpty || count([.strike], s - 0.25, e + 0.25) >= 3)
                let audible = !response.isEmpty && b.start - s >= 0.8 && count([.impact], s, e) > 0 &&
                    count([.strike], s - 1, e + 1) >= 2
                guard reversal || audible else { continue }
                let last = max(e, response.map(\.end).max() ?? e)
                guard last - e < 1.5 else { continue }
                add(s - 1.4, s, last, last + 0.25 + reaction, "空档内有抛球和连续球路，击球或双方动作相符")
            }
            for action in actions where action.duration >= 1.2 {
                let s = action.start, e = action.end
                guard count([.activity], s - 0.7, s + 0.3) > 0, count([.toss], s - 0.9, s + 0.15) > 0,
                      count([.pause], e - 0.25, e + 0.4) > 0,
                      paths.count(where: { s - 0.6 <= $0.start && $0.start <= e + 0.4 }) <= 1 else { continue }
                let swings = count([.strike], s, e)
                if swings >= 2 {
                    add(s - 1, s, e, e + min(0.4, reaction), "抛球后双方连续动作与多次击球同步减弱")
                } else if count([.impact, .softImpact], e - 0.3, e + 0.3) > 0,
                          count([.strike], e, e + 2.5) >= 2,
                          let last = marks.last(where: { $0.kind == .strike && e <= $0.time && $0.time <= e + 2.5 }) {
                    add(s - 1, s, last.time, last.time + reaction, "双方动作减弱后还有击球声和跟进动作")
                }
            }
        }
        return (cuts + additions).sorted { $0.start < $1.start }
    }
}

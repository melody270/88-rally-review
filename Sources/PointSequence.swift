import Foundation

/// 各环节只读同一份直接观测。估算的三维球路和状态机补出的事件都不作为输入。
enum PointSequence {
    typealias Event = TimelineEvent
    typealias Decisions = [Event.Key: RallyReconstruction.Decision]

    struct Evidence: Sendable {
        let range: AnalysisRange
        let table: TableLayout
        let events: [Event]
        let tracks: [[BallSample]]
        let rejected: [Event]
    }

    static func collect(table: TableLayout, scopes: [AnalysisRange], raw: [Event],
                        tracks: [[BallSample]], contacts: [ContactReview], decisions: Decisions,
                        lets: [AnalysisRange]) -> [Evidence] {
        var visual: [Event] = []
        for var event in raw where event.status != .inferred && !event.kind.contactCue {
            if let choice = decisions[event.reviewKey] {
                event.status = choice == .retain ? .observed : .excluded
            }
            visual.append(event)
        }
        let cues = contacts.flatMap { $0.events(visual: visual, decisions: decisions) }
        let ordered = (visual + cues).sorted(by: Event.chronological)
        return scopes.flatMap { scope -> [Evidence] in
            var cursor = scope.start
            var parts: [AnalysisRange] = []
            for gap in AnalysisRange.merged(lets) where gap.end > cursor && gap.start < scope.end {
                if gap.start > cursor { parts.append(AnalysisRange(start: cursor, end: gap.start)) }
                cursor = max(cursor, gap.end)
            }
            if cursor < scope.end { parts.append(AnalysisRange(start: cursor, end: scope.end)) }
            return parts.map { range in
                let a = ordered.firstIndex(atOrAfter: range.start, by: \.time)
                let b = ordered.firstIndex(atOrAfter: range.end, by: \.time)
                let local = ordered[a..<b]
                var runs: [[BallSample]] = []
                for track in tracks {
                    let start = track.firstIndex(atOrAfter: range.start, by: \.time)
                    let end = track.firstIndex(atOrAfter: range.end, by: \.time)
                    var run: [BallSample] = []
                    for sample in track[start..<end] {
                        if let previous = run.last {
                            let dt = sample.time - previous.time
                            if dt <= 0 || dt > 0.105 || abs(table.travel(from: previous.point, to: sample.point)) > table.length * min(0.55, 10 * dt) {
                                if run.count >= 3 { runs.append(run) }
                                run = []
                            }
                        }
                        run.append(sample)
                    }
                    if run.count >= 3 { runs.append(run) }
                }
                return Evidence(range: range, table: table, events: local.filter { $0.status != .excluded },
                                tracks: runs, rejected: local.filter { $0.status == .excluded })
            }
        }
    }
}

extension PointSequence {
    struct Shot: Equatable, Sendable {
        let side: MatchSide
        let hit: Double?
        let crossing: Double?
        let landing: Double?
        let block: Double?
        let sound: Double?
        let keys: [Event.Key]

        var first: Double { hit ?? crossing ?? block ?? 0 }
        var last: Double { block ?? landing ?? crossing ?? first }
    }

    struct Exchange: Sendable {
        let range: AnalysisRange
        let shots: [Shot]
        var first: Double { shots[0].first }
        var last: Double { shots.last!.last }
        var passes: [Shot] { shots.filter { $0.crossing != nil } }
        var supported: Bool {
            let passes = passes
            return Set(passes.map(\.side)).count == 2 &&
                passes.contains { $0.hit != nil } &&
                (passes.contains { $0.landing != nil || $0.sound != nil } || passes.count >= 3)
        }
    }

    // 利用逐帧球心寻找有前后支撑的穿越与折返。投影网线会随球高度偏移，
    // 因此以台面长轴约束方向，以网区宽度限制候选；单一转折不等同于得分。
    static func motion(_ evidence: Evidence) -> [Event] {
        let table = evidence.table
        let center = CGPoint(x:(table.net.0.x + table.net.1.x)/2, y:(table.net.0.y + table.net.1.y)/2)
        func along(_ p: CGPoint) -> Double { table.travel(from: center, to: p) / table.length }
        var result: [Event] = []
        for run in evidence.tracks where run.count >= 5 {
            let x = run.map { along($0.point) }
            for i in 2..<(run.count-2) {
                let p = run[i], a = x[i-2], b = x[i], c = x[i+2]
                let before = b-a, after = c-b
                guard run[i+2].time - run[i-2].time <= 0.25 else { continue }
                if x[i-1]*b <= 0, abs(before) > 0.055, abs(after) > 0.055, before*after > 0,
                   abs(p.point.y-center.y) < table.length * table.frameAspect * 0.34,
                   table.contains(p.point, margin: table.length * 0.30) {
                    result.append(Event(time: p.time, kind: .crossing, side: before > 0 ? .left : .right,
                                        reason: "白球连续穿越主桌中线。"))
                }
                guard before*after < 0, abs(before) > 0.035,
                      (b-x[i-1]) * before >= 0, (x[i+1]-b) * after >= 0 else { continue }
                if abs(b) >= 0.27 && abs(b) < 1.1 && abs(after) > 0.025 {
                    result.append(Event(time: p.time, kind: .strike, side: b < 0 ? .left : .right,
                                        reason: "白球在端线附近连续反向。"))
                } else if abs(b) < 0.25, i >= 5, i+6 < run.count,
                          run[i+6].time - run[i-5].time < 0.52,
                          abs(x[i-5]-b) > 0.16, abs(x[i+6]-b) > 0.045,
                          x[i-5]*x[i+6] > 0, table.netDistance(p.point) < table.length*0.09,
                          table.contains(p.point, margin:table.length*0.12) {
                    result.append(Event(time: p.time, kind: .net, side: before > 0 ? .left : .right,
                                        reason: "白球到达网区后连续退回出球侧。"))
                }
            }
        }
        return result.filter { motion in
            !evidence.rejected.contains { $0.kind == motion.kind && abs($0.time-motion.time) <= 0.15 }
        }
    }

    static func exchanges(_ evidence: Evidence, gap: Double) -> [Exchange] {
        let changes = motion(evidence)
        let events = evidence.events
        let observed = events.filter { $0.status == .observed }
        let crossings = observed.filter { $0.kind == .crossing && $0.side != nil }
        var passes = crossings
        for pass in changes where pass.kind == .crossing {
            guard !crossings.contains(where: { $0.side == pass.side && abs($0.time-pass.time) < 0.26 }) else { continue }
            passes.append(pass)
        }
        passes.sort(by: Event.chronological)
        let turns = changes.filter { $0.kind == .strike }
        let swings = events.filter { $0.kind == .swing }
        let landings = events.filter { $0.kind == .bounce }
        let sounds = events.filter { $0.kind == .racketSound }
        let blocks = changes.filter { $0.kind == .net } + observed.filter { $0.kind == .net }
        var groups: [[Event]] = []
        for pass in passes {
            if let previous = groups.last?.last, pass.time - previous.time <= gap {
                if pass.side == previous.side {
                    if pass.time - previous.time < 0.35 { continue }
                } else {
                    if pass.time - previous.time < 0.14 { continue }
                    groups[groups.count-1].append(pass)
                    continue
                }
            }
            groups.append([pass])
        }

        var result: [Exchange] = []
        for (g,group) in groups.enumerated() {
            var shots: [Shot] = []
            let stop = g+1 < groups.count ? groups[g+1][0].time : evidence.range.end
            for (i,pass) in group.enumerated() {
                guard let side = pass.side else { continue }
                let low = max(shots.last?.last ?? evidence.range.start, pass.time-0.75)
                let high = min(i+1 < group.count ? group[i+1].time : stop, pass.time+0.75)
                func incoming(_ cue: Event) -> Bool {
                    cue.side == side && cue.time >= low && cue.time <= pass.time + 0.04
                }
                let turn = turns.last(where: incoming)
                let swing = swings.last(where: incoming)
                let hit = turn ?? swing
                let tone = hit.flatMap { hit in sounds.first { $0.side == side && abs($0.time-hit.time)<0.20 } }
                let bounce = landings.first { $0.side == side.opposite && $0.time >= pass.time-0.05 && $0.time < high }
                let keys = [pass,turn,swing,tone,bounce].compactMap { $0?.id }
                shots.append(Shot(side: side, hit: hit.map { min($0.time,pass.time) }, crossing: pass.time,
                                  landing: bounce.map { max($0.time,pass.time) }, block: nil, sound: tone?.time, keys: keys))
            }
            if let previous = shots.last, let landing = previous.landing,
               let block = blocks.first(where: { $0.side == previous.side.opposite && $0.time > landing &&
                   $0.time < min(stop,landing+1.15) }),
               let hit = turns.last(where: { $0.side == block.side && $0.time > landing && $0.time < block.time }),
               let swing = swings.first(where: { $0.side == block.side && abs($0.time-hit.time)<0.22 }) {
                shots.append(Shot(side: previous.side.opposite, hit: hit.time, crossing: nil,
                                  landing: nil, block: block.time, sound: nil, keys: [swing.id,hit.id,block.id]))
            }
            // 看到接球侧挥拍及同侧折返、但没有下一次过网。保留这个未完整观测的末板。
            if let prior = shots.last, prior.crossing != nil,
               let swing = swings.first(where: { $0.side == prior.side.opposite && $0.time > prior.last &&
                   $0.time < min(stop,prior.last+0.8) }),
               let reversal = (turns + observed).first(where: { $0.kind == .strike && $0.side == swing.side &&
                   $0.time > prior.last && $0.time < stop && abs($0.time-swing.time) < 0.18 }) {
                shots.append(Shot(side: prior.side.opposite, hit: reversal.time, crossing: nil,
                                  landing: nil, block: nil, sound: nil, keys: [swing.id,reversal.id]))
            }
            if !shots.isEmpty { result.append(Exchange(range: evidence.range, shots: shots)) }
        }
        return result
    }
}

extension PointSequence {
    /// 只修复有连续交手证据的区间。单次过网和弱音频仍由已有短回合检测器处理。
    static func cuts(_ original: [Rally], exchanges: [Exchange], locked: [Rally],
                     reviewed: [AnalysisRange], gap: Double, tail: Double) -> [Rally] {
        let fixed = Set(locked.map(\.id))
        func protected(_ clip: Rally) -> Bool {
            fixed.contains(clip.id) || clip.keepsTimingOnAnalysis || clip.excludedAsDuplicate ||
                clip.serverOverride != nil || clip.serveReceiveNote != nil || clip.serveFramesReviewed == true
        }
        let active = exchanges.filter { exchange in
            guard exchange.supported else { return false }
            let passes = exchange.passes
            return zip(passes,passes.dropFirst()).contains { pair in
                pair.1.first - pair.0.last < 1.25 && pair.0.side != pair.1.side
            } && !reviewed.contains { $0.start < exchange.last && exchange.first < $0.end }
        }.sorted { $0.first < $1.first }
        var result = original.sorted { $0.start < $1.start }
        func make(_ group: Exchange, _ start: Double, _ end: Double) -> Rally {
            let hits = group.shots.compactMap(\.sound)
            let explanation = RallyExplanation(existence: "逐板往返", start: "首板之前保留准备动作。",
                end: "末板后保留反应画面。", outcome: "逐板补查，待复核", transitions: [],
                first: group.first, last: group.last, requiresReview: true, hasExchange: true)
            return Rally(start: start, end: end, score: Double(group.shots.count), impulseCount: hits.count,
                         lastImpact: hits.last, detectedImpacts: hits, reactionStart: group.last,
                         motionEnd: group.last, reconstruction: explanation)
        }
        // 一条旧剪辑内存在两段独立交手时，从空档中间切开，保留原结尾所在段的标识。
        for (a,b) in zip(active,active.dropFirst()) where a.range == b.range && b.first-a.last > gap {
            guard let i = result.firstIndex(where: { $0.start <= a.first && b.last <= $0.end }),
                  !protected(result[i]), !locked.contains(where: { $0.start < b.last && a.first < $0.end }) else { continue }
            let old = result[i]
            guard a.range.start <= old.start && old.end <= a.range.end else { continue }
            let cut = (a.last+b.first)/2
            var left = make(a, old.start, min(cut, a.last + max(0.35,tail)))
            var right = make(b, max(cut, b.first - 1.5), old.end)
            left.included = old.included
            right.included = old.included
            right.id = old.id
            result.replaceSubrange(i...i, with: [left,right])
        }
        for group in active {
            guard !locked.contains(where: { $0.start < group.last && group.first < $0.end }) else { continue }
            let touched = result.indices.filter { result[$0].start < group.last && group.first < result[$0].end }
            guard touched.allSatisfy({ !protected(result[$0]) }) else { continue }
            let neighbors = result + locked
            let before = neighbors.lazy.filter { $0.end <= group.first }.map(\.end).max() ?? group.range.start
            let next = neighbors.lazy.filter { $0.start >= group.last }.map(\.start).min() ?? group.range.end
            let start = max(before,group.range.start,group.first - 1.25)
            let end = min(next,group.range.end,group.last + max(0.35,tail))
            guard end - start >= Rally.minimumLength else { continue }
            if touched.isEmpty {
                // 覆盖空档需要两路动作或多次过网，拒绝单个响声触发补球。
                guard group.shots.count >= 3 || group.shots.filter({ $0.hit != nil }).count >= 2 else { continue }
                result.append(make(group,start,end))
                result.sort { $0.start < $1.start }
            } else if touched.count == 1, let i = touched.first {
                let clip = result[i]
                guard clip.start >= group.range.start, clip.end <= group.range.end else { continue }
                if group.first < clip.start { result[i].start = start }
                if group.last > clip.end {
                    result[i].end = end
                    result[i].motionEnd = group.last
                    result[i].visualEnd = nil
                    result[i].reactionStart = group.last
                }
            } else if touched.count == 2, group.passes.count >= 3 {
                let a = touched[0], b = touched[1]
                let left = result[a], right = result[b]
                guard left.included == right.included, group.range.start <= left.start && right.end <= group.range.end,
                      right.start - left.end < 0.5,
                      group.passes.contains(where: { $0.first < left.end && $0.last >= left.end - 0.5 }),
                      group.passes.contains(where: { $0.first >= left.end && $0.first < left.end+0.55 }) else { continue }
                var combined = right
                combined.start = left.start
                combined.detectedImpacts = (left.detectedImpacts + right.detectedImpacts).sorted()
                combined.impulseCount = combined.detectedImpacts.count
                combined.observedServeSide = left.observedServeSide
                result.remove(at:b)
                result[a] = combined
            }
        }
        return result
    }
}

extension PointSequence {
    struct Review: Sendable {
        let shots: [Shot]
        let ending: RallyEndingEvidence?
        let reason: String
        let conflict: Bool

        func resolving(_ legacy: MatchSide?) -> MatchSide? {
            guard !conflict else { return nil }
            if let winner = ending?.winner, let legacy, winner != legacy { return nil }
            return ending?.winner ?? legacy
        }
    }

    struct Analysis: Sendable {
        let evidence: [Evidence]
        let groups: [Exchange]
        init(_ evidence: [Evidence], gap: Double) {
            self.evidence = evidence
            groups = evidence.flatMap { exchanges($0, gap: gap) }
        }

        func review(_ clip: Rally) -> Review {
            let matches = groups.filter { $0.last >= clip.start && $0.first < clip.end }
            let shots = matches.flatMap(\.shots).filter { $0.first >= clip.start && $0.last <= clip.end }
            func pending(_ reason: String, conflict: Bool = false) -> Review {
                Review(shots: shots, ending: nil, reason: reason, conflict: conflict)
            }
            guard !clip.excludedAsDuplicate, let group = matches.last, let shot = shots.last,
                  let input = evidence.first(where: { $0.range == group.range }) else {
                return pending("没有完整的过网与末板证据。")
            }
            guard matches.filter(\.supported).count <= 1 else {
                return pending("同段有多次独立交手，请先检查剪点。", conflict: true)
            }
            guard group.first >= clip.start, group.last <= clip.end, shot == group.shots.last else {
                return pending("交手跨出剪点，需先确认回合完整。", conflict: true)
            }
            let limit = min(input.range.end, clip.end)
            let local = input.events.filter { $0.time >= clip.start && $0.time < limit }
            let blocked = input.rejected.contains {
                $0.time >= shot.first - 0.12 && $0.time < limit && [.strike,.crossing,.net,.bounce,.long,.tableExit].contains($0.kind)
            }
            guard !blocked else { return pending("末板有人工排除或无效观测，暂不判分。", conflict: true) }
            // 接球侧多跳后再送回不能当作正常回击；也不能把先落本方台的回球
            // 越过对面端线误当作制胜球。单目投影有偏差，只提示复核。
            if shots.count >= 2, let pass = shot.crossing {
                let incoming = shots[shots.count-2]
                let bounces = local.filter { $0.kind == .bounce && $0.side == shot.side &&
                    $0.time >= (incoming.crossing ?? incoming.first) - 0.05 && $0.time < pass - 0.04 }
                if let hit = shot.hit, let first = bounces.first,
                   bounces.contains(where: { $0.time > first.time + 0.15 && $0.time < hit }) {
                    return pending("接球侧可能已二跳后回送，需确认是否为重发或死球。", conflict: true)
                }
                if let hit = shot.hit, bounces.contains(where: { $0.time > hit + 0.05 }) {
                    return pending("回击后过网前疑似先落本方台，请核对落点。", conflict: true)
                }
            }
            let terminal: RallyEndingEvidence
            if let net = shot.block {
                guard group.supported else { return pending("网前折返缺少前序交手。") }
                terminal = RallyEndingEvidence(kind: .net, time: net, hitter: shot.side)
            } else {
                guard let pass = shot.crossing else {
                    return pending("看到接球方挥拍或折返，后续球路不完整。", conflict: true)
                }
                if shots.count > 1, shot.hit == nil,
                   !input.tracks.contains(where: { run in
                       guard let first = run.first, let last = run.last else { return false }
                       return first.time <= shots[shots.count-2].last && last.time >= pass
                   }) {
                    return pending("两板之间断轨且未见击球，末段可能只是回送球。", conflict: true)
                }
                let end = min(limit,pass+1.1)
                let endings = input.tracks.compactMap { run -> RallyEndingEvidence? in
                    guard let a = run.first, let b = run.last, a.time < pass+0.12 && b.time >= pass else { return nil }
                    let l = run.firstIndex(atOrAfter: max(clip.start, pass-0.55), by: \.time)
                    let r = run.firstIndex(atOrAfter: end, by: \.time)
                    guard l < r else { return nil }
                    return PointDetector.terminalEvidence(in: Array(run[l..<r]), table: input.table,
                                                          from: pass-0.05, through: end)
                }
                guard let finish = endings.last else { return pending("末板未同时看清落台与出界，或被遮挡。") }
                guard finish.hitter == shot.side, endings.allSatisfy({ $0.winner == finish.winner }),
                      !(finish.kind == .long && shot.landing != nil) else {
                    return pending("末板落台和出界证据冲突。", conflict: true)
                }
                terminal = finish
            }
            guard limit - terminal.time >= 0.20 else { return pending("末板后画面太短，无法排除回击。",conflict:true) }
            let returned = local.contains { e in
                guard e.time > terminal.time + 0.06, e.time <= terminal.time + 1.2 else { return false }
                if e.kind == .crossing || e.kind == .serve { return true }
                return e.side == terminal.hitter.opposite && [.swing,.strike,.racketSound].contains(e.kind)
            }
            guard !returned else { return pending("结束点后仍有回击证据。", conflict: true) }
            let reason: String
            switch terminal.kind {
            case .net: reason = "接球侧挥拍后球路反向，球到网区折回，未见下一次回击。"
            case .long: reason = "末板过网后持续下降并越过对方端线，未见落台。"
            case .unreturned: reason = "末板在接球侧落台后越过端线，未见回击。"
            }
            return Review(shots: shots, ending: terminal, reason: reason, conflict: false)
        }
    }
}

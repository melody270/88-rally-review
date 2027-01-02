import SwiftUI
import Charts
import UniformTypeIdentifiers

struct AnalysisFootage: Identifiable {
    var id: String { title + (rallies.first?.uuidString ?? "") }
    let title: String
    let rallies: [UUID]
    var comparison: [UUID] = []
}

struct MatchAnalysis {
    struct ResultSummary {
        struct Game: Identifiable {
            let id: Int
            let score: GamePoints?
            let winner: MatchSide?
            let status: String
            let matchup: String?
            var approval: GameResultApproval?
            var approved = false
            var reviewDetail: String?
            var needsReview: Bool { reviewDetail != nil }
        }

        let games: [Game]
        let cumulative: Bool
        let scoped: Bool
        let lineup: GameLineup?
        let wins: GamePoints
        let winner: MatchSide?

        func name(_ side: MatchSide, board: Scoreboard) -> String {
            board.lineupName(side, lineup: lineup)
        }

        func participantTitle(board: Scoreboard) -> String {
            if let lineup { return lineup.isDoubles ? "双打组合" : "单打选手" }
            return board.kind == .team ? "队伍" : "选手"
        }

        var totalPoints: GamePoints? {
            let scores = games.compactMap(\.score)
            if cumulative { return scores.last }
            guard !scores.isEmpty else { return nil }
            return scores.reduce(into: GamePoints()) { total, score in
                total.left += score.left
                total.right += score.right
            }
        }

        func title(board: Scoreboard) -> String {
            guard scoped, let game = games.first else { return "比赛结果" }
            return "第\(game.id)\(board.unit)比分"
        }

        func columnTitle(_ game: Game, board: Scoreboard) -> String {
            scoped ? "本\(board.unit)得分" : "第\(game.id)\(board.unit)"
        }

        func showsWins(board: Scoreboard) -> Bool {
            !scoped && !cumulative && board.format != .friendly && (board.format.showsGames || board.kind == .team)
        }

        func notes(for games: [Game], board: Scoreboard) -> String {
            games.compactMap { game -> String? in
                let round = "第\(game.id)\(board.unit)"
                if let matchup = game.matchup { return scoped ? nil : round + " " + matchup }
                if scoped || game.approved || ["已结束", "累计比分"].contains(game.status) { return nil }
                return round + game.status
            }.joined(separator: " · ")
        }

        func status(board: Scoreboard) -> String {
            if scoped, let game = games.first {
                if !cumulative, let winner = game.winner {
                    return name(winner, board: board) + " 拿下本局"
                }
                return game.status
            }
            if board.format == .friendly { return "友谊赛 · 共 \(games.count) 局 · 各局独立计分" }
            if let winner { return board.name(winner) + " 获胜" }
            if board.kind == .team && !cumulative && wins.left + wins.right > 0 {
                return "已完成 \(wins.left + wins.right) 场"
            }
            if games.contains(where: \.approved), games.allSatisfy({ !$0.needsReview }) { return "各局比分已确认" }
            return games.contains { $0.score != nil } ? "赛果待确认" : "待记录比分"
        }

        init(board: Scoreboard, games: [GameMark], rallies: [Rally], selectedGame: Double? = nil) {
            let points = rallies.filter { !$0.excludedAsDuplicate && !board.isNonPoint($0) }
            let groups = Dictionary(grouping: points) { board.gameID(at: $0.pointTime) }
            let timeline = board.confirmedGameScores(for: Set(points.map(\.id)))
            let scores = Dictionary(grouping: timeline) { board.gameID(at: $0.time) }
            let target = board.format.pointTarget
            let selectedIndex = games.firstIndex { $0.id == selectedGame }
            scoped = selectedIndex != nil
            lineup = board.kind == .team ? selectedIndex.flatMap { games[$0].lineup } : nil
            cumulative = target != nil
            let manualGames = target == nil ? [] : Set(board.cues.map { board.gameID(at: $0.time) })
            var reliable = true
            var previous: GameMark?
            let results = games.enumerated().map { index, mark in
                let opening = board.openingScore(for: mark, confirmed: timeline)
                let lastScore = scores[mark.id]?.last?.score ?? opening
                let confirmed = GamePoints(left: lastScore.left, right: lastScore.right)
                let score = mark.expected ?? confirmed
                let high = max(score.left, score.right)
                let margin = abs(score.left - score.right)
                let group = groups[mark.id] ?? []
                let unscored = group.filter { !board.isConfirmed($0) }
                let pending = !unscored.isEmpty
                let candidates = unscored.filter { !$0.isBoundaryConfirmed && board.award(for: $0) == nil }
                let undecided = unscored.count - candidates.count
                var approval: GameResultApproval?
                var approved = false
                let locallyScored = manualGames.contains(mark.id) || group.contains { board.award(for: $0)?.automatic == false }
                let hasResult = mark.expected != nil || locallyScored
                let finished: Bool
                if let target {
                    if selectedIndex == index {
                        let priorMark = board.games.last { $0.start < mark.start }
                        let openingIsRecorded = priorMark == nil || mark.resumePoints != nil || priorMark?.expected != nil
                        let verifiedEnd = openingIsRecorded ? score : confirmed
                        let added = GamePoints(left: verifiedEnd.left - opening.left, right: verifiedEnd.right - opening.right)
                        let localEvidence = locallyScored || (openingIsRecorded && mark.expected != nil)
                        let shown = localEvidence && added.left >= 0 && added.right >= 0 ? added : nil
                        let status = if shown == nil { "待记录本段比分" }
                            else if openingIsRecorded && mark.expected != nil { "现场比分" }
                            else { "本段已确认" }
                        return Game(id: index + 1, score: shown, winner: nil, status: status, matchup: board.matchup(in: mark))
                    }
                    if mark.resumePoints != nil || previous?.expected != nil { reliable = true }
                    reliable = mark.expected != nil || (reliable && !pending)
                    finished = high >= target && margin > 0 && reliable && hasResult
                    previous = mark
                } else {
                    let complete = (high == 11 && margin >= 2) || (high > 11 && margin == 2)
                    let resolved = complete && (mark.expected != nil || !pending)
                    // Never infer a winner for a confirmed rally awaiting a decision.
                    if !resolved, high > 0, margin > 0, undecided == 0, score == confirmed,
                       locallyScored || scores[mark.id]?.contains(where: { $0.time > mark.start }) == true {
                        let snapshot = GameResultApproval(score: confirmed, candidates: Set(candidates.map(\.id)),
                                                          scored: Set(group.filter { board.isConfirmed($0) }.map(\.id)))
                        approval = snapshot
                        approved = mark.approvedResult == snapshot
                    }
                    finished = resolved || approved
                }
                let winner: MatchSide? = finished ? (score.left > score.right ? .left : .right) : nil
                let visibleScore = target != nil ? (hasResult ? score : nil) : (mark.expected != nil || high > 0 ? score : nil)
                let detail: String?
                if mark.expected != nil || winner != nil || (target != nil && reliable && visibleScore != nil) {
                    detail = nil
                } else if pending {
                    detail = [!candidates.isEmpty ? "\(candidates.count) 个候选片段未核对" : nil,
                              undecided > 0 ? "\(undecided) 球待判分" : nil].compactMap { $0 }.joined(separator: " · ")
                } else if visibleScore == nil {
                    detail = "待记录比分"
                } else {
                    detail = target == nil ? "已记比分未达到终局条件" : "累计比分待核对"
                }
                let status = if approved { "按实际比分确认" }
                    else if mark.expected != nil { "现场比分" }
                    else if winner != nil { "已结束" }
                    else if visibleScore != nil && target != nil && reliable { "累计比分" }
                    else if visibleScore != nil { "已确认部分" }
                    else { "待确认" }
                return Game(id: index + 1, score: visibleScore, winner: winner, status: status,
                            matchup: board.matchup(in: mark), approval: approval, approved: approved, reviewDetail: detail)
            }
            if let selectedIndex {
                let game = results[selectedIndex]
                self.games = [game]
                wins = GamePoints()
                winner = game.winner
                return
            }
            self.games = results
            if target != nil {
                wins = GamePoints()
                winner = results.last { $0.score != nil }?.winner
                return
            }

            if board.format == .friendly {
                wins = GamePoints()
                winner = nil
                return
            }
            let required = board.format.winsRequired
            if board.kind == .team {
                var matchups: [[Game]] = []
                for (index, result) in results.enumerated() {
                    if index == 0 || board.startsNewMatchup(games[index], after: games[index - 1]) {
                        matchups.append([result])
                    } else {
                        matchups[matchups.count - 1].append(result)
                    }
                }
                let teamWins = matchups.compactMap { matchup -> MatchSide? in
                    let left = matchup.count { $0.winner == .left }
                    let right = matchup.count { $0.winner == .right }
                    if left == required && right < required { return .left }
                    if right == required && left < required { return .right }
                    return nil
                }
                wins = GamePoints(left: teamWins.count { $0 == .left }, right: teamWins.count { $0 == .right })
                // A team results table may cover only part of the fixture.
                winner = nil
                return
            }

            var wins = board.format.showsGames
                ? GamePoints(left: board.openingScore.leftGames, right: board.openingScore.rightGames) : GamePoints()
            var missingResult = false
            for game in results {
                if game.winner == .left { wins.left += 1 }
                else if game.winner == .right { wins.right += 1 }
                else if game.score != nil { missingResult = true }
            }
            self.wins = wins
            if !missingResult, wins.left == required, wins.right < required { winner = .left }
            else if !missingResult, wins.right == required, wins.left < required { winner = .right }
            else { winner = nil }
        }
    }

    struct Rate {
        var won = 0
        var total = 0
        var percentage: Int? { total == 0 ? nil : Int((100 * Double(won) / Double(total)).rounded()) }
        var label: String { percentage.map { "\(won)/\(total) · \($0)%" } ?? "—" }
        mutating func add(_ win: Bool) {
            total += 1
            if win { won += 1 }
        }
    }

    enum Phase: String, CaseIterable {
        case opening = "开局", middle = "中段", late = "后段"
    }

    struct GameFlow {
        struct Run {
            let player: MatchSide
            let before: GamePoints
            var after: GamePoints
            var count = 1
            var ids: [UUID] = []
        }

        struct Chase {
            let before: GamePoints
            let after: GamePoints
            let recovered: Int
        }

        var chases: [MatchSide: Chase] = [:]
        var runs: [MatchSide: Run] = [:]
        var phases: [Phase: Rate] = [:]
        var close = Rate()
        var closeClips: [UUID] = []
        var conversions: [MatchSide: Rate] = [:]
        var longest: Run?
        var missingContext = 0

    }

    // A race segment has no fixed winning score. Use its confirmed points in
    // chronological order, keeping the cumulative race score for match points.
    struct SegmentPhases {
        let count: Int
        private var first: Int { max(1, (count + 1) / 3) }
        private var second: Int { max(first, count - first) }

        func phase(at ordinal: Int) -> Phase {
            ordinal <= first ? .opening : ordinal <= second ? .middle : .late
        }

        var details: [String] {
            func label(_ start: Int, _ end: Int) -> String {
                guard start <= end, start <= count else { return "—" }
                return start == end ? "第\(start)分" : "\(start)–\(end)分"
            }
            return [label(1, first), label(first + 1, second), label(second + 1, count)]
        }
    }

    let segmentPhases: SegmentPhases?

    func phaseDetails(target: Int?) -> [String] {
        if let segmentPhases { return segmentPhases.details }
        guard let target else { return ["前6分", "打到8分", "8分后"] }
        return ["低于 \(target / 3) 分", "\(target / 3)–\(target * 2 / 3 - 1) 分", "\(target * 2 / 3) 分起"]
    }

    func keyDefinition(target: Int?) -> String {
        if segmentPhases != nil {
            return "按本段已确认得分顺序分三段。收尾时，开球前本段分差不超过 2 分的球计入胶着分。"
        }
        if let target {
            return "按领先方累计分划分。达到 \(target / 3) 分进入中段，达到 \(target * 2 / 3) 分进入收尾。"
        }
        return "中段从第 7 个得分球打到一方先拿满 8 分。收尾时分差不超过 2 分的球也记入胶着分。"
    }

    struct FlowRow: Identifiable {
        let id: Int
        let flow: GameFlow

    }

    struct Technique: Hashable {
        let stage: ReviewStroke
        let scene: String?
        var label: String { [stage.rawValue, scene].compactMap { $0 }.joined(separator: " · ") }
        var drill: String {
            if scene == ReviewStroke.edgeBallLoss {
                return "先看擦边前的站位和还原。球擦边后可能突然变向，单凭这一球无法判断技术失误。"
            }
            if scene == ReviewStroke.netCordLoss {
                return "回看擦网前的站位。让陪练随机送短球，练习读到来球减速后快速上步。"
            }
            if scene == ReviewStroke.lineChange {
                return "先练固定斜线两拍后变线，再让陪练随机变到正反手位，分别记录两边的回球上台率。"
            }
            return switch stage {
            case .serve: "用相同抛球动作交替发短下旋和长球，记录落点与发球失误。"
            case .receive:
                if scene == ReviewStroke.receivePopup {
                    "找同旋转、同落点的来球做对照，比较接发触球时机、拍面和过网高度，记录冒高次数。"
                } else {
                    "请陪练随机发短下旋和长球，短球摆短、长球起板，记录接发上台率。"
                }
            case .third: "练发球后第三板，陪练交替摆短和劈长，先判断来球再起板。"
            case .fourth: "接发后还原，陪练第三板抢攻两个落点，练第四板衔接。"
            case .later: "从两点相持开始，交替变线，记录第五板以后先失误的一方。"
            default: "重看对应回合，确认失误发生在哪一板。"
            }
        }
    }

    // Only mirror scenes that explicitly identify the opponent's action.
    static func opponentLoss(from review: StrokeReview?) -> StrokeReview? {
        guard let review else { return nil }
        switch review.scenario {
        case "对方接发下网": return StrokeReview(stroke: .receive, scenario: "接发下网")
        case "对方接发出界": return StrokeReview(stroke: .receive, scenario: "接发出界")
        case "对方漏接发球": return StrokeReview(stroke: .receive, scenario: "漏接发球")
        case "对方第三板抢攻失误": return StrokeReview(stroke: .third, scenario: "抢攻失误")
        case "对方第四板拉球失误": return StrokeReview(stroke: .fourth, scenario: "拉球失误")
        case ReviewStroke.opponentReturnNet, ReviewStroke.opponentReturnLong, ReviewStroke.unansweredWinner:
            let stage: ReviewStroke
            switch review.stroke {
            case .receive: stage = .third
            case .third: stage = .fourth
            case .fourth, .later: stage = .later
            default: return nil
            }
            let outcome = review.scenario == ReviewStroke.opponentReturnNet ? ReviewStroke.returnNet :
                review.scenario == ReviewStroke.opponentReturnLong ? ReviewStroke.returnLong : ReviewStroke.unansweredLoss
            return StrokeReview(stroke: stage, scenario: outcome)
        default: return review.stroke == .opponentServe ? StrokeReview(stroke: .serve, scenario: "发球失误") : nil
        }
    }

    struct Player {
        var points = 0
        var serve = Rate()
        var receive = Rate()
        var wins: [Technique: Int] = [:]
        var losses: [Technique: Int] = [:]
        var firstAttack = Rate()
        var thirdBallAttack = Rate()
        var thirdBallWithoutOpportunity = 0
        var servingClips: [UUID] = []
        var replay: [Metric: [UUID]] = [:]
        var positionWins: [ReviewStroke.CourtPosition: [Technique: Int]] = [:]
        var positionLosses: [ReviewStroke.CourtPosition: [Technique: Int]] = [:]
        var winClips: [Technique: [UUID]] = [:]
        var lossClips: [Technique: [UUID]] = [:]
        func ranked(_ entries: [Technique: Int]) -> [(key: Technique, value: Int)] {
            entries.sorted { $0.value == $1.value ? $0.key.label < $1.key.label : $0.value > $1.value }
        }
    }

    struct Coaching {
        struct Finding {
            let title: String
            let count: Int
            let positions: [String]
            let takeaway: String
        }

        let strength: Finding?
        let priority: Finding?
        let exercise: String
        let target: String?
    }

    func coaching(for side: MatchSide) -> Coaching {
        let player = players[side] ?? Player()
        func finding(_ entry: (key: Technique, value: Int), won: Bool, takeaway: String) -> Coaching.Finding {
            let positions = won ? player.positionWins : player.positionLosses
            let placements = ReviewStroke.CourtPosition.allCases.compactMap { place -> String? in
                guard let count = positions[place]?[entry.key], count > 0 else { return nil }
                return "\(place.rawValue) \(count) 分"
            }
            return Coaching.Finding(title: entry.key.label, count: entry.value, positions: placements, takeaway: takeaway)
        }
        let strength = player.ranked(player.wins).first.map { entry in
            let takeaway: String
            if entry.key.stage == .opponentServe || entry.key.stage == .opponentError {
                takeaway = "另看主动得分的回合，确定可重复使用的球路。"
            } else {
                takeaway = entry.value == 1 ? "回看这一球的得分条件。" : "再打时优先尝试这套球路。"
            }
            return finding(entry, won: true, takeaway: takeaway)
        }
        guard let loss = player.ranked(player.losses).first else {
            return Coaching(strength: strength, priority: nil,
                            exercise: "先回看关键分，标记发接发和相持中的失分。", target: nil)
        }
        let places = ReviewStroke.CourtPosition.allCases.sorted {
            (player.positionLosses[$0]?[loss.key] ?? 0) > (player.positionLosses[$1]?[loss.key] ?? 0)
        }
        let first = places[0], other = places[1]
        let firstCount = player.positionLosses[first]?[loss.key] ?? 0
        let otherCount = player.positionLosses[other]?[loss.key] ?? 0
        let directed = firstCount >= 2 && firstCount > otherCount
        let priority = finding(loss, won: false, takeaway: loss.value == 1 ? "回看同类球再定训练量。" : "优先修这一项。")
        let plan = directed ? "先固定\(first.rawValue)，再混入\(other.rawValue)。" : ""
        let check = if loss.key.scene == ReviewStroke.receivePopup || loss.key.scene == ReviewStroke.receiveAttacked {
            "每组 10 球，记冒高次数和被第三板直接抢攻的次数。"
        } else if loss.key.stage == .serve {
            "每组 10 球，记目标区命中数和直接失误数。"
        } else {
            "每组 10 球，记目标拍上台数和下一板续上数。"
        }
        let receiveStudy = loss.key.scene == ReviewStroke.receivePopup ? receivePopupSummary(for: side) : nil
        let drill = (receiveStudy?.annotated ?? 0) > 0 ? receiveStudy?.drill ?? loss.key.drill : loss.key.drill
        return Coaching(strength: strength, priority: priority, exercise: drill + plan, target: check)
    }

    enum Metric: Hashable {
        case points, serve, receive, close, run, first, opportunities, passed, lacked
        case stage(ReviewStroke, Bool)
        case position(ReviewStroke.CourtPosition, Bool?)
    }

    func clips(for metric: Metric, side: MatchSide) -> [UUID] {
        switch metric {
        case .serve: return players[side]?.servingClips ?? []
        case .receive: return players[side == .left ? .right : .left]?.servingClips ?? []
        case .run: return flowRows.compactMap { $0.flow.runs[side]?.ids }.max { $0.count < $1.count } ?? []
        case .close: return flowRows.flatMap { $0.flow.closeClips }
        case .stage(let stage, let won):
            return footage(for: side, won: won, stage: stage, title: "").rallies
        default: return players[side]?.replay[metric] ?? []
        }
    }

    func serviceClips(game: Double, side: MatchSide, serving: Bool) -> [UUID] {
        clips(for: serving ? .serve : .receive, side: side).filter { clipGames[$0] == game }
    }

    struct Comparison {
        let metric: Metric
        struct Reading {
            let text: String
            var detail: String? = nil
            var solid = 0.0
            var outline = 0.0
            var available = true

            static func count(_ value: Int?, scale: Int, unit: String = "分") -> Reading {
                guard let value else { return Reading(text: "暂无", available: false) }
                return Reading(text: "\(value) \(unit)", solid: Double(value) / Double(max(1, scale)))
            }

            static func rate(_ value: Rate) -> Reading {
                guard let percent = value.percentage else { return Reading(text: "暂无", available: false) }
                return Reading(text: "\(percent)%", detail: "\(value.won)/\(value.total)",
                               solid: Double(value.won) / Double(value.total))
            }

            static func position(_ count: GamePoints, scale: Int) -> Reading {
                guard count.left + count.right > 0 else { return Reading(text: "未标位置", available: false) }
                return Reading(text: "得 \(count.left) / 失 \(count.right)",
                               solid: Double(count.left) / Double(scale),
                               outline: Double(count.right) / Double(scale))
            }
        }

        let label: String
        let left: Reading
        let right: Reading
    }

    var comparison: [Comparison] {
        let left = players[.left] ?? Player(), right = players[.right] ?? Player()
        let close = flowRows.reduce(into: Rate()) {
            $0.won += $1.flow.close.won
            $0.total += $1.flow.close.total
        }
        let closeRight = Rate(won: close.total - close.won, total: close.total)
        let runs = [MatchSide.left, .right].map { side in
            flowRows.compactMap { $0.flow.runs[side]?.count }.max()
        }
        let pointScale = max(left.points, right.points)
        let runScale = runs.compactMap { $0 }.max() ?? 1
        return [
            Comparison(metric: .points, label: "确认得分", left: .count(left.points, scale: pointScale), right: .count(right.points, scale: pointScale)),
            Comparison(metric: .serve, label: "发球轮", left: .rate(left.serve), right: .rate(right.serve)),
            Comparison(metric: .receive, label: "接发轮", left: .rate(left.receive), right: .rate(right.receive)),
            Comparison(metric: .close, label: "胶着分", left: .rate(close), right: .rate(closeRight)),
            Comparison(metric: .run, label: "最长连得", left: .count(runs[0], scale: runScale), right: .count(runs[1], scale: runScale))
        ]
    }

    private(set) var initiativeMarked = 0
    private var noAttackMarked = 0

    var openingComparison: [Comparison] {
        let left = players[.left] ?? Player(), right = players[.right] ?? Player()
        func won(_ player: Player, at stage: ReviewStroke) -> Int {
            player.wins.filter { $0.key.stage == stage }.values.reduce(0, +)
        }
        func lost(_ player: Player, at stage: ReviewStroke) -> Int {
            player.losses.filter { $0.key.stage == stage }.values.reduce(0, +)
        }
        func counts(_ metric: Metric, _ label: String, _ a: Int?, _ b: Int?) -> Comparison {
            let scale = max(a ?? 0, b ?? 0)
            return Comparison(metric: metric, label: label, left: .count(a, scale: scale), right: .count(b, scale: scale))
        }
        let serve = counts(.stage(.serve, true), "发球直接得分", left.wins.isEmpty ? nil : won(left, at: .serve),
                           right.wins.isEmpty ? nil : won(right, at: .serve))
        let thirdWins = counts(.stage(.third, true), "第三板终结得分", left.wins.isEmpty ? nil : won(left, at: .third),
                                right.wins.isEmpty ? nil : won(right, at: .third))
        let thirdLosses = counts(.stage(.third, false), "第三板终结失分", left.losses.isEmpty ? nil : lost(left, at: .third),
                                  right.losses.isEmpty ? nil : lost(right, at: .third))
        return [serve, thirdWins, thirdLosses]
    }

    var initiativeComparison: [Comparison] {
        guard initiativeMarked > 0 else { return [] }
        let left = players[.left] ?? Player(), right = players[.right] ?? Player()
        let first = max(left.firstAttack.total, right.firstAttack.total)
        let lack = max(left.thirdBallWithoutOpportunity, right.thirdBallWithoutOpportunity)
        let missed = max(left.thirdBallAttack.total - left.thirdBallAttack.won, right.thirdBallAttack.total - right.thirdBallAttack.won)
        func lacked(_ player: Player) -> Comparison.Reading {
            let known = player.thirdBallAttack.total + player.thirdBallWithoutOpportunity
            return .count(known > 0 ? player.thirdBallWithoutOpportunity : nil, scale: lack, unit: "球")
        }
        func passed(_ player: Player) -> Comparison.Reading {
            .count(player.thirdBallAttack.total > 0 ? player.thirdBallAttack.total - player.thirdBallAttack.won : nil,
                   scale: missed, unit: "球")
        }
        let firstAttackIsMarked = first > 0 || noAttackMarked > 0
        return [
            Comparison(metric: .first, label: "先上手次数",
                       left: .count(firstAttackIsMarked ? left.firstAttack.total : nil, scale: first, unit: "球"),
                       right: .count(firstAttackIsMarked ? right.firstAttack.total : nil, scale: first, unit: "球")),
            Comparison(metric: .first, label: "先上手得分率", left: .rate(left.firstAttack), right: .rate(right.firstAttack)),
            Comparison(metric: .opportunities, label: "第三板出手率", left: .rate(left.thirdBallAttack), right: .rate(right.thirdBallAttack)),
            Comparison(metric: .passed, label: "第三板可攻未攻", left: passed(left), right: passed(right)),
            Comparison(metric: .lacked, label: "第三板没机会", left: lacked(left), right: lacked(right))
        ]
    }

    func serviceOpeningSummary(for side: MatchSide) -> String? {
        guard let player = players[side], player.serve.total > 0 else { return nil }
        let direct = player.wins.filter { $0.key.stage == .serve }.values.reduce(0, +)
        guard direct > 0, direct <= player.serve.won, direct < player.serve.total else { return nil }
        return "发球轮 \(player.serve.won)/\(player.serve.total)，其中发球直接拿 \(direct) 分；其余发球轮 \(player.serve.won - direct)/\(player.serve.total - direct)。"
    }

    func servingFootage(for side: MatchSide, title: String) -> AnalysisFootage {
        AnalysisFootage(title: title, rallies: players[side]?.servingClips ?? [])
    }

    var positionComparison: [Comparison] {
        let rows = ReviewStroke.CourtPosition.allCases.map { place in
            func tally(_ side: MatchSide) -> GamePoints {
                let player = players[side] ?? Player()
                return GamePoints(left: (player.positionWins[place] ?? [:]).values.reduce(0, +),
                                  right: (player.positionLosses[place] ?? [:]).values.reduce(0, +))
            }
            return (place, tally(.left), tally(.right))
        }
        let scale = rows.map { max($0.1.left + $0.1.right, $0.2.left + $0.2.right) }.max() ?? 0
        guard scale > 0 else { return [] }
        return rows.map { place, left, right in
            Comparison(metric: .position(place, nil), label: place.rawValue, left: .position(left, scale: scale), right: .position(right, scale: scale))
        }
    }

    struct ChaseSummary {
        let round: String
        let chase: GameFlow.Chase
        var result: String { chase.after.left == chase.after.right ? "追平" : "缩小分差" }
    }

    func chaseSummary(for side: MatchSide) -> ChaseSummary? {
        guard let best = flowRows.compactMap({ row in row.flow.chases[side].map { (row.id, $0) } })
            .max(by: { $0.1.recovered < $1.1.recovered }) else { return nil }
        return ChaseSummary(round: "第\(best.0)\(unit)", chase: best.1)
    }

    struct TechniqueBranch {
        struct Scene: Identifiable {
            let technique: Technique
            let count: Int
            var id: Technique { technique }
        }

        struct Stage: Identifiable {
            let stroke: ReviewStroke
            let scenes: [Scene]
            var id: ReviewStroke { stroke }
            var count: Int { scenes.reduce(0) { $0 + $1.count } }
            var showReasons: Bool { stroke != .opponentServe && stroke != .opponentError }
        }

        let won: Bool
        let total: Int
        let stages: [Stage]
        var label: String { won ? "得分" : "失分" }
        var unmarked: Int { total - stages.reduce(0) { $0 + $1.count } }
    }

    struct ThirdBallSample: Identifiable {
        let id: UUID
        let game: Int
        let number: Int
        let priority: Bool
        var outcome: InitiativeReview.Landing?
        let finish: InitiativeReview.Landing?
        let estimated: Bool
        let hasOverride: Bool
        let hand: ReviewStroke.CourtPosition?

        // Estimate only from a confirmed, explicit attacking stroke. A point
        // played to a later stroke carries no evidence of the third-ball action.
        static func estimate(_ point: PointAward, for side: MatchSide) -> InitiativeReview.Landing? {
            guard !point.automatic, point.inferredReasonPlayer != side,
                  let review = point.strokeReviews?[side.rawValue], review.stroke == .third else { return nil }
            switch (review.mainScenario, point.winner == side) {
            case ("拉球得分", true), ("攻球得分", true), ("抢攻得分", true): return .landed
            case ("拉球失误", false), ("攻球失误", false), ("抢攻失误", false): return .missed
            default: return nil
            }
        }
    }

    struct ThirdBallReport {
        static let target = 40
        var samples: [ThirdBallSample] = []
        var landed: [UUID] { samples.filter { $0.outcome == .landed }.map(\.id) }
        var missed: [UUID] { samples.filter { $0.outcome == .missed }.map(\.id) }
        var attempts: Int { landed.count + missed.count }
        var percentage: Double? { attempts > 0 ? Double(landed.count) * 100 / Double(attempts) : nil }
        var estimated: Int { samples.count { $0.estimated } }

        // Landing annotations describe a different question. Only a direct attacking
        // winner or error on stroke three belongs in the finishing percentage.
        var finishes: Self {
            Self(samples: samples.compactMap { sample in
                guard let finish = sample.finish else { return nil }
                var terminal = sample
                terminal.outcome = finish
                return terminal
            })
        }
        func at(_ position: ReviewStroke.CourtPosition) -> Self {
            Self(samples: samples.filter { $0.hand == position })
        }
        var nextTen: Int {
            max(0, Int(ceil(Double((attempts + 10) * Self.target) / 100)) - landed.count)
        }
        var queue: [UUID] {
            let open = samples.filter { $0.outcome == nil }
            return (open.filter(\.priority) + open.filter { !$0.priority }).map(\.id)
        }
    }

    var thirdBall: [MatchSide: ThirdBallReport] = [:]

    var players: [MatchSide: Player] = [:]

    func techniqueBranches(for side: MatchSide) -> [TechniqueBranch] {
        let player = players[side] ?? Player()
        return [true, false].map { won in
            let grouped = Dictionary(grouping: player.ranked(won ? player.wins : player.losses)) { $0.key.stage }
            let stages = ReviewStroke.allCases.compactMap { stage -> TechniqueBranch.Stage? in
                guard let entries = grouped[stage] else { return nil }
                return TechniqueBranch.Stage(stroke: stage, scenes: entries.map { .init(technique: $0.key, count: $0.value) })
            }
            let total = won ? player.points : players[side.opposite]?.points ?? 0
            return TechniqueBranch(won: won, total: total, stages: stages)
        }
    }
    struct ReceivePopupSummary {
        let count: Int
        let annotated: Int
        let rows: [(label: String, values: String)]
        let drill: String
    }

    private var receivePopups: [MatchSide: [ServeReceiveNote?]] = [:]
    private var receiveWins: [MatchSide: [Rally]] = [:]
    private var notes: [UUID: ServeReceiveNote] = [:]
    private var clipStarts: [UUID: Double] = [:]
    private var clipGames: [UUID: Double] = [:]

    func footage(for side: MatchSide, won: Bool, technique: Technique? = nil, stage: ReviewStroke? = nil,
                 game: Double? = nil, title: String) -> AnalysisFootage {
        let list = (won ? players[side]?.winClips : players[side]?.lossClips) ?? [:]
        let ids = list.filter { pair in
            if let technique { return pair.key == technique }
            return stage == nil || pair.key.stage == stage
        }.values.flatMap { $0 }.filter { game == nil || clipGames[$0] == game }.sorted {
            let a = clipStarts[$0] ?? 0, b = clipStarts[$1] ?? 0
            return a == b ? $0.uuidString < $1.uuidString : a < b
        }
        let isReceive = technique?.stage == .receive || stage == .receive
        let comparison: [UUID]
        if !won, isReceive, !ids.isEmpty {
            let references = ids.compactMap { notes[$0] }
            func similarity(_ clip: Rally) -> Int {
                guard let note = clip.serveReceiveNote else { return 0 }
                return references.map { ref in
                    (ref.spin != nil && ref.spin == note.spin ? 2 : 0) +
                        (ref.length != nil && ref.length == note.length ? 1 : 0) +
                        (ref.placement != nil && ref.placement == note.placement ? 1 : 0)
                }.max() ?? 0
            }
            comparison = (receiveWins[side] ?? []).sorted {
                let a = similarity($0), b = similarity($1)
                return a == b ? $0.start < $1.start : a > b
            }.prefix(2).map(\.id)
        } else { comparison = [] }
        return AnalysisFootage(title: title, rallies: ids, comparison: comparison)
    }

    func gameFootage(_ game: Double, title: String) -> AnalysisFootage {
        let ids = clipGames.filter { $0.value == game }.map(\.key).sorted {
            (clipStarts[$0] ?? 0) < (clipStarts[$1] ?? 0)
        }
        return AnalysisFootage(title: title, rallies: ids)
    }

    func receivePopupSummary(for player: MatchSide) -> ReceivePopupSummary? {
        guard let cases = receivePopups[player], !cases.isEmpty else { return nil }
        let notes = cases.compactMap { $0 }.filter(\.hasDetails)
        func ranked(_ values: [String]) -> [(label: String, count: Int)] {
            Dictionary(grouping: values, by: { $0 }).map { (label: $0.key, count: $0.value.count) }
                .sorted { $0.count == $1.count ? $0.label < $1.label : $0.count > $1.count }
        }
        let categories = [
            ("来球旋转", notes.compactMap { $0.spin?.rawValue }),
            ("发球长短", notes.compactMap { $0.length?.rawValue }),
            ("来球落点", notes.compactMap { $0.placement?.rawValue }),
            ("采用接法", notes.compactMap { $0.response?.rawValue }),
            ("复盘疑点", notes.compactMap { $0.check?.rawValue }),
        ]
        let rows = categories.compactMap { title, values -> (String, String)? in
            guard !values.isEmpty else { return nil }
            let counts = ranked(values).map { "\($0.label) \($0.count)球" }.joined(separator: "  ·  ")
            return (title, counts)
        }
        let checks = ranked(notes.compactMap { note in note.check == .unclear ? nil : note.check?.rawValue })
        let drill = checks.first.flatMap { ServeReceiveNote.Check(rawValue: $0.label)?.drill } ??
            ServeReceiveNote.Check.unclear.drill
        return ReceivePopupSummary(count: cases.count, annotated: notes.count, rows: rows, drill: drill)
    }

    struct GameRate {
        var serve = Rate()
        var receive = Rate()
    }
    struct ServiceResult {
        let rate: Rate
        let previous: Rate?

        var change: Int? {
            guard let current = rate.percentage, let old = previous?.percentage, current != old else { return nil }
            return current - old
        }

        var arrowLabel: String? { change.map { $0 > 0 ? "↑\($0)" : "↓\(-$0)" } }
    }

    struct ServiceRates {
        let serve: ServiceResult
        let receive: ServiceResult

        var hasChanges: Bool { serve.change != nil || receive.change != nil }
    }

    struct ServiceRow: Identifiable {
        let id: Int
        let left: ServiceRates
        let right: ServiceRates

        var hasChanges: Bool { left.hasChanges || right.hasChanges }
        static let changeLegend = "↑↓ 较上局变化（百分点）"
    }
    struct StageGame {
        let id: Double
        let number: Int
        let stats: Player
        var hasLabels: Bool { !stats.wins.isEmpty || !stats.losses.isEmpty }
        func tally(_ stage: ReviewStroke) -> (won: Int, lost: Int) {
            (stats.wins.filter { $0.key.stage == stage }.values.reduce(0,+),
             stats.losses.filter { $0.key.stage == stage }.values.reduce(0,+))
        }
    }
    var gameTechniques: [Double: [MatchSide: Player]] = [:]
    private(set) var gameFlows: [Double: GameFlow] = [:]
    let games: [GameMark]

    var scoredGames: [(id: Double, number: Int, sequence: [MatchSide])] {
        games.enumerated().compactMap { index, game in
            sequences[game.id].map { (game.id, index + 1, $0) }
        }
    }

    var trendScale: Int {
        max(11, scoredGames.map { game in
            let left = game.sequence.count { $0 == .left }
            return max(left, game.sequence.count - left)
        }.max() ?? 0)
    }

    var flowRows: [FlowRow] {
        scoredGames.compactMap { game in
            gameFlows[game.id].map { FlowRow(id: game.number, flow: $0) }
        }
    }

    func gameNumber(for id: Double) -> Int? {
        games.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    func stageGames(_ side: MatchSide) -> [StageGame] {
        scoredGames.map { game in
            StageGame(id: game.id, number: game.number, stats: gameTechniques[game.id]?[side] ?? Player())
        }
    }

    static func stageScale(_ games: [StageGame]) -> Int {
        max(1, games.flatMap { game in
            ReviewStroke.allCases.map { stage in
                let counts = game.tally(stage)
                return max(counts.won, counts.lost)
            }
        }.max() ?? 0)
    }

    static func stageChange(_ first: StageGame, _ second: StageGame) -> String? {
        let differences = ReviewStroke.allCases.map { stage in
            let a = first.tally(stage), b = second.tally(stage)
            return (stage, (b.won-b.lost) - (a.won-a.lost))
        }
        guard let minimum = differences.map({ $0.1 }).min(), minimum < 0 else { return nil }
        let names = differences.filter { $0.1 == minimum }.map { $0.0.rawValue }.joined(separator:"、")
        return "\(names)净得分比第\(first.number)局少 \(-minimum) 分"
    }
    var gameRates: [Double: [MatchSide: GameRate]] = [:]

    // Aggregate points, not percentages. Games with more serves carry more weight.
    func serviceTotal(side: MatchSide, serving: Bool) -> Rate {
        let player = players[side] ?? Player()
        return serving ? player.serve : player.receive
    }

    var serviceRows: [ServiceRow] {
        var previous: [MatchSide: GameRate] = [:]
        return games.enumerated().compactMap { index, game in
            let current = gameRates[game.id] ?? [:]
            defer { previous = current }
            guard sequences[game.id] != nil else { return nil }
            func rates(_ side: MatchSide) -> ServiceRates {
                let game = current[side] ?? GameRate()
                return ServiceRates(serve: ServiceResult(rate: game.serve, previous: previous[side]?.serve),
                                    receive: ServiceResult(rate: game.receive, previous: previous[side]?.receive))
            }
            return ServiceRow(id: index + 1, left: rates(.left), right: rates(.right))
        }
    }
    var sequences: [Double: [MatchSide]] = [:]
    var pending = 0
    var points: Int { players.values.reduce(0) { $0 + $1.points } }
    let result: ResultSummary
    let game: Double?
    let unit: String
    var hasScores: Bool { points > 0 || result.games.contains { $0.score != nil } }

    init(board: Scoreboard, rallies: [Rally], games: [GameMark], game: Double? = nil, scoreContext: [Rally]? = nil) {
        self.games = games
        self.game = game
        unit = board.unit
        result = ResultSummary(board: board, games: games, rallies: scoreContext ?? rallies, selectedGame: game)
        let dismissed = result.games.reduce(into: Set<UUID>()) { ids, game in
            if game.approved, let approval = game.approval { ids.formUnion(approval.candidates) }
        }
        let groups = Dictionary(grouping: rallies.filter { !$0.excludedAsDuplicate && !dismissed.contains($0.id) }) { board.gameID(at: $0.pointTime) }
        if let game, result.scoped, result.cumulative {
            let count = (groups[game] ?? []).count { !board.isNonPoint($0) && board.award(for: $0)?.automatic == false }
            segmentPhases = SegmentPhases(count: count)
        } else {
            segmentPhases = nil
        }
        let context = scoreContext.map {
            Dictionary(grouping: $0.filter { !$0.excludedAsDuplicate && !dismissed.contains($0.id) }) { board.gameID(at: $0.pointTime) }
        } ?? groups
        let corrections = Dictionary(grouping: board.cues) { board.gameID(at: $0.time) }
        let confirmed = board.format.pointTarget == nil ? [] :
            board.confirmedGameScores(for: Set(context.values.flatMap { $0.map(\.id) }))
        let allGroups = Dictionary(grouping: scoreContext ?? rallies) { board.gameID(at: $0.pointTime) }
        for mark in games where game == nil || game == mark.id {
            let id = mark.id
            guard let group = groups[id] else { continue }
            let ordered = group.sorted { $0.start < $1.start }
            let turns = board.serviceTurns(in: (context[id] ?? group).sorted { $0.start < $1.start })
            let start = board.openingScore(for: mark, confirmed: confirmed)
            let opening = GamePoints(left: start.left, right: start.right)
            gameFlows[id] = Self.flow(in: context[id] ?? group, board: board, opening: opening, segment: segmentPhases,
                                      corrections: corrections[id] ?? [], included: Set(group.map(\.id)))
            let number = (games.firstIndex(where: { $0.id == id }) ?? 0) + 1
            let allClips = allGroups[id] ?? []
            var numbers: [UUID: Int] = [:]
            for (index, clip) in allClips.enumerated() { numbers[clip.id] = index + 1 }
            for rally in ordered where !board.isNonPoint(rally) {
                guard let award = board.award(for: rally), !award.automatic else { pending += 1; continue }
                sequences[id, default: []].append(award.winner)
                players[award.winner, default: Player()].points += 1
                players[award.winner, default: Player()].replay[.points, default: []].append(rally.id)
                clipStarts[rally.id] = rally.start
                clipGames[rally.id] = id
                if let note = rally.serveReceiveNote { notes[rally.id] = note }
                let server = turns[rally.id]?.player
                if let server { players[server, default: Player()].servingClips.append(rally.id) }
                if rally.isBoundaryConfirmed, !board.isNoServeSegment(rally) {
                    // An explicit third-stroke annotation is stronger than inferred serve
                    // rotation across unreviewed gaps. Never replace a manual server.
                    let tagged = [MatchSide.left, .right].filter { award.strokeReviews?[$0.rawValue]?.stroke == .third &&
                        award.inferredReasonPlayer != $0 }
                    let explicit = turns[rally.id]?.supersedesEarlierEdit == true ? server :
                        (rally.serverOverride ?? rally.serveReceiveNote?.server)
                    let thirdSide = explicit ?? (tagged.count == 1 ? tagged.first : server)
                    if let side = thirdSide {
                        let reason = award.strokeReviews?[side.rawValue]
                        let recorded = award.initiative?.landing(for: side)
                        let estimate = ThirdBallSample.estimate(award, for: side)
                        let sample = ThirdBallSample(id: rally.id, game: number, number: numbers[rally.id] ?? 0,
                            priority: reason?.stroke == .third || award.initiative?.thirdBall == .attacked,
                            outcome: recorded ?? estimate, finish: estimate, estimated: recorded == nil && estimate != nil,
                            hasOverride: award.initiative?.landing?.server == side,
                            hand: reason?.stroke == .third ? reason?.recordedPosition : nil)
                        thirdBall[side, default: ThirdBallReport()].samples.append(sample)
                    }
                }
                if let review = award.initiative, !review.isEmpty {
                    initiativeMarked += 1
                    if let attacker = review.firstAttack?.player {
                        players[attacker, default: Player()].firstAttack.add(attacker == award.winner)
                        players[attacker, default: Player()].replay[.first, default: []].append(rally.id)
                    } else if review.firstAttack == .noAttack {
                        noAttackMarked += 1
                    }
                    if let server, let third = review.attackDecision(for: server) {
                        if third == .noOpportunity {
                            players[server, default: Player()].thirdBallWithoutOpportunity += 1
                            players[server, default: Player()].replay[.lacked, default: []].append(rally.id)
                        } else {
                            players[server, default: Player()].thirdBallAttack.add(third == .attacked)
                            players[server, default: Player()].replay[.opportunities, default: []].append(rally.id)
                            if third == .passed {
                                players[server, default: Player()].replay[.passed, default: []].append(rally.id)
                            }
                        }
                    }
                }
                for side in [MatchSide.left, .right] {
                    let won = side == award.winner
                    if let server {
                        if server == side { gameRates[id, default: [:]][side, default: GameRate()].serve.add(won); players[side, default: Player()].serve.add(won) }
                        else { gameRates[id, default: [:]][side, default: GameRate()].receive.add(won); players[side, default: Player()].receive.add(won) }
                    }
                    let recorded = award.strokeReviews?[side.rawValue]
                    var review = recorded
                    if review == nil, !won { review = Self.opponentLoss(from: award.strokeReviews?[award.winner.rawValue]) }
                    if review == nil, side == board.markedPlayer, !won, let stage = rally.lossStage {
                        review = StrokeReview(stroke: .from(stage), scenario: nil)
                    }
                    if won, let server {
                        if server != side { receiveWins[side, default: []].append(rally) }
                    } else if won, review?.stroke == .receive {
                        receiveWins[side, default: []].append(rally)
                    }
                    let scene = review?.mainScenario
                    guard let review, review.stroke != .unclear else { continue }
                    if !won, review.stroke == .receive, scene == ReviewStroke.receivePopup {
                        receivePopups[side, default: []].append(rally.serveReceiveNote)
                    }
                    let technique = Technique(stage: review.stroke, scene: scene == "只记拍次" ? nil : scene)
                    if let place = recorded?.recordedPosition {
                        players[side, default: Player()].replay[.position(place, won), default: []].append(rally.id)
                        if won { players[side, default: Player()].positionWins[place, default: [:]][technique, default: 0] += 1 }
                        else { players[side, default: Player()].positionLosses[place, default: [:]][technique, default: 0] += 1 }
                    }
                    if won { gameTechniques[id,default: [:]][side,default:Player()].wins[technique,default:0] += 1 }
                    else { gameTechniques[id,default: [:]][side,default:Player()].losses[technique,default:0] += 1 }
                    if won {
                        players[side, default: Player()].wins[technique, default: 0] += 1
                        players[side, default: Player()].winClips[technique, default: []].append(rally.id)
                    } else {
                        players[side, default: Player()].losses[technique, default: 0] += 1
                        players[side, default: Player()].lossClips[technique, default: []].append(rally.id)
                    }
                }
            }
        }
    }
}

extension MatchAnalysis {
    private static func flow(in context: [Rally], board: Scoreboard, opening: GamePoints, segment: SegmentPhases?,
                             corrections: [ScoreCue], included: Set<UUID>) -> GameFlow {
        var result = GameFlow()
        let target = board.format.pointTarget
        let offset = segment == nil ? GamePoints() : opening
        var score = GamePoints(left: opening.left - offset.left, right: opening.right - offset.right)
        var ordinal = 0
        var reconciled = true
        var run: GameFlow.Run?
        var deepestDeficits: [MatchSide: GamePoints] = [:]
        var cues = corrections[...]
        for rally in context.sorted(by: { $0.pointTime < $1.pointTime }) where !board.isNonPoint(rally) {
            while let cue = cues.first, cue.time < rally.pointTime {
                score = GamePoints(left: cue.score.left - offset.left, right: cue.score.right - offset.right)
                reconciled = true
                run = nil
                deepestDeficits.removeAll()
                cues.removeFirst()
            }
            guard let award = board.award(for: rally), !award.automatic else {
                reconciled = false
                run = nil
                deepestDeficits.removeAll()
                continue
            }
            let includedPoint = included.contains(rally.id)
            // A pending score hides the margin but not the order of confirmed points.
            if includedPoint, let segment {
                ordinal += 1
                result.phases[segment.phase(at: ordinal), default: Rate()].add(award.winner == .left)
            }
            guard reconciled else {
                if includedPoint && segment == nil { result.missingContext += 1 }
                continue
            }
            let before = score
            let winner = award.winner
            let lead = max(before.left, before.right)
            let margin = abs(before.left - before.right)
            if winner == .left { score.left += 1 } else { score.right += 1 }
            guard includedPoint else {
                run = nil
                deepestDeficits.removeAll()
                continue
            }
            let leftMargin = before.left - before.right
            if leftMargin != 0 {
                let trailing: MatchSide = leftMargin < 0 ? .left : .right
                let deepest = deepestDeficits[trailing] ?? before
                let originalDeficit = abs(deepest.left - deepest.right)
                let deficit = abs(leftMargin)
                if deficit > originalDeficit { deepestDeficits[trailing] = before }
                else { deepestDeficits[trailing] = deepest }
                if winner == trailing {
                    let peak = deepestDeficits[trailing] ?? before
                    let recovered = abs(peak.left - peak.right) - abs(score.left - score.right)
                    if recovered > (result.chases[trailing]?.recovered ?? 0) {
                        result.chases[trailing] = GameFlow.Chase(before: peak, after: score, recovered: recovered)
                    }
                }
                if score.left == score.right { deepestDeficits.removeAll() }
            }
            if let segment {
                if segment.phase(at: ordinal) == .late && margin <= 2 {
                    result.close.add(winner == .left)
                    result.closeClips.append(rally.id)
                }
            } else {
                let phase: Phase = if let target {
                    lead < target / 3 ? .opening : (lead < 2 * target / 3 ? .middle : .late)
                } else {
                    before.left + before.right < 6 ? .opening : (lead < 8 ? .middle : .late)
                }
                result.phases[phase, default: Rate()].add(winner == .left)
                if lead >= (target.map { $0 - 3 } ?? 8), margin <= 2 {
                    result.close.add(winner == .left)
                    result.closeClips.append(rally.id)
                }
            }
            let left = before.left + offset.left, right = before.right + offset.right
            let isPointToWin = target.map { max(left, right) == $0 - 1 } ?? (lead >= 10 && (lead == 10 || margin == 1))
            if left != right && isPointToWin {
                let holder: MatchSide = left > right ? .left : .right
                result.conversions[holder, default: Rate()].add(winner == holder)
            }
            if var current = run, current.player == winner {
                current.count += 1
                current.ids.append(rally.id)
                current.after = score
                run = current
            } else {
                run = GameFlow.Run(player: winner, before: before, after: score, ids: [rally.id])
            }
            if let run {
                if run.count > (result.longest?.count ?? 0) { result.longest = run }
                if run.count > (result.runs[run.player]?.count ?? 0) { result.runs[run.player] = run }
            }
        }
        return result
    }

    func openingShift(board: Scoreboard) -> String? {
        guard board.format.pointTarget == nil else { return nil }
        let samples = scoredGames.compactMap { game -> (Int, Int)? in
            guard let rate = gameFlows[game.id]?.phases[.opening], rate.total == 6 else { return nil }
            return (game.number, rate.won)
        }
        guard let first = samples.first, let last = samples.last, abs(last.1 - first.1) >= 2 else { return nil }
        let side: MatchSide = last.1 > first.1 ? .left : .right
        let early = side == .left ? first.1 : 6 - first.1
        let late = side == .left ? last.1 : 6 - last.1
        return "开局前 6 分，\(result.name(side, board: board))在第\(first.0)局拿了 \(early) 分，第\(last.0)局拿了 \(late) 分。"
    }

    static func gamePointEvents(_ flow: GameFlow, race: Bool = false) -> [(side: MatchSide, detail: String)] {
        [MatchSide.left, .right].flatMap { side -> [(MatchSide, String)] in
            guard let rate = flow.conversions[side], rate.total > 0 else { return [] }
            let saves = rate.total - rate.won
            var events: [(MatchSide, String)] = []
            if saves > 0 { events.append((side.opposite, "救回 \(saves) 个\(race ? "赛点" : "局点")")) }
            if rate.won > 0 { events.append((side, race ? "拿下比赛" : "拿下本局")) }
            return events
        }
    }
}

private enum AnalysisPlayerColor: String {
    case blue, gold

    private var inkRGB: UInt32 { self == .blue ? 0x21578A : 0x86540B }
    private var fillRGB: UInt32 { self == .blue ? 0xDFEEFA : 0xFFEDC4 }
    var ink: Color { color(inkRGB) }
    var plotOnDark: Color { color(self == .blue ? 0x81B9F1 : 0xFFD278) }
    var fill: Color { color(fillRGB) }
    var inkHex: String { String(format: "#%06X", inkRGB) }
    var fillHex: String { String(format: "#%06X", fillRGB) }
    var marker: String { self == .blue ? "●" : "◆" }
    var stroke: StrokeStyle { StrokeStyle(lineWidth: 2, dash: self == .blue ? [] : [5, 3]) }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

private struct AnalysisPlayers {
    let board: Scoreboard
    let result: MatchAnalysis.ResultSummary

    func name(_ side: MatchSide) -> String { result.name(side, board: board) }
    func color(_ side: MatchSide) -> AnalysisPlayerColor {
        side == (board.markedPlayer ?? .left) ? .blue : .gold
    }

    func tag(_ side: MatchSide, value: String? = nil) -> some View {
        let color = color(side)
        return HStack(spacing: 3) {
            Text(color.marker).font(.system(size: 7)).accessibilityHidden(true)
            Text(name(side)).lineLimit(result.lineup?.isDoubles == true ? 2 : 1).minimumScaleFactor(0.8)
            if let value { Text(value).fontWeight(.bold).monospacedDigit().fixedSize() }
        }
        .fontWeight(.semibold)
        .foregroundStyle(color.ink)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.fill, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityElement(children: .combine)
    }

    var legend: some View {
        HStack(spacing: 5) {
            tag(.left)
            tag(.right)
        }
    }

    func score(_ left: Int, _ right: Int) -> some View {
        HStack(spacing: 3) {
            scoreChip(left, side: .left)
            scoreChip(right, side: .right)
        }
        .fontWeight(.semibold).monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name(.left)) \(left) 分，\(name(.right)) \(right) 分")
    }

    private func scoreChip(_ points: Int, side: MatchSide) -> some View {
        let color = color(side)
        return Text("\(points)").foregroundStyle(color.ink)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(color.fill, in: RoundedRectangle(cornerRadius: 3))
    }
}

// Whole-match sidebar. Totals include recorded points in unfinished games,
// while win counts only include games that meet the existing result rules.
private struct MatchResultOverview: View {
    let players: AnalysisPlayers
    let chooseGame: (Int) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: Int?
    private var result: MatchAnalysis.ResultSummary { players.result }
    private var board: Scoreboard { players.board }
    private var first: MatchSide { board.markedPlayer ?? .left }
    private var dark: Bool { scheme == .dark }

    private func ink(_ side: MatchSide) -> Color {
        let color = players.color(side)
        return dark ? color.plotOnDark : color.ink
    }

    private func bar(_ side: MatchSide) -> Color {
        if dark { return ink(side).opacity(0.85) }
        return side == first ? Color(red: 0.21, green: 0.39, blue: 0.56)
                             : Color(red: 0.78, green: 0.57, blue: 0.26)
    }

    private func points(_ score: GamePoints?, _ side: MatchSide) -> Int? {
        score.map { side == .left ? $0.left : $0.right }
    }

    private func margin(_ score: GamePoints) -> Int {
        first == .left ? score.left - score.right : score.right - score.left
    }

    private func total(_ side: MatchSide, score: GamePoints?, compact: Bool) -> some View {
        let value = points(score, side).map(String.init) ?? "—"
        let name = HStack(spacing: 5) {
            if side == first { Circle().fill(bar(side)).frame(width: 7, height: 7) }
            Text(players.name(side)).lineLimit(1).minimumScaleFactor(0.8)
            if side != first { Image(systemName: "diamond.fill").font(.system(size: 8)).foregroundStyle(bar(side)) }
        }.font(compact ? .caption.bold() : .body.weight(.semibold))
        let number = Text(value).font(.system(size: compact ? 21 : 25, weight: .semibold)).monospacedDigit().fixedSize()
        return Group {
            if compact {
                VStack(spacing: 2) { name; number }
            } else {
                HStack(spacing: 5) {
                    if side == first { name.fixedSize(); Spacer(minLength: 0); number }
                    else { number; Spacer(minLength: 0); name.fixedSize() }
                }
            }
        }
        .foregroundStyle(ink(side))
        .frame(maxWidth: .infinity)
    }

    private func summary(pending: Int) -> some View {
        let score = result.totalPoints
        let caption = VStack(spacing: 2) {
            Text(result.cumulative ? "累计总分" : pending > 0 ? "已记得分" : "总得分")
            if let score {
                let gap = abs(margin(score))
                Text(gap == 0 ? "双方持平" : "相差 \(gap) 分").fontWeight(.medium)
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                total(first, score: score, compact: false)
                caption
                total(first.opposite, score: score, compact: false)
            }
            HStack(spacing: 4) {
                total(first, score: score, compact: true)
                caption
                total(first.opposite, score: score, compact: true)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 56)
        .background(LinearGradient(colors: [bar(first).opacity(dark ? 0.19 : 0.09),
                                            bar(first.opposite).opacity(dark ? 0.15 : 0.08)],
                                   startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 10))
    }

    private func half(_ side: MatchSide, score: GamePoints?, scale: Int) -> some View {
        let value = points(score, side)
        let number = Text(value.map(String.init) ?? "—").foregroundStyle(ink(side)).fixedSize()
        return GeometryReader { proxy in
            let labelSpace: CGFloat = scale >= 100 ? 29 : 22
            let width = max(0, proxy.size.width - labelSpace) * CGFloat(value ?? 0) / CGFloat(scale)
            let strip = RoundedRectangle(cornerRadius: 2.5).fill(bar(side)).frame(width: width, height: 7)
            HStack(spacing: 5) {
                if side == first { number; strip } else { strip; number }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side == first ? .trailing : .leading)
        }
        .frame(height: 25)
    }

    private func row(_ game: MatchAnalysis.ResultSummary.Game, scale: Int) -> some View {
        let title = "第\(game.id)\(board.unit)"
        let difference = game.score.map(margin)
        let delta = difference.map { $0 > 0 ? "+\($0)" : $0 == 0 ? "0" : "−\(abs($0))" } ?? "—"
        let tint = difference == nil || difference == 0 ? Color.secondary : ink((difference ?? 0) > 0 ? first : first.opposite)
        return Button { chooseGame(game.id) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: game.needsReview ? "clock" : "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(game.needsReview ? Color.secondary : Color.teal)
                        Text(title)
                    }
                    .font(.caption).frame(width: 57, alignment: .leading)
                    half(first, score: game.score, scale: scale)
                    Text(":").foregroundStyle(.secondary).frame(width: 8)
                    half(first.opposite, score: game.score, scale: scale)
                    Text(delta).foregroundStyle(tint).frame(width: 36, alignment: .trailing)
                }
                .font(.callout.weight(.medium).monospacedDigit())
                if let matchup = game.matchup {
                    Text(matchup).font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 5)
            .background(bar(first).opacity(hovered == game.id ? 0.14 : game.id.isMultiple(of: 2) ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = game.id } else if hovered == game.id { hovered = nil }
        }
        .help("\(title) · \(game.reviewDetail ?? game.status) · 查看本\(board.unit)分析")
        .accessibilityLabel("\(title)，\(game.status)，\(players.name(first)) \(points(game.score, first).map(String.init) ?? "—")，\(players.name(first.opposite)) \(points(game.score, first.opposite).map(String.init) ?? "—")")
    }

    var body: some View {
        let pending = result.games.count(where: \.needsReview)
        let scale = max(1, result.games.compactMap(\.score).map { max($0.left, $0.right) }.max() ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(result.title(board: board)).font(.headline)
                Spacer()
                Text("\(board.format == .friendly ? "友谊赛" : "整场") · \(result.games.count) \(board.unit)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            summary(pending: pending)
            HStack {
                Text(result.cumulative ? "累计分差" : "逐局分差").font(.callout.bold())
                Spacer()
                Text("右侧为\(players.name(first))的得分差").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            VStack(spacing: 0) {
                ForEach(result.games) { game in row(game, scale: scale) }
            }
            Divider()
            HStack(spacing: 5) {
                if result.showsWins(board: board) {
                    Text(board.kind == .team ? "已确认胜场" : "已确认胜局")
                    Text("\(points(result.wins, first) ?? 0)").foregroundStyle(ink(first)).bold()
                    Text(":")
                    Text("\(points(result.wins, first.opposite) ?? 0)").foregroundStyle(ink(first.opposite)).bold()
                } else if board.format == .friendly {
                    Text("各局独立计分")
                }
                Spacer(minLength: 0)
                if pending > 0 {
                    Label("\(pending) \(board.unit)待核对", systemImage: "clock")
                } else if result.winner != nil {
                    Text(result.status(board: board))
                } else {
                    Label("全部已核对", systemImage: "checkmark.circle")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ResultTable: View {
    let result: MatchAnalysis.ResultSummary
    let games: [MatchAnalysis.ResultSummary.Game]
    let players: AnalysisPlayers

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                table(games)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(stride(from: 0, to: games.count, by: 4)), id: \.self) { start in
                        table(Array(games.dropFirst(start).prefix(4)))
                    }
                }
            }
            let notes = result.notes(for: games, board: players.board)
            if !notes.isEmpty {
                Text(notes).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func table(_ columns: [MatchAnalysis.ResultSummary.Game]) -> some View {
        Grid(horizontalSpacing: 7, verticalSpacing: 6) {
            GridRow {
                Text(result.participantTitle(board: players.board)).gridColumnAlignment(.leading)
                ForEach(columns) { game in
                    Text(result.columnTitle(game, board: players.board)).fixedSize()
                }
                if !result.scoped { Text(result.cumulative ? "累计总分" : "总得分").fixedSize() }
                if result.showsWins(board: players.board) {
                    Text(players.board.kind == .team ? "胜场" : "大比分").fixedSize()
                }
            }.fontWeight(.semibold).foregroundStyle(.secondary)
            Divider()
            ForEach([MatchSide.left, .right], id: \.self) { side in
                GridRow {
                    players.tag(side).frame(maxWidth: 128, alignment: .leading)
                    ForEach(columns) { game in
                        score(points(for: side, from: game.score), side: side)
                    }
                    if !result.scoped { score(points(for: side, from: result.totalPoints), side: side) }
                    if result.showsWins(board: players.board) {
                        score(points(for: side, from: result.wins), side: side)
                    }
                }
            }
        }
    }

    private func points(for side: MatchSide, from scores: GamePoints?) -> Int? {
        side == .left ? scores?.left : scores?.right
    }

    private func score(_ points: Int?, side: MatchSide) -> some View {
        let color = players.color(side)
        return Text(points.map(String.init) ?? "—")
            .fontWeight(.bold).monospacedDigit()
            .foregroundStyle(color.ink)
            .frame(minWidth: 22)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(color.fill, in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct GameFlowTable: View {
    let rows: [MatchAnalysis.FlowRow]
    let players: AnalysisPlayers

    let details: [String]

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 7) {
            GridRow {
                Text("比赛\(players.board.unit)").gridColumnAlignment(.leading)
                heading("开局", detail: details[0])
                heading("中段", detail: details[1])
                heading("收尾", detail: details[2])
                heading("胶着分", detail: "分差≤2")
            }.fontWeight(.semibold).foregroundStyle(.secondary)
            Divider()
            ForEach(rows) { row in
                GridRow {
                    Text("第\(row.id)\(players.board.unit)").fontWeight(.semibold)
                    ForEach(MatchAnalysis.Phase.allCases, id: \.self) { phase in
                        score(row.flow.phases[phase] ?? .init())
                    }
                    score(row.flow.close)
                }
            }
        }
        .monospacedDigit()
        .padding(9)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func score(_ rate: MatchAnalysis.Rate) -> some View {
        if rate.total > 0 {
            let share = Double(rate.won) / Double(rate.total)
            VStack(spacing: 2) {
                players.score(rate.won, rate.total - rate.won)
                AnalysisMeter(reading: .init(text: "", solid: share, outline: 1 - share),
                              color: players.color(.left), height: 4, secondColor: players.color(.right))
                    .frame(maxWidth: 48)
            }
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }

    private func heading(_ title: String, detail: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
            Text(detail).fontWeight(.regular)
        }.fixedSize()
    }
}

private struct GameFlowDetailsTable: View {
    let rows: [MatchAnalysis.FlowRow]
    let players: AnalysisPlayers
    var includeRunScore = true

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
            GridRow {
                Text("比赛\(players.board.unit)")
                Text("最长连得")
                Text(players.board.format.pointTarget == nil ? "局点结果" : "赛点结果")
            }.fontWeight(.semibold).foregroundStyle(.secondary)
            Divider()
            ForEach(rows) { row in
                GridRow(alignment: .top) {
                    Text("第\(row.id)\(players.board.unit)").fontWeight(.semibold).fixedSize()
                    if let run = row.flow.longest, run.count >= 2 {
                        VStack(alignment: .leading, spacing: 3) {
                            event(run.player, detail: "连得 \(run.count) 分")
                            if includeRunScore {
                                Text("\(run.before.left):\(run.before.right) → \(run.after.left):\(run.after.right)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else { Text("—").foregroundStyle(.secondary) }
                    let gamePoints = MatchAnalysis.gamePointEvents(row.flow, race: players.board.format.pointTarget != nil)
                    if gamePoints.isEmpty {
                        Text("—").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(gamePoints.enumerated()), id: \.offset) { _, point in
                                event(point.side, detail: point.detail)
                            }
                        }
                    }
                }
            }
        }
        .monospacedDigit()
        .padding(9)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
    }

    private func event(_ side: MatchSide, detail: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { players.tag(side).fixedSize(); Text(detail).fixedSize() }
            VStack(alignment: .leading, spacing: 2) { players.tag(side); Text(detail) }
        }
    }
}

private struct MatchFlowSection: View {
    let report: MatchAnalysis
    let players: AnalysisPlayers
    var printDetails = false

    var body: some View {
        let rows = report.flowRows
        VStack(alignment: .leading, spacing: 8) {
            if let shift = report.openingShift(board: players.board) { Text(shift).fontWeight(.semibold) }
            players.legend
            GameFlowTable(rows: rows, players: players, details: report.phaseDetails(target: players.board.format.pointTarget))
            if printDetails {
                GameFlowDetailsTable(rows: rows, players: players)
            } else {
                DisclosureGroup(players.board.format.pointTarget == nil ? "连得分和局点" : "连得分和赛点") {
                    GameFlowDetailsTable(rows: rows, players: players).padding(.top, 5)
                }
            }
            Text(report.keyDefinition(target: players.board.format.pointTarget)).foregroundStyle(.secondary)
            let pendingContext = rows.reduce(0) { $0 + $1.flow.missingContext }
            if pendingContext > 0 {
                Text("\(pendingContext) 球因比分待核对，暂未分段。").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ServiceRateChart: View {
    let rows: [MatchAnalysis.ServiceRow]
    let players: AnalysisPlayers
    let report: MatchAnalysis
    let play: (([UUID]) -> Void)?
    @State private var chosen: MatchSide?
    @State private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    private var side: MatchSide {
        chosen ?? [MatchSide.left, .right].first { ["小八", "小8"].contains(players.name($0)) }
            ?? players.board.markedPlayer ?? .left
    }

    private func tint(_ serve: Bool) -> Color {
        if serve { return scheme == .dark ? .cyan : Color(red: 0.12, green: 0.36, blue: 0.60) }
        return scheme == .dark ? .yellow : Color(red: 0.83, green: 0.55, blue: 0.12)
    }

    private func value(_ row: MatchAnalysis.ServiceRow, serve: Bool) -> MatchAnalysis.ServiceResult {
        let result = side == .left ? row.left : row.right
        return serve ? result.serve : result.receive
    }

    private func summary(_ serve: Bool) -> some View {
        let rate = report.serviceTotal(side: side, serving: serve)
        return HStack(spacing: 5) {
            Circle().fill(serve ? tint(serve) : Color.clear)
                .overlay(Circle().stroke(tint(serve), lineWidth: 1.6)).frame(width: 7, height: 7)
            Text(serve ? "发球" : "接发")
            Text(rate.percentage.map { "\($0)%" } ?? "—").font(.headline.monospacedDigit())
        }
        .help("整场" + (serve ? "发球" : "接发") + "得分 " + rate.label)
    }

    private func point(_ index: Int, serve: Bool, step: CGFloat) -> CGPoint? {
        let row = rows[index]
        guard let percent = value(row, serve: serve).rate.percentage else { return nil }
        let other = value(row, serve: !serve).rate.percentage
        // Separate near-coincident targets without changing either percentage.
        let shift: CGFloat = other.map { abs($0 - percent) < 15 } == true ? (serve ? -7 : 7) : 0
        return CGPoint(x: step * (CGFloat(index) + 0.5) + shift, y: 110 - CGFloat(percent))
    }

    private func path(serve: Bool, step: CGFloat) -> Path {
        Path { line in
            var last: Int?
            for i in rows.indices {
                guard let dot = point(i, serve: serve, step: step) else { continue }
                if last == rows[i].id - 1 { line.addLine(to: dot) }
                else { line.move(to: dot) }
                last = rows[i].id
            }
        }
    }

    private func series(serve: Bool, step: CGFloat) -> some View {
        let color = tint(serve)
        let name = serve ? "发球" : "接发"
        return ZStack(alignment: .topLeading) {
            path(serve: serve, step: step)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round,
                                                   dash: serve ? [] : [4, 4]))
                .allowsHitTesting(false)
            ForEach(rows.indices, id: \.self) { i in
                if let dot = point(i, serve: serve, step: step) {
                    let row = rows[i]
                    let result = value(row, serve: serve)
                    Button {
                        guard report.games.indices.contains(row.id - 1) else { return }
                        play?(report.serviceClips(game: report.games[row.id - 1].id, side: side, serving: serve))
                    } label: {
                        Circle()
                            .fill(serve ? color : Color(nsColor: .controlBackgroundColor))
                            .overlay(Circle().stroke(color, lineWidth: 1.7))
                            .frame(width: hovered == row.id ? 8 : 5, height: hovered == row.id ? 8 : 5)
                            .frame(width: 14, height: 15).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(play == nil)
                    .accessibilityLabel("第\(row.id)\(report.unit)\(name)得分 \(result.rate.label)")
                    .position(dot)
                }
            }
        }
    }

    private func detail(_ row: MatchAnalysis.ServiceRow, serve: Bool) -> some View {
        let result = value(row, serve: serve)
        return HStack(spacing: 3) {
            Text(serve ? "发球" : "接发").foregroundStyle(.secondary)
            Text(result.rate.label).bold()
            if let arrow = result.arrowLabel { Text(arrow).foregroundStyle(.secondary) }
        }
    }

    private var plot: some View {
        HStack(spacing: 4) {
            VStack(alignment: .trailing) {
                Text("100%")
                Spacer()
                Text("50%")
                Spacer()
                Text("0%")
            }.font(.caption2).foregroundStyle(.secondary).frame(height: 112).padding(.bottom, 20)
            GeometryReader { geometry in
                let step = max(33, geometry.size.width / CGFloat(max(1, rows.count)))
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1).offset(y: 60)
                        ForEach(rows.indices, id: \.self) { i in
                            let active = hovered == rows[i].id
                            VStack(spacing: 3) {
                                Rectangle().fill(Color.secondary.opacity(active ? 0.45 : 0))
                                    .frame(width: 1, height: 116)
                                Text(String(rows[i].id)).font(.caption2.monospacedDigit())
                                    .foregroundStyle(active ? Color.primary : Color.secondary)
                            }.frame(width: step).offset(x: CGFloat(i) * step)
                        }
                        series(serve: true, step: step)
                        series(serve: false, step: step)
                    }
                    .frame(width: CGFloat(rows.count) * step, height: 140)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let i = Int(location.x / step)
                            hovered = rows.indices.contains(i) ? rows[i].id : nil
                        case .ended: hovered = nil
                        }
                    }
                }
            }
        }.frame(height: 140)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("逐\(report.unit)发接发得分率").font(.headline)
                Spacer(minLength: 4)
                Picker("选手", selection: Binding(get: { side }, set: { chosen = $0 })) {
                    ForEach([MatchSide.left, .right], id: \.self) { player in
                        Text(players.name(player)).tag(player)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(maxWidth: 160)
            }
            HStack(spacing: 18) {
                Text("整场").foregroundStyle(.secondary)
                summary(true)
                summary(false)
            }
            plot
            HStack(spacing: 10) {
                if let row = rows.first(where: { $0.id == hovered }) {
                    Text("第\(row.id)\(report.unit)").bold()
                    detail(row, serve: true)
                    detail(row, serve: false)
                } else {
                    Text(play == nil ? "悬停查看每\(report.unit)得分和变化" : "悬停看明细 · 点击圆点回看对应回合")
                        .foregroundStyle(.secondary)
                }
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.72).frame(height: 18)
        }
        .font(.caption).padding(10)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct ServiceRateTable: View {
    let rows: [MatchAnalysis.ServiceRow]
    let players: AnalysisPlayers
    var report: MatchAnalysis? = nil
    var play: (([UUID]) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric private var sidebarLabelWidth: CGFloat = 46
    private var labelWidth: CGFloat { report == nil ? 96 : sidebarLabelWidth }

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                // A spanning Grid cell can widen the entire report in narrow sidebars.
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        Text("局数").frame(width: labelWidth, alignment: .leading)
                        players.tag(.left).frame(maxWidth: .infinity, alignment: .leading)
                        players.tag(.right).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 7) {
                        Color.clear.frame(width: labelWidth, height: 0)
                        ForEach(0..<2, id: \.self) { _ in
                            Text("发球").accessibilityLabel("发球得分率").frame(maxWidth: .infinity, alignment: .leading)
                            Text("接发").accessibilityLabel("接发得分率").frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.fontWeight(.semibold).foregroundStyle(.secondary)
                    Divider()
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: 7) {
                            Text("第\(row.id)\(players.board.unit)").fontWeight(.semibold)
                                .lineLimit(1).minimumScaleFactor(0.7).frame(width: labelWidth, alignment: .leading)
                            rateCell(row.left.serve, row: row.id, side: .left, serve: true)
                            rateCell(row.left.receive, row: row.id, side: .left, serve: false)
                            rateCell(row.right.serve, row: row.id, side: .right, serve: true)
                            rateCell(row.right.receive, row: row.id, side: .right, serve: false)
                        }
                    }
                }
                .monospacedDigit()
                .padding(9)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                if rows.contains(where: \.hasChanges) {
                    Text(MatchAnalysis.ServiceRow.changeLegend).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func rateCell(_ value: MatchAnalysis.ServiceResult, row: Int, side: MatchSide, serve: Bool) -> some View {
        Group {
            if let report, let play, value.rate.total > 0, report.games.indices.contains(row - 1) {
                let game = report.games[row - 1]
                Button {
                    play(report.serviceClips(game: game.id, side: side, serving: serve))
                } label: {
                    result(value, side: side).contentShape(Rectangle())
                }.buttonStyle(.plain).help("回看" + players.name(side) + (serve ? "发球轮" : "接发轮") + " · \(value.rate.total) 球")
            } else { result(value, side: side) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func result(_ result: MatchAnalysis.ServiceResult, side: MatchSide) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let percent = result.rate.percentage {
                Text("\(percent)%").bold().fixedSize()
                Text("\(result.rate.won)/\(result.rate.total)").foregroundStyle(.secondary)
                if let change = result.change, let arrow = result.arrowLabel {
                    Text(arrow)
                        .foregroundStyle(change > 0 ? increaseColor : decreaseColor)
                        .accessibilityLabel("较上局\(change > 0 ? "增加" : "减少") \(abs(change)) 个百分点")
                }
                AnalysisMeter(reading: .rate(result.rate), color: players.color(side), height: 4)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }

    private var increaseColor: Color {
        colorScheme == .dark ? Color(red: 0.62, green: 0.82, blue: 1) : Color(red: 0.12, green: 0.34, blue: 0.58)
    }

    private var decreaseColor: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.82, blue: 0.43) : Color(red: 0.52, green: 0.34, blue: 0.04)
    }
}

private struct PointColorLegend: View {
    let blue: Color
    let yellow: Color
    var font: Font = .caption.weight(.medium)

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Capsule().fill(blue).frame(width: 12, height: 6).accessibilityHidden(true)
                Text("得分").lineLimit(1)
            }
            HStack(spacing: 4) {
                Capsule().fill(yellow).frame(width: 12, height: 6).accessibilityHidden(true)
                Text("失分").lineLimit(1)
            }
        }
        .font(font)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ThirdBallCard: View {
    let data: MatchAnalysis.ThirdBallReport
    let records: MatchAnalysis.ThirdBallReport
    let name: String
    let unit: String
    let play: (([UUID]) -> Void)?
    let record: ((UUID, InitiativeReview.Landing?) -> Void)?
    @State private var queue: [UUID] = []
    @State private var cursor = 0
    @Environment(\.colorScheme) private var scheme

    private var blue: Color { scheme == .dark ? .cyan : Color(red: 0.11, green: 0.34, blue: 0.55) }
    private var gold: Color { scheme == .dark ? .yellow : Color(red: 0.63, green: 0.39, blue: 0.06) }
    private var target: Double { Double(MatchAnalysis.ThirdBallReport.target) }
    private var current: MatchAnalysis.ThirdBallSample? {
        guard queue.indices.contains(cursor) else { return nil }
        return records.samples.first { $0.id == queue[cursor] }
    }

    private func start(_ ids: [UUID]) {
        guard let first = ids.first else { return }
        queue = ids
        cursor = 0
        play?([first])
    }

    private func move(_ offset: Int) {
        let next = cursor + offset
        guard queue.indices.contains(next) else { queue = []; return }
        cursor = next
        play?([queue[next]])
    }

    private var gauge: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(blue.opacity(0.11)).frame(height: 10)
                    Capsule().fill(blue).frame(width: width * (data.percentage ?? 0) / 100, height: 10)
                    Capsule().fill(gold).frame(width: 3, height: 18).offset(x: width * target / 100 - 1.5)
                }
            }.frame(height: 18)
            HStack {
                Text("0%")
                Spacer()
                Text("100%")
            }.font(.caption2).foregroundStyle(.secondary)
                .overlay {
                    GeometryReader { proxy in
                        Text("目标 40%").font(.caption2.bold()).foregroundStyle(gold)
                            .position(x: proxy.size.width * target / 100, y: proxy.size.height / 2)
                    }
                }
        }
        .accessibilityHidden(true)
    }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(name) · 第三板进攻终结").font(.headline)
            Spacer(minLength: 4)
            Text("2027 目标 40%").font(.caption.bold()).foregroundStyle(gold).fixedSize()
        }
    }

    private var progress: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let percent = data.percentage {
                Text(String(format: "%.1f%%", percent)).font(.system(size: 26, weight: .bold)).foregroundStyle(blue)
                Text("终结成功率")
                Spacer(minLength: 3)
                Text(String(format: "失误 %.1f%%", 100 - percent)).font(.callout.bold()).foregroundStyle(gold)
            } else {
                Text("暂无第三板进攻终结记录").foregroundStyle(.secondary)
            }
        }.monospacedDigit()
    }

    private func position(_ hand: ReviewStroke.CourtPosition) -> some View {
        let row = data.at(hand)
        return Button { play?(row.missed) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    Text(hand == .forehand ? "正手位失误" : "反手位失误")
                    Spacer(minLength: 2)
                    if !row.missed.isEmpty && play != nil { Image(systemName: "play.fill").font(.caption2) }
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(row.percentage.map { String(format: "%.1f%%",100 - $0) } ?? "—")
                        .font(.headline.bold())
                    Text("\(row.missed.count)/\(row.attempts)").foregroundStyle(.secondary)
                }
                GeometryReader { g in
                    Capsule().fill(gold.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(gold).frame(width: g.size.width * CGFloat(row.missed.count) / CGFloat(max(1,row.attempts)))
                        }
                }.frame(height: 6)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(row.missed.isEmpty || play == nil)
        .help("连播\(hand.rawValue)第三板进攻失误")
    }

    @ViewBuilder private var guidance: some View {
        let fore = data.at(.forehand)
        let back = data.at(.backhand)
        if fore.attempts > 0 || back.attempts > 0 {
            HStack(spacing: 20) {
                position(.forehand)
                position(.backhand)
            }.padding(.vertical, 3)
            if let f = fore.percentage, let b = back.percentage, min(fore.attempts, back.attempts) >= 5, abs(f - b) >= 5 {
                Text(String(format: "%@失误率高 %.1f 个百分点，优先回看这侧。", f < b ? "正手位" : "反手位", abs(f - b)))
                    .fontWeight(.medium)
            }
        }
    }

    private func replay(_ label: String, ids: [UUID]) -> some View {
        Button { start(ids) } label: {
            Text("\(label) \(ids.count)").fontWeight(.medium)
        }
        .buttonStyle(.link).disabled(ids.isEmpty || play == nil)
    }

    private func editor(_ sample: MatchAnalysis.ThirdBallSample) -> some View {
        VStack(spacing: 7) {
            HStack {
                Text("第\(sample.game)\(unit) · 第\(sample.number)球").bold()
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.left") }.disabled(cursor == 0)
                Button("重播") { move(0) }
                Button { move(1) } label: { Image(systemName: "chevron.right") }.disabled(cursor + 1 >= queue.count)
                Button("结束") { queue = [] }
            }
            HStack(spacing: 4) {
                ForEach(InitiativeReview.Landing.allCases, id: \.self) { item in
                    Button {
                        record?(sample.id, item)
                        move(1)
                    } label: {
                        Text(item.rawValue).frame(maxWidth: .infinity)
                    }
                    .foregroundStyle(sample.outcome == item ? blue : Color.primary)
                }
            }.disabled(record == nil)
            if sample.hasOverride {
                Button("清除本球上台标记") { record?(sample.id, nil) }.buttonStyle(.link)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var gameChart: some View {
        let groups = Dictionary(grouping: data.samples, by: \.game)
        let games = groups.keys.sorted().filter { (groups[$0] ?? []).contains { $0.outcome == .landed || $0.outcome == .missed } }
        if games.count > 1 {
            DisclosureGroup("逐\(unit)终结成功率") {
                ForEach(games, id: \.self) { game in
                    let row = MatchAnalysis.ThirdBallReport(samples: groups[game] ?? [])
                    HStack(spacing: 8) {
                        Text("第\(game)\(unit)").frame(width: 48, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(blue.opacity(0.1))
                                Capsule().fill(blue).frame(width: g.size.width * (row.percentage ?? 0) / 100)
                                Rectangle().fill(gold).frame(width: 2).offset(x: g.size.width * target / 100 - 1)
                            }
                        }.frame(height: 7)
                        Text("\(row.landed.count)/\(row.attempts)").frame(width: 46, alignment: .trailing)
                        Text(String(format: "%.0f%%", row.percentage ?? 0)).frame(width: 38, alignment: .trailing)
                    }.monospacedDigit()
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headline
            progress
            if data.attempts > 0 {
                gauge
                HStack {
                    Button("进攻得分 \(data.landed.count) 球") { play?(data.landed) }
                        .disabled(play == nil || data.landed.isEmpty)
                    Spacer()
                    Text("共终结 \(data.attempts) 球").foregroundStyle(.secondary)
                    Spacer()
                    Button("进攻失误 \(data.missed.count) 球") { play?(data.missed) }
                        .disabled(play == nil || data.missed.isEmpty)
                }.buttonStyle(.link).monospacedDigit()
                guidance
                gameChart
            }
            Text("第三板进攻得分 ÷（进攻得分 ＋ 进攻失误）。搓球、后续相持和单独的上台标记不计入。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let sample = current {
                editor(sample)
            } else if play != nil && record != nil && !records.samples.isEmpty {
                DisclosureGroup("单独核对上台记录") {
                    HStack {
                        replay("上台", ids: records.landed)
                        replay("失误", ids: records.missed)
                        replay("其他", ids: records.samples.filter { $0.outcome == .didNotAttack || $0.outcome == .unclear }.map(\.id))
                        Spacer()
                        Button("补记相持") { start(records.queue) }.disabled(records.queue.isEmpty).controlSize(.small)
                    }
                }
            }
        }
        .font(.caption)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(blue.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MatchAnalysisPane: View {
    let board: Scoreboard
    let rallies: [Rally]
    let games: [GameMark]
    let canPlay: Bool
    let play: ([UUID]) -> Void
    let compare: (Set<UUID>) -> Void
    let saveGroup: (String, [UUID]) -> Void
    let exportGame: (Double, Bool) -> Void
    var setApproval: ((Set<Double>, Bool) -> Void)? = nil
    var approvalEnabled = true
    var recordLanding: ((UUID, MatchSide, InitiativeReview.Landing?) -> Void)? = nil
    @AppStorage("shareStudioLogo") private var studioLogo = true
    @State private var game: Double?
    @State private var footage: AnalysisFootage?

    @ViewBuilder private func resultActions(_ result: MatchAnalysis.ResultSummary) -> some View {
        let eligible = result.games.filter { $0.approval != nil && !$0.approved }
        let count = eligible.reduce(0) { $0 + ($1.approval?.candidates.count ?? 0) }
        let approved = result.games.filter(\.approved)
        let targets = eligible.isEmpty ? approved : eligible
        if let setApproval, !targets.isEmpty {
            let ids = Set<Double>(targets.compactMap { games.indices.contains($0.id - 1) ? games[$0.id - 1].id : nil })
            if eligible.isEmpty {
                HStack {
                    Label(result.scoped ? "已按实际比分确认" : "已按实际比分确认 \(approved.count) 局",
                          systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    Spacer()
                    Button(result.scoped ? "撤销本局确认" : "撤销这 \(approved.count) 局确认") { setApproval(ids, false) }
                        .buttonStyle(.link)
                }.font(.caption)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Button { setApproval(ids, true) } label: {
                        Label(result.scoped ? "按现有比分确认本局" : "按现有比分确认 \(eligible.count) 局",
                              systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(Color(red: 0.09, green: 0.22, blue: 0.36))
                    Text(count > 0 ? "保留实际比分，\(count) 个未确认候选片段不计分。" : "未到 11 分也能确认，逐球记分保持不变。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        let report = MatchAnalysis(board: board, rallies: rallies, games: games, game: game)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("比赛分析").font(.headline)
                    Spacer()
                    Picker("范围", selection: $game) {
                        Text("整场").tag(nil as Double?)
                        ForEach(Array(games.enumerated()), id: \.element.id) { index, mark in
                            Text("第 \(index + 1) \(board.unit)").tag(Optional(mark.id))
                        }
                    }.labelsHidden().fixedSize()
                    Menu {
                        if let game {
                            Button("本" + board.unit + "回合视频…") { exportGame(game, false) }.disabled(!canPlay)
                            Button("本" + board.unit + "视频＋分析片尾…") { exportGame(game, true) }
                                .disabled(!canPlay || !report.hasScores)
                            Toggle("视频显示 88studio", isOn: $studioLogo)
                            Divider()
                        }
                        Button("分享长图 PNG…") { saveReport(report, format: .png) }.disabled(!report.hasScores)
                        Button("长图 PDF…") { saveReport(report, format: .pdf) }.disabled(!report.hasScores)
                        Button("HTML 网页…") { saveReport(report, format: .html) }.disabled(!report.hasScores)
                    } label: { Label("导出", systemImage: "square.and.arrow.up") }
                        .controlSize(.small).fixedSize().disabled(!report.hasScores && game == nil)
                        .help("导出当前范围的图表报告")
                }
                resultActions(report.result).disabled(!approvalEnabled)
                if let side = [MatchSide.left, .right].first(where: { ["小八", "小8"].contains(report.result.name($0, board: board)) }),
                   report.points > 0 {
                    let records = report.thirdBall[side] ?? .init()
                    ThirdBallCard(data: records.finishes, records: records, name: report.result.name(side, board: board),
                                  unit: board.unit, play: canPlay ? play : nil,
                                  record: { id, result in recordLanding?(id, side, result) })
                        .id(game).disabled(!approvalEnabled || recordLanding == nil)
                }
                MatchAnalysisContent(report: report, board: board, openFootage: { footage = $0 },
                                     playClips: canPlay ? play : nil, chooseGame: { number in
                    if games.indices.contains(number - 1) { game = games[number - 1].id }
                })
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .popover(item: $footage) { item in
            VStack(alignment: .leading, spacing: 9) {
                Text(item.title).font(.headline)
                Button {
                    footage = nil
                    play(item.rallies)
                } label: {
                    Label("回看 \(item.rallies.count) 球", systemImage: "play.fill").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent).disabled(!canPlay)
                let examples = item.comparison.isEmpty ? Array(item.rallies.prefix(4)) :
                    Array(item.rallies.prefix(2)) + item.comparison
                Button {
                    footage = nil
                    compare(Set(examples))
                } label: {
                    Label(item.comparison.isEmpty ? "打开多球对比" : "和接发轮赢球对比", systemImage: "rectangle.split.2x1")
                }
                .disabled(examples.count < 2)
                if !item.comparison.isEmpty {
                    Text("有发接发记录时，优先匹配旋转、长短和落点。").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    let scope = game.flatMap(report.gameNumber(for:)).map { "第\($0)\(board.unit)" } ?? "整场"
                    footage = nil
                    saveGroup(scope + " · " + item.title, item.rallies + item.comparison)
                } label: {
                    Label("存到发球库", systemImage: "bookmark")
                }
            }
            .controlSize(.small).padding(12).frame(width: 245, alignment: .leading)
        }
        .onChange(of: games.map(\.id)) { _, ids in
            if let game, !ids.contains(game) { self.game = nil }
        }
    }

    private func saveReport(_ report: MatchAnalysis, format: UTType) {
        let scope = game.flatMap(report.gameNumber(for:)).map { "第\($0)\(board.unit)" } ?? "整场"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format]
        panel.canCreateDirectories = true
        let matchup = [MatchSide.left, .right].map { report.result.name($0, board: board) }
            .joined(separator: "对").replacingOccurrences(of: " / ", with: "、")
        let filename = "\(matchup)-\(scope)复盘.\(format.preferredFilenameExtension ?? "html")"
        panel.begin(suggesting: filename) { result in
            guard result == .OK, let url = panel.url else { return }
            if format != .html {
                do {
                    try report.shareGraphic(board: board, scope: scope, pdf: format == .pdf, to: url)
                    NSWorkspace.shared.open(url)
                } catch { NSApp.presentError(error) }
                return
            }
            do {
                try report.document(board: board, scope: scope).write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.open(url)
            } catch { NSApp.presentError(error) }
        }
    }

}

private struct AnalysisMeter: View {
    let reading: MatchAnalysis.Comparison.Reading
    let color: AnalysisPlayerColor
    var height: CGFloat = 6
    var secondColor: AnalysisPlayerColor? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = scheme == .dark ? color.plotOnDark : color.ink
        GeometryReader { geometry in
            HStack(spacing: 0) {
                Rectangle().fill(tint)
                    .frame(width: geometry.size.width * reading.solid)
                if reading.outline > 0 {
                    let width = geometry.size.width * reading.outline
                    if let secondColor {
                        Rectangle().fill(scheme == .dark ? secondColor.plotOnDark : secondColor.ink)
                            .frame(width: width)
                    } else {
                        Rectangle().strokeBorder(tint, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .frame(width: width)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.primary.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

private struct MatchChases: View {
    let report: MatchAnalysis
    let players: AnalysisPlayers

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach([MatchSide.left, .right], id: \.self) { side in
                VStack(alignment: .leading, spacing: 7) {
                    players.tag(side)
                    if let summary = report.chaseSummary(for: side) {
                        Text("追回 \(summary.chase.recovered) 分").font(.title3.bold()).monospacedDigit()
                        HStack(spacing: 4) {
                            players.score(summary.chase.before.left, summary.chase.before.right)
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                            players.score(summary.chase.after.left, summary.chase.after.right)
                        }
                        Text(summary.round + " · " + summary.result).foregroundStyle(.secondary)
                    } else {
                        Text("暂无追分记录").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(8)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
}

private struct MatchComparison: View {
    let rows: [MatchAnalysis.Comparison]
    var report: MatchAnalysis? = nil
    var play: (([UUID]) -> Void)? = nil
    let players: AnalysisPlayers

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 9) {
            GridRow {
                Color.clear.frame(width: 0, height: 0).gridCellUnsizedAxes([.horizontal, .vertical])
                players.tag(.left)
                players.tag(.right)
            }
            ForEach(rows, id: \.label) { row in
                GridRow(alignment: .center) {
                    Text(row.label).fontWeight(.medium).fixedSize()
                    cell(row, side: .left)
                    cell(row, side: .right)
                }
            }
        }
        .monospacedDigit()
        .padding(10)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private func cell(_ row: MatchAnalysis.Comparison, side: MatchSide) -> some View {
        let reading = side == .left ? row.left : row.right
        if let report, let play, reading.available {
            if case .position(let place, _) = row.metric {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        ForEach([true, false], id: \.self) { won in
                            let ids = report.clips(for: .position(place, won), side: side)
                            Button { play(ids) } label: {
                                HStack(spacing: 2) {
                                    Text((won ? "得 " : "失 ") + String(ids.count)).bold()
                                    if !ids.isEmpty { Image(systemName: "play.fill").imageScale(.small) }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(ids.isEmpty)
                            .help("回看" + row.label + (won ? "得分" : "失分"))
                        }
                    }
                    AnalysisMeter(reading: reading, color: players.color(side))
                }
            } else {
                let ids = report.clips(for: row.metric, side: side)
                if ids.isEmpty { readingView(reading, side: side) }
                else {
                    Button { play(ids) } label: {
                        HStack(spacing: 3) {
                            readingView(reading, side: side)
                            Image(systemName: "play.fill").imageScale(.small).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("回看" + row.label + " · \(ids.count) 球")
                }
            }
        } else { readingView(reading, side: side) }
    }

    private func readingView(_ reading: MatchAnalysis.Comparison.Reading, side: MatchSide) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if reading.available {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reading.text).font(reading.detail == nil ? .caption.bold() : .callout.bold())
                        .foregroundStyle(reading.detail == nil ? Color.primary : players.color(side).ink).fixedSize()
                    if let detail = reading.detail {
                        Text(detail).font(.caption2).foregroundStyle(.secondary).fixedSize()
                    }
                }
                AnalysisMeter(reading: reading, color: players.color(side), height: reading.detail == nil ? 6 : 9)
            } else {
                Text(reading.text).foregroundStyle(.secondary).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct MatchCoaching: View {
    let notes: MatchAnalysis.Coaching
    var video = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if video {
                HStack(alignment: .top, spacing: 10) {
                    finding(notes.strength, won: true)
                    finding(notes.priority, won: false)
                }
            } else {
                finding(notes.strength, won: true)
                finding(notes.priority, won: false)
            }
            VStack(alignment: .leading, spacing: 5) {
                Label("下次练", systemImage: "target").fontWeight(.bold)
                Text(notes.exercise)
                if let target = notes.target {
                    Text(target).fontWeight(.semibold).padding(.top, 2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func finding(_ finding: MatchAnalysis.Coaching.Finding?, won: Bool) -> some View {
        let color: AnalysisPlayerColor = won ? .blue : .gold
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(won ? "可复用" : "优先改").fontWeight(.bold)
                Spacer(minLength: 4)
                if let finding {
                    Text("\(won ? "得" : "失") \(finding.count) 分")
                        .fontWeight(.bold).monospacedDigit()
                        .foregroundStyle(color.ink)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(color.fill, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            if let finding {
                Text(finding.title).fontWeight(.semibold)
                if !finding.positions.isEmpty {
                    Text(finding.positions.joined(separator: " · "))
                        .fontWeight(.medium).monospacedDigit()
                }
                Text(finding.takeaway).foregroundStyle(.secondary)
            } else {
                Text(won ? "尚缺得分原因" : "尚缺失分原因").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct MatchAnalysisContent: View {
    let report: MatchAnalysis
    let board: Scoreboard
    var forExport = false
    var openFootage: ((AnalysisFootage) -> Void)? = nil
    var playClips: (([UUID]) -> Void)? = nil
    var chooseGame: ((Int) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    private let navy = Color(red: 0.08, green: 0.18, blue: 0.28)
    private let ochre = Color(red: 0.82, green: 0.58, blue: 0.12)
    private var players: AnalysisPlayers { AnalysisPlayers(board: board, result: report.result) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                if let chooseGame, !report.result.scoped && report.result.games.count > 1 {
                    MatchResultOverview(players: players, chooseGame: chooseGame)
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(report.result.title(board: board)).font(.headline)
                        Text((forExport ? nil : report.result.games.first?.reviewDetail) ?? report.result.status(board: board)).fontWeight(.bold)
                        ResultTable(result: report.result, games: report.result.games, players: players).font(.caption)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(navy.opacity(chooseGame != nil && !report.result.scoped && report.result.games.count > 1 ? 0 : 0.045), in: RoundedRectangle(cornerRadius: 8))
            if report.points > 0 {
                Text("追分走势").font(.headline)
                MatchChases(report: report, players: players).font(.caption)
                MatchFlowSection(report: report, players: players, printDetails: forExport)
                if !forExport && report.scoredGames.count > 1 {
                    DisclosureGroup("逐\(board.unit)比分走势 · \(report.scoredGames.count) \(board.unit)") { scoreTrends }
                } else {
                    scoreTrends
                }
                Divider()
                HStack {
                    Text("双方对比").font(.headline)
                    if playClips != nil {
                        Text("点数据连播 · 正反手可分得失").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("已确认 \(report.points) 分 · 待判 \(report.pending) 球")
                    .font(.caption).foregroundStyle(.secondary)
                MatchComparison(rows: report.comparison, report: report, play: playClips, players: players).font(.caption)
                if !report.positionComparison.isEmpty {
                    Text("正反手位").font(.subheadline.bold())
                    MatchComparison(rows: report.positionComparison, report: report, play: playClips, players: players).font(.caption)
                    Text("实色为得分，虚线为失分。只统计已标位置的球。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !report.result.scoped && !report.serviceRows.isEmpty {
                    if forExport {
                        Text("逐\(board.unit)发接发得分率").font(.headline)
                        ServiceRateTable(rows: report.serviceRows, players: players, report: report).font(.caption)
                    } else {
                        ServiceRateChart(rows: report.serviceRows, players: players, report: report, play: playClips)
                    }
                }
                Divider()
                openingAnalysis
                Divider()
                Text("个人复盘").font(.headline)
                ForEach([MatchSide.left, .right], id: \.self) { side in
                    playerAnalysis(side)
                    stageComparison(side)
                    Divider()
                }
                receivePopupAnalysis
            } else {
                Text("在「回合」里确认得分方后，这里会自动生成分析。")
            }
        }
        .font(.callout)
    }

    private var scoreTrends: some View {
        ForEach(report.scoredGames, id: \.id) { game in
            trend(game.sequence, title: "第 \(game.number) \(board.unit)", game: game.id, scale: report.trendScale)
        }
    }

    @ViewBuilder private var openingAnalysis: some View {
        Text("前三板与主动权").font(.headline)
        MatchComparison(rows: report.openingComparison, report: report, play: playClips, players: players).font(.caption)
        Text("以上三项来自已标注的终结拍次。").font(.caption2).foregroundStyle(.secondary)
        ForEach([MatchSide.left, .right], id: \.self) { side in
            if let summary = report.serviceOpeningSummary(for: side) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    players.tag(side)
                    Text(summary).fixedSize(horizontal: false, vertical: true)
                }.font(.caption)
            }
        }
        if report.initiativeComparison.isEmpty {
            Text("回看发球轮，在「主动权」标记谁先上手、第三板有没有机会。")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("已标主动权或第三板 \(report.initiativeMarked)/\(report.points) 球")
                .font(.caption).foregroundStyle(.secondary)
            MatchComparison(rows: report.initiativeComparison, report: report, play: playClips, players: players).font(.caption)
            Text("第三板出手率只统计已标为有机会的球。").font(.caption2).foregroundStyle(.secondary)
        }
        if let openFootage {
            ForEach([MatchSide.left, .right], id: \.self) { side in
                let footage = report.servingFootage(for: side, title: players.name(side) + " · 回看发球轮")
                if !footage.rallies.isEmpty {
                    Button { openFootage(footage) } label: {
                        Label(players.name(side) + "发球轮 · \(footage.rallies.count) 球", systemImage: "play.circle")
                    }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    @ViewBuilder private var receivePopupAnalysis: some View {
        let sides = [MatchSide.left, .right].filter { report.receivePopupSummary(for: $0) != nil }
        if !sides.isEmpty {
            Text("接发冒高被抢攻").font(.headline)
            ForEach(sides, id: \.self) { side in
                if let summary = report.receivePopupSummary(for: side) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            players.tag(side.opposite)
                            Text("发球 →")
                            players.tag(side)
                            Text("接发")
                            Spacer(minLength: 2)
                            footageCount("\(summary.count) 球", item: report.footage(for: side, won: false,
                                technique: .init(stage: .receive, scene: ReviewStroke.receivePopup),
                                title: players.name(side) + " · 接发冒高被抢攻"))
                        }.font(.caption)
                        Text("已补发接发细节 \(summary.annotated)/\(summary.count) 球")
                            .font(.caption2).foregroundStyle(.secondary)
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                            ForEach(summary.rows, id: \.label) { row in
                                GridRow {
                                    Text(row.label).foregroundStyle(.secondary).fixedSize()
                                    Text(row.values).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .font(.caption)
                        Divider()
                        Text(summary.drill).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(navy.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
    }

    @ViewBuilder private func playerAnalysis(_ side: MatchSide) -> some View {
        let notes = report.coaching(for: side)
        players.tag(side).font(.headline)
        MatchCoaching(notes: notes).font(.caption)
        Text("得失分树").font(.subheadline.bold())
        TechniqueTree(report: report, side: side, players: players, showAll: forExport, open: openFootage)
            .font(.caption)
    }

    @ViewBuilder private func stageComparison(_ side: MatchSide) -> some View {
        let rounds = report.stageGames(side)
        if rounds.contains(where: \.hasLabels) {
            Text(report.result.scoped ? "本\(board.unit)拍次分布" : "逐局拍次对比").bold()
            let show: ((MatchAnalysis.StageGame, ReviewStroke, Bool) -> Void)? = openFootage.map { open in
                { game, stage, won in
                    open(report.footage(for: side, won: won, stage: stage, game: game.id,
                        title: "第\(game.number)局 · " + players.name(side) + " · " + stage.rawValue + (won ? "得分" : "失分")))
                }
            }
            StageComparison(games: rounds, blue: scheme == .dark ? AnalysisPlayerColor.blue.plotOnDark : navy,
                            yellow: scheme == .dark ? AnalysisPlayerColor.gold.plotOnDark : ochre, cellWidth: forExport ? 64 : 47,
                            barHeight: forExport ? 6 : 5, open: show)
                .font(.caption)
            if rounds.count >= 2, let change = MatchAnalysis.stageChange(rounds[rounds.count - 2], rounds[rounds.count - 1]) {
                Text(change).font(.caption.bold())
            }
        }
    }

    private func trend(_ sequence: [MatchSide], title: String, game: Double, scale: Int) -> some View {
        var left = [0], right = [0]
        for winner in sequence {
            left.append((left.last ?? 0) + (winner == .left ? 1 : 0))
            right.append((right.last ?? 0) + (winner == .right ? 1 : 0))
        }
        let leftColor = players.color(.left), rightColor = players.color(.right)
        let leftPlot = scheme == .dark ? leftColor.plotOnDark : leftColor.ink
        let rightPlot = scheme == .dark ? rightColor.plotOnDark : rightColor.ink
        let leftScore = left.last ?? 0, rightScore = right.last ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).fontWeight(.semibold).fixedSize()
                Spacer(minLength: 1)
                players.tag(.left, value: "\(leftScore)")
                players.tag(.right, value: "\(rightScore)")
                if let openFootage {
                    Button {
                        openFootage(report.gameFootage(game, title: title + " · 已确认回合"))
                    } label: { Image(systemName: "play.circle") }
                    .buttonStyle(.link).accessibilityLabel("回看" + title)
                }
            }.font(.caption)
            Chart {
                ForEach(left.indices, id: \.self) { i in
                    LineMark(x: .value("已确认回合", i), y: .value("得分", left[i]), series: .value("选手", 0))
                        .foregroundStyle(leftPlot).lineStyle(leftColor.stroke).interpolationMethod(.stepEnd)
                    LineMark(x: .value("已确认回合", i), y: .value("得分", right[i]), series: .value("选手", 1))
                        .foregroundStyle(rightPlot).lineStyle(rightColor.stroke).interpolationMethod(.stepEnd)
                }
                if leftScore != rightScore {
                    PointMark(x: .value("已确认回合", sequence.count), y: .value("得分", leftScore))
                        .symbol { Text(leftColor.marker).font(.system(size: 8)).foregroundStyle(leftPlot) }
                    PointMark(x: .value("已确认回合", sequence.count), y: .value("得分", rightScore))
                        .symbol { Text(rightColor.marker).font(.system(size: 8)).foregroundStyle(rightPlot) }
                }
            }.chartYScale(domain: 0...scale).frame(height: forExport ? 140 : 100)
                .chartOverlay { proxy in
                    if let playClips {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).help("点走势回看对应的一球")
                                .onTapGesture { location in
                                    guard let frame = proxy.plotFrame, geo[frame].contains(location),
                                          let x: Double = proxy.value(atX: location.x - geo[frame].minX) else { return }
                                    let ids = report.gameFootage(game, title: title).rallies
                                    let index = Int(x.rounded()) - 1
                                    if ids.indices.contains(index) { playClips([ids[index]]) }
                                }
                        }
                    }
                }
        }
    }

    @ViewBuilder private func footageCount(_ title: String, item: AnalysisFootage) -> some View {
        if let openFootage, !item.rallies.isEmpty {
            Button { openFootage(item) } label: {
                Label(title, systemImage: "play.circle").monospacedDigit().fixedSize()
            }.buttonStyle(.link).help("回看" + item.title)
        } else {
            Text(title).monospacedDigit().fixedSize()
        }
    }

}

@MainActor
private enum ReportBrand {
    static let title = "88 复盘台"
    static let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }

    static let htmlLogo: String = {
        let size = NSRect(x: 0, y: 0, width: 64, height: 64)
        guard let image = icon?.bestRepresentation(for: size, context: nil, hints: nil) as? NSBitmapImageRep,
              let png = image.representation(using: .png, properties: [:]) else { return "" }
        return "<img class='report-logo' src='data:image/png;base64,\(png.base64EncodedString())' alt='' width='28' height='28'>"
    }()

    static func heading(iconSize: CGFloat) -> some View {
        HStack(spacing: 7) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
            }
            Text(title).bold()
        }
    }
}

extension MatchAnalysis {
    @MainActor func document(board: Scoreboard, scope: String) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let names = [MatchSide.left, .right].map { escape(result.name($0, board: board)) }
        let sides: [MatchSide] = [.left, .right]
        let stats = sides.map { players[$0] ?? Player() }
        let palette = AnalysisPlayers(board: board, result: result)
        func playerTag(_ side: MatchSide, points: Int? = nil) -> String {
            let color = palette.color(side)
            let value = points.map { " <b>\($0)</b>" } ?? ""
            return "<span class='player-chip \(color.rawValue)'><span aria-hidden='true'>\(color.marker)</span> \(escape(palette.name(side)))\(value)</span>"
        }
        func scorePair(_ left: Int, _ right: Int) -> String {
            let values = [left, right]
            return zip(sides, values).map { side, value in
                "<span class='player-chip \(palette.color(side).rawValue)' aria-label='\(escape(palette.name(side)).replacingOccurrences(of: "'", with: "&#39;")) \(value) 分'>\(value)</span>"
            }.joined(separator: " ")
        }
        func score(_ rate: Rate) -> String {
            guard let pct = rate.percentage else { return "—" }
            return scorePair(rate.won, rate.total - rate.won) +
                "<i class='analysis-meter' aria-hidden='true'><em class='\(palette.color(.left).rawValue)' style='width:\(pct)%'></em><em class='\(palette.color(.right).rawValue)' style='width:\(100 - pct)%'></em></i>"
        }
        let gameHeaders = result.games.map {
            let matchup = result.scoped ? "" : $0.matchup.map { "<br><small>\(escape($0))</small>" } ?? ""
            return "<th scope='col'>\(result.columnTitle($0, board: board))\(matchup)</th>"
        }.joined()
        let showsWins = result.showsWins(board: board)
        let results = sides.map { side in
            func count(_ score: GamePoints?) -> String {
                let count = side == .left ? score?.left : score?.right
                return "<td><span class='player-chip \(palette.color(side).rawValue)'>\(count.map(String.init) ?? "—")</span></td>"
            }
            let cells = result.games.map { count($0.score) }.joined()
            let wins = showsWins ? count(result.wins) : ""
            let total = result.scoped ? "" : count(result.totalPoints)
            return "<tr><th scope='row'>\(playerTag(side))</th>\(cells)\(total)\(wins)</tr>"
        }.joined()
        let winsHeader = showsWins ? "<th scope='col'>\(board.kind == .team ? "胜场" : "大比分")</th>" : ""
        let totalHeader = result.scoped ? "" : "<th scope='col'>\(result.cumulative ? "累计总分" : "总得分")</th>"
        let scoreNotes = escape(result.notes(for: result.games, board: board))
        let resultHeader = """
        <div class="hero"><div class="report-brand">\(ReportBrand.htmlLogo)<small>\(ReportBrand.title)　／　\(escape(scope))技术报告</small></div><h1>\(result.title(board: board))</h1><b>\(escape(result.status(board: board)))</b></div>
        <article class="results"><div class="table-scroller"><table><thead><tr><th scope='col'>\(result.participantTitle(board: board))</th>\(gameHeaders)\(totalHeader)\(winsHeader)</tr></thead><tbody>\(results)</tbody></table></div><small>\(scoreNotes)</small></article>
        """
        if points == 0 {
            return reportPage(title: names.joined(separator: " 对 "), body: resultHeader, scope: escape(scope))
        }
        let receiveStudy = sides.enumerated().compactMap { index, side -> String? in
            guard let study = receivePopupSummary(for: side) else { return nil }
            let rows = study.rows.map { "<tr><th scope='row'>\(escape($0.label))</th><td>\(escape($0.values))</td></tr>" }.joined()
            return "<article><h3>\(playerTag(sides[1 - index])) 发球 → \(playerTag(side)) 接发</h3><p>\(study.count) 球 · 已补细节 \(study.annotated) 球</p><table><tbody>\(rows)</tbody></table><p>\(escape(study.drill))</p></article>"
        }.joined()
        var trends = ""
        for game in scoredGames {
            let sequence = game.sequence
            let left = sequence.filter { $0 == .left }.count
            let right = sequence.count - left
            let peak = trendScale
            var paths = ["M24 110", "M24 110"], scores = [0, 0]
            for (j, winner) in sequence.enumerated() {
                scores[winner == .left ? 0 : 1] += 1
                for k in 0..<2 { paths[k] += "H\(24 + 550 * (j + 1) / sequence.count)V\(110 - 92 * scores[k] / peak)" }
            }
            trends += """
            <article><header><h3>第 \(game.number) \(unit)</h3><div>\(playerTag(.left, points: left)) \(playerTag(.right, points: right))</div></header><svg viewBox="0 0 600 137" role="img" aria-label="已确认回合累计得分走势"><path d="M24 18H574 M24 110H574" stroke="#dae3e9"/><text x="0" y="23">\(peak)</text><text x="9" y="114">0</text><text x="24" y="133">开局</text><text x="574" y="133" text-anchor="end">第 \(sequence.count) 球</text><path class="trace \(palette.color(.left).rawValue)" d="\(paths[0])"/><path class="trace \(palette.color(.right).rawValue)" d="\(paths[1])"/></svg></article>
            """
        }
        let tableRows = flowRows.map { row in
            let scores = Phase.allCases.map { "<td>\(score(row.flow.phases[$0] ?? .init()))</td>" }.joined()
            let run: String
            if let longest = row.flow.longest, longest.count >= 2 {
                run = "\(playerTag(longest.player)) 连得 \(longest.count) 分<br>\(longest.before.left):\(longest.before.right) → \(longest.after.left):\(longest.after.right)"
            } else { run = "—" }
            let points = Self.gamePointEvents(row.flow, race: result.cumulative).map { "\(playerTag($0.side)) \($0.detail)" }.joined(separator: "<br>")
            return "<tr><th scope='row'>第 \(row.id) \(unit)</th>\(scores)<td>\(score(row.flow.close))</td><td>\(run)</td><td>\(points.isEmpty ? "—" : points)</td></tr>"
        }.joined()
        let phaseDetails = self.phaseDetails(target: board.format.pointTarget)
        let pointLabel = result.cumulative ? "赛点结果" : "局点结果"
        let flowTable = "<article style='overflow-x:auto'><table style='width:100%;text-align:left;border-spacing:12px 8px'><thead><tr><th>比赛\(unit)</th><th>开局<br><small>\(phaseDetails[0])</small></th><th>中段<br><small>\(phaseDetails[1])</small></th><th>收尾<br><small>\(phaseDetails[2])</small></th><th>胶着分<br><small>分差≤2</small></th><th>最长连得</th><th>\(pointLabel)</th></tr></thead><tbody>\(tableRows)</tbody></table></article>"
        func row(_ name: String, _ value: Int, _ maxValue: Int, _ label: String, gold: Bool) -> String {
            "<div class='row'><span>\(name)</span><i><em class='\(gold ? "gold" : "")' style='width:\(100 * value / max(1,maxValue))%'></em></i><strong>\(label)</strong></div>"
        }
        func meter(_ reading: Comparison.Reading, side: MatchSide) -> String {
            guard reading.available else { return "" }
            let filled = Int((reading.solid * 100).rounded())
            let outline = Int((reading.outline * 100).rounded())
            let loss = outline > 0 ? "<em class='outlined' style='width:\(outline)%'></em>" : ""
            return "<i class='analysis-meter \(palette.color(side).rawValue)' aria-hidden='true'><em style='width:\(filled)%'></em>\(loss)</i>"
        }
        func rateTable(_ rows: [ServiceRow]) -> String {
            guard !rows.isEmpty else { return "" }
            func cell(_ result: ServiceResult, side: MatchSide) -> String {
                guard let percent = result.rate.percentage else { return "<td>—</td>" }
                let arrow = result.arrowLabel.map { " <small>\($0)</small>" } ?? ""
                return "<td><b>\(percent)%</b>\(arrow)<br><small>\(result.rate.won)/\(result.rate.total)</small>\(meter(.rate(result.rate), side: side))</td>"
            }
            let entries = rows.map { "<tr><th scope='row'>第\($0.id)\(unit)</th>\(cell($0.left.serve, side: .left))\(cell($0.left.receive, side: .left))\(cell($0.right.serve, side: .right))\(cell($0.right.receive, side: .right))</tr>" }.joined()
            let legend = rows.contains(where: \.hasChanges) ? "<small>\(ServiceRow.changeLegend)</small>" : ""
            return """
            <article><h3>逐\(unit)发接发得分率</h3><div class="table-scroller"><table class="service-rates">
            <thead><tr><th rowspan="2" scope="col">局数</th><th colspan="2" scope="colgroup">\(playerTag(.left))</th><th colspan="2" scope="colgroup">\(playerTag(.right))</th></tr>
            <tr><th scope="col">发球</th><th scope="col">接发</th><th scope="col">发球</th><th scope="col">接发</th></tr></thead>
            <tbody>\(entries)</tbody></table></div>\(legend)</article>
            """
        }
        func stageChart(_ rounds: [StageGame]) -> String {
            guard rounds.contains(where: \.hasLabels) else { return "" }
            let scale = Self.stageScale(rounds)
            let active = ReviewStroke.allCases.filter { stage in rounds.contains { let tally = $0.tally(stage); return tally.won + tally.lost > 0 } }
            var tables = ""
            for start in stride(from: 0, to: rounds.count, by: 4) {
                let games = Array(rounds.dropFirst(start).prefix(4))
                let headings = games.map { "<th scope='col'>第\($0.number)\(unit)</th>" }.joined()
                let rows = active.map { stage in
                    let cells = games.map { game -> String in
                        guard game.hasLabels else { return "<td aria-label='未标拍次'>—</td>" }
                        let count = game.tally(stage)
                        return """
                        <td aria-label="得\(count.won)分，失\(count.lost)分">
                          <div class="stage-split" aria-hidden="true">
                            <span>\(count.won)<i><em style="width:\(100 * count.won / scale)%"></em></i></span>
                            <span>\(count.lost)<i><em style="width:\(100 * count.lost / scale)%"></em></i></span>
                          </div>
                        </td>
                        """
                    }.joined()
                    return "<tr><th scope='row'>\(escape(stage.rawValue))</th>\(cells)</tr>"
                }.joined()
                tables += "<table class='stage-chart'><thead><tr><th>结束拍次</th>\(headings)</tr></thead><tbody>\(rows)</tbody></table>"
            }
            let emptyLegend = rounds.contains(where: { !$0.hasLabels }) ? "<small>— 表示该局未标拍次</small>" : ""
            let title = result.scoped ? "本\(unit)拍次分布" : "逐局拍次对比"
            return "<h3>\(title)</h3><small class='point-colors'><span>得分</span><span>失分</span></small>\(tables)\(emptyLegend)"
        }
        let chaseRows = sides.map { side in
            guard let summary = chaseSummary(for: side) else {
                return "<article>\(playerTag(side))<div><small>暂无追分记录</small></div></article>"
            }
            let chase = summary.chase
            return "<article>\(playerTag(side))<h3>追回 \(chase.recovered) 分</h3><div>\(scorePair(chase.before.left, chase.before.right)) → \(scorePair(chase.after.left, chase.after.right))</div><small>\(summary.round) · \(summary.result)</small></article>"
        }.joined()
        func comparisonChart(_ rows: [Comparison]) -> String {
            func value(_ reading: Comparison.Reading, side: MatchSide) -> String {
                guard reading.available else { return "<span><small>\(escape(reading.text))</small></span>" }
                let detail = reading.detail.map { " <small>\(escape($0))</small>" } ?? ""
                return "<span><b>\(escape(reading.text))</b>\(detail)\(meter(reading, side: side))</span>"
            }
            let content = rows.map {
                "<div class='compare-line'><span>\(escape($0.label))</span>\(value($0.left, side: .left))\(value($0.right, side: .right))</div>"
            }.joined()
            return "<article class='compare-chart'><div class='compare-line'><span></span><span>\(playerTag(.left))</span><span>\(playerTag(.right))</span></div>\(content)</article>"
        }
        let placement = positionComparison
        let placementChart = placement.isEmpty ? "" :
            "<h3>正反手位</h3><small>实色为得分，虚线为失分。只统计已标位置的球。</small>" + comparisonChart(placement)
        func coachingFinding(_ finding: Coaching.Finding?, won: Bool) -> String {
            let heading = won ? "可复用" : "优先改"
            guard let finding else { return "<section class='coaching-line'><b>\(heading)</b><p>\(won ? "尚缺得分原因" : "尚缺失分原因")</p></section>" }
            let outcome = won ? "得" : "失"
            let color = won ? "blue" : "gold"
            let positions = finding.positions.isEmpty ? "" : "<small>\(escape(finding.positions.joined(separator: " · ")))</small>"
            return "<section class='coaching-line'><header><b>\(heading)</b><span class='player-chip \(color)'>\(outcome) \(finding.count) 分</span></header><strong>\(escape(finding.title))</strong>\(positions)<p>\(escape(finding.takeaway))</p></section>"
        }
        var profiles = ""
        for (i, p) in stats.enumerated() {
            var bars = ""
            for (role, rate) in [("发球轮", p.serve), ("接发轮", p.receive)] {
                bars += row(role, rate.won, rate.total, rate.label, gold: palette.color(sides[i]) == .gold)
            }
            let branches = techniqueBranches(for: sides[i]).map { branch in
                let stages = branch.stages.map { stage in
                    let reasons = stage.showReasons ? stage.scenes.map { scene in
                        "<li><div>\(escape(scene.technique.scene ?? "原因未标")) <b>\(scene.count) 分</b></div></li>"
                    }.joined() : ""
                    return "<li><div>\(escape(stage.stroke.rawValue)) <b>\(stage.count) 分</b></div>\(reasons.isEmpty ? "" : "<ul>" + reasons + "</ul>")</li>"
                }.joined()
                let unmarked = branch.unmarked > 0 ? "<small>\(branch.unmarked) 分未标拍次</small>" : ""
                return "<li><span class='player-chip \(branch.won ? "blue" : "gold")'>\(branch.label) \(branch.total) 分</span> \(unmarked)\(stages.isEmpty ? "" : "<ul>" + stages + "</ul>")</li>"
            }.joined()
            let notes = coaching(for: sides[i])
            let target = notes.target.map { "<strong>\(escape($0))</strong>" } ?? ""
            let training = "<section class='coaching-line'><b>下次练</b><p>\(escape(notes.exercise))</p>\(target)</section>"
            profiles += "<article><h3>\(playerTag(sides[i]))</h3>\(coachingFinding(notes.strength, won: true))\(coachingFinding(notes.priority, won: false))\(training)<h4>发接发效率</h4>\(bars)<h4>得失分树</h4><ul class='technique-tree'>\(branches)</ul>\(stageChart(stageGames(sides[i])))</article>"
        }
        let body = """
        \(resultHeader)
        <h2>追分走势</h2><div class="grid chase-grid">\(chaseRows)</div><small>\(keyDefinition(target: board.format.pointTarget))</small>
        <p><b>\(escape(openingShift(board: board) ?? ""))</b></p>\(flowTable)
        <div class="grid">\(trends)</div>
        <h2>双方对比</h2><small>已确认 \(points) 分 · 待判 \(pending) 球 · 正反手位只统计已标位置</small>
        \(comparisonChart(comparison))\(placementChart)\(result.scoped ? "" : rateTable(serviceRows))
        <h2>前三板与主动权</h2>\(comparisonChart(openingComparison))
        \(sides.compactMap { side in serviceOpeningSummary(for: side).map { "<p>" + playerTag(side) + " " + escape($0) + "</p>" } }.joined())
        \(initiativeComparison.isEmpty ? "<small>回合标注后可统计先上手和第三板出手。</small>" : "<small>已标主动权或第三板 \(initiativeMarked)/\(points) 球</small>" + comparisonChart(initiativeComparison))
        <h2>个人复盘</h2><div class="grid">\(profiles)</div>
        \(receiveStudy.isEmpty ? "" : "<h3>接发冒高被抢攻</h3>" + receiveStudy)
        """
        return reportPage(title: names.joined(separator: " 对 "), body: body, scope: escape(scope))
    }

    private func reportPage(title: String, body: String, scope: String) -> String {
        return """
        <!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>\(title) · \(scope)复盘</title>
        <style>*{box-sizing:border-box}body{margin:0;background:#edf1f4;color:#142d44;font:15px/1.6 -apple-system,"PingFang SC",sans-serif;font-variant-numeric:tabular-nums}main{max-width:1040px;margin:auto;padding:32px 22px}.hero{background:#112b45;color:white;border-top:4px solid #efbe58;border-radius:12px;padding:26px 32px}h1{font-size:clamp(26px,5vw,48px);line-height:1.25;margin:10px 0}h2{font-size:23px;margin:24px 0 6px}article{background:white;padding:20px;border:1px solid #d9e2e9;border-radius:12px;min-width:0}article h2,header h3{margin:0}header,.row{display:flex;align-items:center;justify-content:space-between;gap:12px}.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px;margin-top:12px}small{color:#576c7c}.hero small{color:#dde7ef}h3{font-size:16px}h4{margin:12px 0 3px}svg{width:100%;display:block}svg text{font:12px sans-serif;fill:#506477}.row{font-size:13px}.row i{flex:1;height:7px;border-radius:6px;background:#eef1f4;overflow:hidden}.row em{display:block;background:#28567b;height:100%}.row em.gold{background:#ce982d}aside{background:#fff5da;padding:12px;margin-top:16px;border-radius:6px}@media(max-width:700px){.grid{grid-template-columns:1fr}main{padding:12px}}@media print{*{-webkit-print-color-adjust:exact}body{font-size:12px;background:white}.grid{grid-template-columns:1fr 1fr}main>h2:last-of-type{break-before:page}h4{margin-top:5px}article{padding:12px}main{padding:0}*{print-color-adjust:exact}article{break-inside:avoid}}</style>
        <style>
        .report-brand { display:flex; align-items:center; gap:8px; }
        .report-logo { display:block; flex:none; }
        .table-scroller { overflow-x:auto; }
        .service-rates { width:100%; text-align:center; border-spacing:8px 4px; }
        .service-rates th, .service-rates td { white-space:nowrap; }
        .chase-grid { margin-bottom:10px; }
        .compare-chart { margin:8px 0; display:grid; gap:10px; }
        .compare-line { display:grid; grid-template-columns:5.2em repeat(2,minmax(0,1fr)); gap:10px; align-items:center; }
        .compare-line > span:first-child { font-size:.9em; }
        .compare-line b { margin-right:4px; }
        .analysis-meter { display:flex; height:7px; border-radius:2px; background:#edf1f4; overflow:hidden; margin-top:4px; }
        .analysis-meter em { display:block; height:100%; background:var(--player-ink); }
        .analysis-meter .outlined { border:1px dashed var(--player-ink); background:transparent; }
        .service-rates .analysis-meter { height:4px; }
        .coaching-line { display:grid; row-gap:3px; margin:8px 0; padding:10px; background:#f1f5f8; border-radius:6px; }
        .coaching-line p { margin:0; }
        .chase-grid h3 { margin:8px 0 2px; }
        .chase-grid article { padding:12px; }
        .stage-chart { width:100%; font-size:12px; border-spacing:4px 5px; margin-bottom:12px; }
        .stage-chart th:first-child { text-align:left; }
        .stage-chart td { text-align:center; }
        .stage-split { display:grid; grid-template-columns:1fr 1fr; gap:3px; }
        .stage-split i { display:block; height:4px; background:#eef1f4; border-radius:3px; }
        .stage-split em { display:block; height:4px; border-radius:3px; background:#28567b; margin-left:auto; }
        .stage-split span:last-child em { background:#ce982d; margin-left:0; }
        .point-colors span { margin-right:10px; }
        .point-colors span::before { display:inline-block; width:12px; height:5px; margin-right:4px; border-radius:3px; background:#28567b; content:''; }
        .point-colors span:last-child::before { background:#ce982d; }
        .technique-tree,.technique-tree ul { list-style:none; margin:0; padding-left:8px; }
        .technique-tree li { position:relative; padding:4px 0 1px 14px; }
        .technique-tree li::before { content:''; position:absolute; top:0; bottom:0; left:0; border-left:1px solid #a2b1c0; }
        .technique-tree li:last-child::before { bottom:auto; height:16px; }
        .technique-tree li::after { content:''; position:absolute; top:15px; width:9px; left:0; border-top:1px solid #a2b1c0; }
        .technique-tree li div { display:flex; justify-content:space-between; gap:6px; }
        .technique-tree b { white-space:nowrap; }
        .blue { --player-ink:\(AnalysisPlayerColor.blue.inkHex); --player-fill:\(AnalysisPlayerColor.blue.fillHex); }
        .gold { --player-ink:\(AnalysisPlayerColor.gold.inkHex); --player-fill:\(AnalysisPlayerColor.gold.fillHex); }
        .player-chip { display:inline-block; padding:1px 6px; border-radius:4px; color:var(--player-ink); background:var(--player-fill); max-width:100%; overflow-wrap:anywhere; font-weight:600; }
        .player-chip [aria-hidden] { font-size:.68em; vertical-align:middle; }
        .hero .player-chip { border-radius:7px; padding:4px 10px; }
        .trace { stroke:var(--player-ink); stroke-width:3; fill:none; }
        .trace.gold { stroke-dasharray:6 3; }
        .results { margin-top:12px; overflow-x:auto; }
        .results table { border-collapse:collapse; text-align:left; width:100%; }
        .results th,.results td { padding:6px 8px; border-bottom:1px solid #edf1f4; }
        .results tr:last-child th,.results tr:last-child td { border-bottom:0; }
        @media print { main>h2:last-of-type { break-before:auto; } }
        </style>
        <main>\(body)</main></html>
        """
    }
}

private struct TechniqueTree: View {
    private typealias Branch = MatchAnalysis.TechniqueBranch
    private struct StageKey: Hashable {
        let won: Bool
        let stroke: ReviewStroke
    }

    let report: MatchAnalysis
    let side: MatchSide
    let players: AnalysisPlayers
    var showAll = false
    var summary = false
    var open: ((AnalysisFootage) -> Void)? = nil
    @State private var expanded: Set<StageKey> = []
    private var rowHeight: CGFloat { summary ? 32 : 26 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(report.techniqueBranches(for: side), id: \.won) { branch in
                treeItem(last: !branch.won) { outcome(branch) }
            }
        }
        .monospacedDigit()
    }

    private func outcome(_ branch: Branch) -> some View {
        let color: AnalysisPlayerColor = branch.won ? .blue : .gold
        let stages = summary ? branch.stages.max(by: { $0.count < $1.count }).map { [$0] } ?? [] : branch.stages
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(branch.label) \(branch.total) 分")
                    .fontWeight(.bold).foregroundStyle(color.ink).fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(color.fill, in: RoundedRectangle(cornerRadius: 5))
                if branch.unmarked > 0 {
                    Text("\(branch.unmarked) 分未标拍次")
                        .foregroundStyle(summary ? Color.white.opacity(0.72) : Color.secondary)
                }
            }
            .frame(minHeight: rowHeight, alignment: .topLeading)
            ForEach(stages) { stage in
                treeItem(last: stage.id == stages.last?.id) { stageRow(stage, branch: branch) }
            }
        }
    }

    private func stageRow(_ stage: Branch.Stage, branch: Branch) -> some View {
        let key = StageKey(won: branch.won, stroke: stage.stroke)
        let isExpanded = showAll || summary || expanded.contains(key)
        let scenes = summary ? Array(stage.scenes.lazy.filter { $0.technique.scene != nil }.prefix(1)) : stage.scenes
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if stage.showReasons && !showAll && !summary {
                    Button {
                        if isExpanded { expanded.remove(key) } else { expanded.insert(key) }
                    } label: {
                        Label(stage.stroke.rawValue, systemImage: isExpanded ? "chevron.down" : "chevron.right")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isExpanded ? "已展开" : "已收起")
                    .help(isExpanded ? "收起原因" : "展开原因")
                } else {
                    Text(stage.stroke.rawValue).fontWeight(.medium)
                    Spacer(minLength: 2)
                }
                points(stage.count, branch: branch, stage: stage.stroke)
            }
            .frame(minHeight: rowHeight, alignment: .topLeading)
            if isExpanded && stage.showReasons {
                ForEach(scenes) { scene in
                    treeItem(last: scene.id == scenes.last?.id) {
                        HStack(spacing: 6) {
                            Text(scene.technique.scene ?? "原因未标")
                                .foregroundStyle(scene.technique.scene == nil ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 2)
                            points(scene.count, branch: branch, stage: stage.stroke, technique: scene.technique)
                        }
                        .frame(minHeight: rowHeight, alignment: .topLeading)
                    }
                }
            }
        }
    }

    @ViewBuilder private func points(_ count: Int, branch: Branch, stage: ReviewStroke,
                                     technique: MatchAnalysis.Technique? = nil) -> some View {
        if let open {
            let name = players.name(side) + " · " + (technique?.label ?? stage.rawValue) + " · " + branch.label
            Button {
                open(report.footage(for: side, won: branch.won, technique: technique, stage: stage, title: name))
            } label: {
                Label("\(count) 分", systemImage: "play.circle").fontWeight(.semibold).fixedSize()
            }
            .buttonStyle(.link)
            .help("回看 " + name)
        } else {
            Text("\(count) 分").fontWeight(.semibold).fixedSize()
        }
    }

    private func treeItem<Content: View>(last: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.leading, 14)
            .background(alignment: .leading) {
                Canvas { context, size in
                    let middle = rowHeight * 0.31
                    let path = Path { path in
                        path.move(to: CGPoint(x: 4, y: 0))
                        path.addLine(to: CGPoint(x: 4, y: last ? middle : size.height))
                        path.move(to: CGPoint(x: 4, y: middle))
                        path.addLine(to: CGPoint(x: 11, y: middle))
                    }
                    context.opacity = 0.28
                    context.stroke(path, with: .foreground, lineWidth: 1)
                }
                .frame(width: 14)
                .accessibilityHidden(true)
            }
    }
}

private struct StageComparison: View {
    let games: [MatchAnalysis.StageGame]
    let blue: Color
    let yellow: Color
    var stages = ReviewStroke.allCases
    var scale: Int? = nil
    var cellWidth: CGFloat = 47
    var barHeight: CGFloat = 5
    var legendFont: Font = .caption.weight(.medium)
    var open: ((MatchAnalysis.StageGame, ReviewStroke, Bool) -> Void)? = nil

    var body: some View {
        let visible = stages.filter { stage in games.contains { let count = $0.tally(stage); return count.won + count.lost > 0 } }
        let peak = scale ?? MatchAnalysis.stageScale(games)
        if visible.isEmpty {
            Text("暂无拍次标注").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                PointColorLegend(blue: blue, yellow: yellow, font: legendFont)
                ForEach(Array(stride(from: 0, to: games.count, by: 4)), id: \.self) { start in
                    let columns = Array(games.dropFirst(start).prefix(4))
                    Grid(horizontalSpacing: 6, verticalSpacing: 5) {
                        GridRow {
                            Text("结束拍次").gridColumnAlignment(.leading)
                            ForEach(columns, id: \.number) { Text("第\($0.number)局").frame(width: cellWidth) }
                        }.fontWeight(.semibold)
                        Divider()
                        ForEach(visible, id: \.self) { stage in
                            GridRow {
                                Text(stage.rawValue).lineLimit(1)
                                ForEach(columns, id: \.number) { game in
                                    cell(game, stage: stage, peak: peak)
                                }
                            }
                        }
                    }
                    .fontDesign(.rounded)
                    .padding(.horizontal, 4).padding(.vertical, 6)
                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                }
                if games.contains(where: { !$0.hasLabels }) {
                    Text("— 表示该局未标拍次").font(legendFont).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func cell(_ game: MatchAnalysis.StageGame, stage: ReviewStroke, peak: Int) -> some View {
        let counts = game.tally(stage)
        if game.hasLabels {
            HStack(spacing: 3) {
                cellBar(counts.won, game: game, stage: stage, won: true, color: blue, peak: peak)
                cellBar(counts.lost, game: game, stage: stage, won: false, color: yellow, peak: peak)
            }
            .frame(width: cellWidth)
        } else {
            Text("—").foregroundStyle(.secondary).frame(width: cellWidth)
                .accessibilityLabel("第\(game.number)局未标拍次")
        }
    }

    @ViewBuilder private func cellBar(_ count: Int, game: MatchAnalysis.StageGame, stage: ReviewStroke, won: Bool,
                                     color: Color, peak: Int) -> some View {
        let label = "第\(game.number)局 · " + stage.rawValue + (won ? "得" : "失") + "\(count)分"
        if count > 0, let open {
            Button { open(game, stage, won) } label: {
                bar(count, color: color, peak: peak, alignment: won ? .trailing : .leading)
                    .foregroundStyle(color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("回看" + label).accessibilityLabel(label)
        } else {
            bar(count, color: color, peak: peak, alignment: won ? .trailing : .leading)
                .accessibilityLabel(label)
        }
    }

    private func bar(_ count: Int, color: Color, peak: Int, alignment: Alignment) -> some View {
        let width = (cellWidth - 3) / 2
        return VStack(spacing: 2) {
            Text("\(count)").monospacedDigit().foregroundStyle(count == 0 ? .secondary : .primary)
            Capsule().fill(color.opacity(0.14)).frame(width: width, height: barHeight)
                .overlay(alignment: alignment) {
                    Capsule().fill(color).frame(width: width * CGFloat(count) / CGFloat(max(1, peak)))
                }
        }
    }
}

extension MatchAnalysis {
    private enum VideoPage {
        case result([ResultSummary.Game])
        case overview
        case technique
        case initiative
        case stages([StageGame], [ReviewStroke])
        case service([ServiceRow])
        case flow([StageGame])
        case chase
        case training(MatchSide)
    }

    func videoCardCount(board: Scoreboard) -> Int { videoPages(board: board).count }

    private func videoPages(board: Scoreboard) -> [VideoPage] {
        let side = board.markedPlayer ?? .right
        let allGames = stageGames(side)
        let service = serviceRows
        let pairs = allGames.count < 2 ? [allGames] : zip(allGames, allGames.dropFirst()).map { [$0, $1] }
        var pages: [VideoPage] = []
        for start in stride(from: 0, to: max(1, result.games.count), by: 4) {
            pages.append(.result(Array(result.games.dropFirst(start).prefix(4))))
        }
        if [MatchSide.left, .right].contains(where: { chaseSummary(for: $0) != nil }) { pages.append(.chase) }
        for start in stride(from: 0, to: allGames.count, by: 2) {
            let rounds = Array(allGames.dropFirst(start).prefix(2))
            let rows = rounds.reduce(0) { count, round in
                count + max(1, gameFlows[round.id].map { Self.gamePointEvents($0).count } ?? 0)
            }
            if rows > 3, rounds.count > 1 {
                pages.append(contentsOf: rounds.map { .flow([$0]) })
            } else {
                pages.append(.flow(rounds))
            }
        }
        if points > 0 { pages.append(.overview) }
        if !initiativeComparison.isEmpty { pages.append(.initiative) }
        for start in stride(from: 0, to: service.count, by: 3) {
            pages.append(.service(Array(service.dropFirst(start).prefix(3))))
        }
        if players.values.contains(where: { !$0.wins.isEmpty || !$0.losses.isEmpty }) { pages.append(.technique) }
        for pair in pairs where !pair.isEmpty {
            let stages = ReviewStroke.allCases.filter { stage in pair.contains { let t = $0.tally(stage); return t.won + t.lost > 0 } }
            for start in stride(from:0,to:max(1,stages.count),by:5) {
                pages.append(.stages(pair,Array(stages.dropFirst(start).prefix(5))))
            }
        }
        if points > 0 { pages.append(contentsOf: [MatchSide.left, .right].map { .training($0) }) }
        return pages
    }

    @MainActor func videoCards(board: Scoreboard, studioLogo: Bool = false) -> [CGImage] {
        let navy = Color(red:0.06,green:0.15,blue:0.25), yellow = Color(red:1,green:0.82,blue:0.43)
        let palette = AnalysisPlayers(board: board, result: result)
        let side = board.markedPlayer ?? .right
        let allGames = stageGames(side)
        let widestStageBar = Self.stageScale(allGames)
        let chartBlue = Color(red: 0.42, green: 0.69, blue: 0.96)
        let pages = videoPages(board: board)
        var cards: [CGImage] = []
        for page in pages {
            let view = VStack(alignment:.leading,spacing:14) {
                HStack {
                    ReportBrand.heading(iconSize: 28)
                    if studioLogo { Text("88studio").font(.system(size: 20, weight: .bold, design: .rounded)) }
                    Spacer()
                    Text(palette.name(side) + " ／ 赛后复盘")
                }.font(.system(size:22,weight:.bold)).foregroundStyle(yellow)
                Divider().overlay(yellow)
                switch page {
                case .result(let games):
                    Text(result.title(board: board)).font(.system(size:56,weight:.heavy))
                    Text(result.status(board: board)).font(.system(size:32,weight:.bold))
                    ResultTable(result: result, games: games, players: palette).font(.system(size:26,weight:.medium))
                case .overview:
                    Text("双方对比").font(.system(size: 50, weight: .heavy))
                    HStack(alignment: .top, spacing: 18) {
                        MatchComparison(rows: comparison, players: palette)
                        if !positionComparison.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("正反手位").fontWeight(.bold)
                                MatchComparison(rows: positionComparison, players: palette)
                                Text("实色得分 · 虚线失分").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.system(size: 23, weight: .medium))
                    Text("已确认 \(points) 分 · 待判 \(pending) 球").font(.system(size: 20)).foregroundStyle(.secondary)
                case .chase:
                    Text("追分走势").font(.system(size: 52, weight: .heavy))
                    MatchChases(report: self, players: palette).font(.system(size: 26, weight: .semibold))
                    if let opening = openingShift(board: board) {
                        Text(opening).font(.system(size: 22)).foregroundStyle(.secondary)
                    }
                case .initiative:
                    Text("前三板与主动权").font(.system(size:50,weight:.heavy))
                    MatchComparison(rows: initiativeComparison, players: palette).font(.system(size:23,weight:.medium))
                    Text("已标主动权或第三板 \(initiativeMarked)/\(points) 球")
                        .font(.system(size:20)).foregroundStyle(.secondary)
                case .technique:
                    Text("得失分树").font(.system(size:52,weight:.heavy))
                    Text("各看得分、失分最多的已标拍次").font(.system(size:22)).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 24) {
                        ForEach([MatchSide.left, .right], id: \.self) { competitor in
                            VStack(alignment: .leading, spacing: 10) {
                                palette.tag(competitor).font(.system(size:25))
                                TechniqueTree(report: self, side: competitor, players: palette, summary: true)
                                    .font(.system(size:21))
                            }
                            .frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                case .training(let competitor):
                    let notes = coaching(for: competitor)
                    HStack {
                        Text("下次怎么练").font(.system(size: 48, weight: .heavy))
                        palette.tag(competitor).font(.system(size: 23))
                    }
                    MatchCoaching(notes: notes, video: true).font(.system(size: 23, weight: .medium))
                case .service(let rows):
                    Text("逐\(board.unit)发接发得分率").font(.system(size:50,weight:.heavy))
                    ServiceRateTable(rows: rows, players: palette).font(.system(size:24,weight:.medium))
                case .flow(let rounds):
                    HStack {
                        Text("局势与关键分").font(.system(size:52,weight:.heavy)).fixedSize()
                        Spacer(minLength: 12)
                        palette.legend.font(.system(size: 19, weight: .medium))
                    }
                    let numbers = Set(rounds.map(\.number))
                    let rows = flowRows.filter { numbers.contains($0.id) }
                    GameFlowTable(rows: rows, players: palette, details: phaseDetails(target: board.format.pointTarget)).font(.system(size: 30, weight: .medium))
                    GameFlowDetailsTable(rows: rows, players: palette, includeRunScore: false).font(.system(size: 21, weight: .medium))
                case .stages(let rounds,let stages):
                    Text("关键得失分").font(.system(size:56,weight:.heavy))
                    StageComparison(games: rounds, blue: chartBlue, yellow: yellow, stages: stages,
                                    scale: widestStageBar, cellWidth: 135, barHeight: 7, legendFont: .system(size: 20))
                        .font(.system(size: 24, weight: .medium))
                    if rounds.count == 2, let change = Self.stageChange(rounds[0],rounds[1]) {
                        Text(change).font(.system(size:31,weight:.bold)).foregroundStyle(yellow)
                    }
                }
            }.font(.system(size:40,weight:.bold)).foregroundStyle(.white).padding(46).frame(width:960,height:540,alignment:.leading).background(navy).environment(\.colorScheme,.dark)
            let renderer = ImageRenderer(content:view); renderer.scale = 2
            guard let image = renderer.cgImage else { return [] }
            cards.append(image)
        }
        return cards
    }
}

extension MatchAnalysis {
    @MainActor func shareGraphic(board: Scoreboard, scope: String, pdf: Bool, to url: URL) throws {
        let navy = Color(red: 0.08, green: 0.18, blue: 0.28)
        let gold = Color(red: 0.98, green: 0.77, blue: 0.28)
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack {
                ReportBrand.heading(iconSize: 26)
                Spacer()
                Text(scope + " · 技术复盘")
            }
            .font(.system(size: 15))
            .foregroundStyle(gold)
            .padding(.horizontal, 24).padding(.vertical, 16)
            .background(navy)
            MatchAnalysisContent(report: self, board: board, forExport: true)
                .padding(24)
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .background(.white)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content:content)
        renderer.scale = 2
        if pdf {
            let data = NSMutableData()
            var saved = false
            renderer.render { size,draw in
                var box = CGRect(origin:.zero,size:size)
                guard let target = CGDataConsumer(data:data), let ctx = CGContext(consumer:target,mediaBox:&box,nil) else {return}
                ctx.beginPDFPage(nil);draw(ctx);ctx.endPDFPage();ctx.closePDF();saved = true
            }
            guard saved else {throw CocoaError(.fileWriteUnknown)}
            try (data as Data).write(to:url,options:.atomic)
        } else {
            guard let image=renderer.cgImage, let bytes=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {throw CocoaError(.fileWriteUnknown)}
            try bytes.write(to:url,options:.atomic)
        }
    }
}

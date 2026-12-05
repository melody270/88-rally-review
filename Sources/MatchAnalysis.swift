import SwiftUI
import Charts

struct MatchAnalysis {
    struct Rate {
        var won = 0
        var total = 0
        var label: String { total == 0 ? "—" : "\(won)/\(total) · \(Int((100 * Double(won) / Double(total)).rounded()))%" }
        mutating func add(_ win: Bool) {
            total += 1
            if win { won += 1 }
        }
    }

    struct Technique: Hashable {
        let stage: ReviewStroke
        let scene: String?
        var label: String { [stage.rawValue, scene].compactMap { $0 }.joined(separator: " · ") }
        var drill: String {
            switch stage {
            case .serve: "用相同抛球动作交替发短下旋和长球，记录落点与发球失误。"
            case .receive: "请陪练随机发短下旋和长球，短球摆短、长球起板，记录接发上台率。"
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
        default: return review.stroke == .opponentServe ? StrokeReview(stroke: .serve, scenario: "发球失误") : nil
        }
    }

    struct Player {
        var points = 0
        var serve = Rate()
        var receive = Rate()
        var wins: [Technique: Int] = [:]
        var losses: [Technique: Int] = [:]
        func ranked(_ entries: [Technique: Int]) -> [(key: Technique, value: Int)] {
            entries.sorted { $0.value == $1.value ? $0.key.label < $1.key.label : $0.value > $1.value }
        }
    }

    var players: [MatchSide: Player] = [:]
    var sequences: [Double: [MatchSide]] = [:]
    var pending = 0
    var points: Int { players.values.reduce(0) { $0 + $1.points } }

    init(board: Scoreboard, rallies: [Rally], game: Double?) {
        let groups = Dictionary(grouping: rallies.filter { !$0.excludedAsDuplicate }) { board.gameID(at: $0.start) }
        for (id, group) in groups where game == nil || game == id {
            let turns = board.serviceTurns(in: group.sorted { $0.start < $1.start })
            for rally in group.sorted(by: { $0.start < $1.start }) where !board.isNonPoint(rally) {
                guard let award = board.award(for: rally), !award.automatic else { pending += 1; continue }
                sequences[id, default: []].append(award.winner)
                players[award.winner, default: Player()].points += 1
                for side in [MatchSide.left, .right] {
                    let won = side == award.winner
                    if let server = turns[rally.id]?.player {
                        if server == side { players[side, default: Player()].serve.add(won) }
                        else { players[side, default: Player()].receive.add(won) }
                    }
                    var review = award.strokeReviews?[side.rawValue]
                    if review == nil, !won { review = Self.opponentLoss(from: award.strokeReviews?[award.winner.rawValue]) }
                    if review == nil, side == board.markedPlayer, !won, let stage = rally.lossStage {
                        review = StrokeReview(stroke: .from(stage), scenario: nil)
                    }
                    guard let review, review.stroke != .unclear else { continue }
                    let technique = Technique(stage: review.stroke, scene: review.scenario == "只记拍次" ? nil : review.scenario)
                    if won { players[side, default: Player()].wins[technique, default: 0] += 1 }
                    else { players[side, default: Player()].losses[technique, default: 0] += 1 }
                }
            }
        }
    }
}

struct MatchAnalysisPane: View {
    let board: Scoreboard
    let rallies: [Rally]
    @State private var game: Double?
    private let navy = Color(red: 0.08, green: 0.18, blue: 0.28)
    var body: some View {
        let report = MatchAnalysis(board: board, rallies: rallies, game: game)
        let left = report.players[.left] ?? .init()
        let right = report.players[.right] ?? .init()
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("比赛分析").font(.headline)
                    Spacer()
                    Picker("范围", selection: $game) {
                        Text("整场").tag(nil as Double?)
                        ForEach(Array(board.games.enumerated()), id: \.element.id) { index, mark in
                            Text("第 \(index + 1) 局").tag(Optional(mark.id))
                        }
                    }.labelsHidden().fixedSize()
                }
                Text("已确认 \(report.points) 分 · 待判 \(report.pending) 球").foregroundStyle(.secondary)
                if report.points > 0 {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(board.leftName).font(.caption)
                            Text("\(left.points)").font(.system(size: 28, weight: .bold)).monospacedDigit()
                        }
                        Spacer()
                        Text("回合得分").font(.caption)
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(board.rightName).font(.caption)
                            Text("\(right.points)").font(.system(size: 28, weight: .bold)).monospacedDigit()
                        }.foregroundStyle(Color(red: 1, green: 0.83, blue: 0.47))
                    }.padding(12).foregroundStyle(.white).background(navy, in: RoundedRectangle(cornerRadius: 8))
                    Text("发接发效率").font(.headline)
                    ForEach([MatchSide.left, .right], id: \.self) { side in
                        let player = report.players[side] ?? .init()
                        Text(side == .left ? board.leftName : board.rightName).bold()
                        rateBar("发球", rate: player.serve, side: side)
                        rateBar("接发", rate: player.receive, side: side)
                    }
                    Text("分局走势 · 已确认得分").font(.headline)
                    ForEach(Array(board.games.enumerated()), id: \.element.id) { index, mark in
                        if let sequence = report.sequences[mark.id] {
                            trend(sequence, title: "第 \(index + 1) 局")
                        }
                    }
                    Text("轮次按得分 / 已知发球方的回合数计算。").font(.caption).foregroundStyle(.secondary)
                    ForEach([MatchSide.left, .right], id: \.self) { side in
                        let player = report.players[side] ?? .init()
                        Divider()
                        Text(side == .left ? board.leftName : board.rightName).font(.headline)
                        if player.serve.total >= 3, player.receive.total >= 3 {
                            let difference = player.serve.won * player.receive.total - player.receive.won * player.serve.total
                            Text(difference == 0 ? "本场发球轮和接发轮得分率持平。" :
                                (difference > 0 ? "本场发球轮更强，接发轮较弱。" : "本场接发轮更强，发球轮较弱。"))
                        }
                        if !player.losses.isEmpty || !player.wins.isEmpty {
                            stageProfile(player)
                        }
                        observations(player, won: true)
                        observations(player, won: false)
                    }
                    Divider()
                    Text("针对本场对手的训练").font(.headline)
                    ForEach([MatchSide.left, .right], id: \.self) { side in
                        let player = report.players[side] ?? .init()
                        Text(side == .left ? board.leftName : board.rightName).bold()
                        if let first = player.ranked(player.losses).first {
                            Text("\(first.key.label)（失 \(first.value) 分）。\(first.key.drill)")
                        } else if player.serve.total >= 3, player.receive.total >= 3,
                                  player.serve.won * player.receive.total != player.receive.won * player.serve.total {
                            let receiving = player.receive.won * player.serve.total < player.serve.won * player.receive.total
                            Text(receiving ? "接发轮得分率较低。用对手常发的长短球练接发，再衔接第四板。" : "发球轮得分率较低。练两种落点的发球，再衔接第三板。")
                        } else { Text("补标失分拍次后可生成针对性训练。").foregroundStyle(.secondary) }
                    }
                } else { Text("在「回合」里确认得分方后，这里会自动生成分析。") }
            }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }.background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private let ochre = Color(red: 0.82, green: 0.58, blue: 0.12)

    private func rateBar(_ label: String, rate: MatchAnalysis.Rate, side: MatchSide) -> some View {
        HStack {
            Text(label)
            ProgressView(value: Double(rate.won), total: Double(max(1, rate.total)))
                .tint(side == .left ? navy : ochre)
            Text(rate.label).monospacedDigit()
        }.font(.caption)
    }

    private func trend(_ sequence: [MatchSide], title: String) -> some View {
        var left = [0], right = [0]
        for winner in sequence {
            left.append((left.last ?? 0) + (winner == .left ? 1 : 0))
            right.append((right.last ?? 0) + (winner == .right ? 1 : 0))
        }
        return VStack(alignment: .leading) {
            Text("\(title)　\(board.leftName) \(left.last ?? 0) ／ \(board.rightName) \(right.last ?? 0)").font(.caption.bold())
            Chart {
                ForEach(left.indices, id: \.self) { i in
                    LineMark(x: .value("已确认回合", i), y: .value("得分", left[i]), series: .value("选手", "左"))
                        .foregroundStyle(navy).interpolationMethod(.stepEnd)
                    LineMark(x: .value("已确认回合", i), y: .value("得分", right[i]), series: .value("选手", "右"))
                        .foregroundStyle(ochre).lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 2])).interpolationMethod(.stepEnd)
                }
            }.frame(height: 100)
        }
    }

    private func stageProfile(_ player: MatchAnalysis.Player) -> some View {
        let wins = Dictionary(grouping: player.wins, by: { $0.key.stage }).mapValues { $0.reduce(0) { $0 + $1.value } }
        let losses = Dictionary(grouping: player.losses, by: { $0.key.stage }).mapValues { $0.reduce(0) { $0 + $1.value } }
        let stages = ReviewStroke.allCases.filter { wins[$0] != nil || losses[$0] != nil }
        let peak = max(1, wins.values.max() ?? 0, losses.values.max() ?? 0)
        return VStack(alignment: .leading, spacing: 6) {
            Text("拍次分布　蓝 · 得分　黄 · 失分").font(.caption.bold())
            ForEach(stages, id: \.self) { stage in
                HStack {
                    Text(stage.rawValue).font(.caption).frame(width: 90, alignment: .leading)
                    VStack(spacing: 3) {
                        ProgressView(value: Double(wins[stage] ?? 0), total: Double(peak)).tint(navy)
                        ProgressView(value: Double(losses[stage] ?? 0), total: Double(peak)).tint(ochre)
                    }
                    Text("\(wins[stage] ?? 0) / \(losses[stage] ?? 0)").font(.caption.monospacedDigit())
                }
            }
        }
    }

    @ViewBuilder private func observations(_ player: MatchAnalysis.Player, won: Bool) -> some View {
        let ranked = player.ranked(won ? player.wins : player.losses)
        Text(won ? "得分强项" : "失分弱点").font(.subheadline.bold()).foregroundStyle(navy)
        if ranked.isEmpty {
            Text(won ? "暂无已标注的得分技术" : "暂无已标注的失分技术").foregroundStyle(.secondary)
        } else {
            ForEach(ranked, id: \.key) { entry in
                HStack { Text(entry.key.label); Spacer(); Text("\(entry.value) 分").monospacedDigit() }
            }
        }
    }
}

import SwiftUI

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
    var pending = 0
    var points: Int { players.values.reduce(0) { $0 + $1.points } }

    init(board: Scoreboard, rallies: [Rally], game: Double?) {
        let groups = Dictionary(grouping: rallies.filter { !$0.excludedAsDuplicate }) { board.gameID(at: $0.start) }
        for (id, group) in groups where game == nil || game == id {
            let turns = board.serviceTurns(in: group.sorted { $0.start < $1.start })
            for rally in group where !board.isNonPoint(rally) {
                guard let award = board.award(for: rally), !award.automatic else { pending += 1; continue }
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
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow { Text(""); Text(board.leftName); Text(board.rightName) }.bold()
                        GridRow { Text("发球轮"); Text(left.serve.label); Text(right.serve.label) }
                        GridRow { Text("接发轮"); Text(left.receive.label); Text(right.receive.label) }
                    }.monospacedDigit()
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
                        if !player.losses.isEmpty {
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

    private func stageProfile(_ player: MatchAnalysis.Player) -> some View {
        let totals = Dictionary(grouping: player.losses, by: { $0.key.stage })
            .mapValues { $0.reduce(0) { $0 + $1.value } }
        let peak = totals.values.max() ?? 1
        let stages = ReviewStroke.allCases.filter { totals[$0] != nil }
        return VStack(alignment: .leading, spacing: 5) {
            Text("失分拍次分布").font(.caption.bold())
            ForEach(stages, id: \.self) { stage in
                let count = totals[stage] ?? 0
                HStack {
                    Text(stage.rawValue).font(.caption).frame(width: 94, alignment: .leading)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.12))
                            Capsule().fill(count == peak ? Color(red: 0.87, green: 0.65, blue: 0.23) : navy)
                                .frame(width: proxy.size.width * CGFloat(count) / CGFloat(peak))
                        }
                    }.frame(height: 7)
                    Text("\(count) 分").font(.caption.monospacedDigit())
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

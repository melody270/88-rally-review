import SwiftUI
import Charts
import UniformTypeIdentifiers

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
                    Menu {
                        Button("PDF 文档…") { saveReport(report, pdf: true) }
                        Button("HTML 网页…") { saveReport(report, pdf: false) }
                    } label: { Label("导出", systemImage: "square.and.arrow.up") }
                        .controlSize(.small).disabled(report.points == 0)
                        .help("导出当前范围的图表报告")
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

    private func saveReport(_ report: MatchAnalysis, pdf: Bool) {
        let scope = game.flatMap { id in board.games.firstIndex { $0.id == id } }.map { "第\($0 + 1)局" } ?? "整场"
        let panel = NSSavePanel()
        panel.allowedContentTypes = pdf ? [.pdf] : [.html]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(board.leftName)对\(board.rightName)-\(scope)复盘.\(pdf ? "pdf" : "html")".replacingOccurrences(of: "/", with: "／")
        let html = report.document(board: board, scope: scope)
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            if pdf {
                do {
                    try report.savePDF(board: board, scope: scope, to: url)
                    NSWorkspace.shared.open(url)
                } catch { NSApp.presentError(error) }
                return
            }
            do {
                try html.write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.open(url)
            } catch { NSApp.presentError(error) }
        }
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

extension MatchAnalysis {
    func document(board: Scoreboard, scope: String) -> String {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let names = [escape(board.leftName), escape(board.rightName)]
        let sides: [MatchSide] = [.left, .right]
        let stats = sides.map { players[$0] ?? Player() }
        var trends = ""
        for (i, game) in board.games.enumerated() {
            guard let sequence = sequences[game.id], !sequence.isEmpty else { continue }
            let left = sequence.filter { $0 == .left }.count
            let right = sequence.count - left
            let peak = max(1, left, right)
            var paths = ["M24 110", "M24 110"], scores = [0, 0]
            for (j, winner) in sequence.enumerated() {
                scores[winner == .left ? 0 : 1] += 1
                for k in 0..<2 { paths[k] += "H\(24 + 550 * (j + 1) / sequence.count)V\(110 - 92 * scores[k] / peak)" }
            }
            trends += """
            <article><header><h3>第 \(i + 1) 局</h3><b>\(left) : \(right)</b></header><svg viewBox="0 0 600 137" role="img" aria-label="已确认回合累计得分走势"><path d="M24 18H574 M24 110H574" stroke="#dae3e9"/><text x="0" y="23">\(peak)</text><text x="9" y="114">0</text><text x="24" y="133">开局</text><text x="574" y="133" text-anchor="end">第 \(sequence.count) 球</text><path class="a" d="\(paths[0])"/><path class="b" d="\(paths[1])"/></svg></article>
            """
        }
        func row(_ name: String, _ value: Int, _ maxValue: Int, _ label: String, gold: Bool) -> String {
            "<div class='row'><span>\(name)</span><i><em class='\(gold ? "gold" : "")' style='width:\(100 * value / max(1,maxValue))%'></em></i><strong>\(label)</strong></div>"
        }
        var profiles = ""
        for (i, p) in stats.enumerated() {
            var bars = ""
            for (role, rate) in [("发球轮", p.serve), ("接发轮", p.receive)] {
                bars += row(role, rate.won, rate.total, rate.label, gold: i == 1)
            }
            let stages = ReviewStroke.allCases.map { stage in
                (stage, p.wins.filter { $0.key.stage == stage }.values.reduce(0,+), p.losses.filter { $0.key.stage == stage }.values.reduce(0,+))
            }.filter { $0.1 + $0.2 > 0 }
            let peak = stages.map { max($0.1,$0.2) }.max() ?? 1
            var distribution = ""
            for (stage, won, lost) in stages {
                distribution += "<h4>\(escape(stage.rawValue))</h4>" + row("得分", won, peak, "\(won)", gold: false) + row("失分", lost, peak, "\(lost)", gold: true)
            }
            var notes = ""
            for (title, entries) in [("得分场景", p.wins), ("失分场景", p.losses)] {
                notes += "<h4>\(title)</h4>" + (entries.isEmpty ? "暂无标注" : p.ranked(entries).map { "\(escape($0.key.label)) <b>\($0.value) 分</b>" }.joined(separator: "<br>"))
            }
            let drill = p.ranked(p.losses).first.map { "\(escape($0.key.label)) · \($0.value) 分。\($0.key.drill)" } ?? "补充失分拍次后生成训练建议。"
            profiles += "<article><h2>\(names[i])</h2><h3>发接发效率</h3>\(bars)<h3>拍次分布</h3>\(distribution.isEmpty ? "暂无标注" : distribution)\(notes)<aside><b>训练重点</b><br>\(drill)</aside></article>"
        }
        return """
        <!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>\(names[0]) 对 \(names[1]) · \(escape(scope))复盘</title>
        <style>*{box-sizing:border-box}body{margin:0;background:#edf1f4;color:#142d44;font:15px/1.6 -apple-system,"PingFang SC",sans-serif;font-variant-numeric:tabular-nums}main{max-width:1040px;margin:auto;padding:32px 22px}.hero{background:#112b45;color:white;border-top:4px solid #efbe58;border-radius:12px;padding:26px 32px}.hero strong{color:#ffda82}h1{font-size:clamp(26px,5vw,48px);line-height:1.25;margin:10px 0}h2{font-size:23px;margin:24px 0 6px}article{background:white;padding:20px;border:1px solid #d9e2e9;border-radius:12px;min-width:0}article h2,header h3{margin:0}header,.row{display:flex;align-items:center;justify-content:space-between;gap:12px}.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px;margin-top:12px}small{color:#576c7c}.hero small{color:#dde7ef}h3{font-size:16px}h4{margin:12px 0 3px}svg{width:100%;display:block}svg text{font:12px sans-serif;fill:#506477}.a,.b{stroke:#28567b;stroke-width:3;fill:none}.b{stroke:#bb821a;stroke-dasharray:6 3}.row{font-size:13px}.row i{flex:1;height:7px;border-radius:6px;background:#eef1f4;overflow:hidden}.row em{display:block;background:#28567b;height:100%}.row em.gold{background:#ce982d}aside{background:#fff5da;padding:12px;margin-top:16px;border-radius:6px}@media(max-width:700px){.grid{grid-template-columns:1fr}main{padding:12px}}@media print{*{-webkit-print-color-adjust:exact}body{font-size:12px;background:white}.grid{grid-template-columns:1fr 1fr}main>h2:last-of-type{break-before:page}h4{margin-top:5px}article{padding:12px}main{padding:0}*{print-color-adjust:exact}article{break-inside:avoid}}</style>
        <main><div class="hero"><small>88 复盘台　／　\(escape(scope))技术报告</small><h1>\(names[0])　<strong>\(stats[0].points) : \(stats[1].points)</strong>　\(names[1])</h1>累计得分 · 已确认 \(points) 球 · 待判 \(pending) 球</div><h2>逐球走势</h2><small>\(names[0]) 蓝色实线　／　\(names[1]) 金色虚线　·　按已确认得分累计</small><div class="grid">\(trends)</div><h2>双方技术表现</h2><div class="grid">\(profiles)</div></main></html>
        """
    }
}

extension MatchAnalysis {
    @MainActor func savePDF(board: Scoreboard, scope: String, to url: URL) throws {
        let navy = Color(red: 0.08, green: 0.19, blue: 0.30)
        let gold = Color(red: 0.83, green: 0.60, blue: 0.17)
        let names = [board.leftName, board.rightName]
        let sides: [MatchSide] = [.left, .right]
        let stats = sides.map { players[$0] ?? Player() }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let sink = CGDataConsumer(data: data), let context = CGContext(consumer: sink, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        var number = 0
        func page<V: View>(_ title: String, @ViewBuilder body: () -> V) throws {
            number += 1
            let content = VStack(alignment: .leading, spacing: 16) {
                Text("88 复盘台     /     \(scope)").font(.caption.bold()).foregroundStyle(gold)
                Text(title).font(.system(size: 27, weight: .bold))
                Divider()
                body()
                Spacer(minLength: 0)
                Divider()
                HStack { Text(names.joined(separator: "  ×  ")); Spacer(); Text("\(number)") }.font(.caption).foregroundStyle(.secondary)
            }.padding(34).frame(width: 595, height: 842, alignment: .topLeading)
                .foregroundStyle(navy).background(.white).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: content)
            var drew = false
            renderer.render { _, draw in
                context.beginPDFPage(nil); draw(context); context.endPDFPage(); drew = true
            }
            if !drew { throw CocoaError(.fileWriteUnknown) }
        }
        func bar(_ label: String, value: Int, maxValue: Int, note: String, color: Color) -> some View {
            HStack {
                Text(label).frame(width: 85, alignment: .leading)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.13)).frame(width: 224)
                    Capsule().fill(color).frame(width: 224 * CGFloat(value) / CGFloat(max(1,maxValue)))
                }.frame(height: 8)
                Spacer(); Text(note).monospacedDigit()
            }.font(.system(size: 13))
        }
        let games = board.games.enumerated().filter { sequences[$0.element.id] != nil }
        for from in stride(from: 0, to: max(1,games.count), by: 3) {
            try page("比赛走势") {
                HStack { Text(names[0]); Spacer(); Text("\(stats[0].points) : \(stats[1].points)").foregroundStyle(.yellow); Spacer(); Text(names[1]) }
                    .font(.title.bold()).padding(16).foregroundStyle(.white).background(navy, in: RoundedRectangle(cornerRadius: 9))
                Text("累计得分 · 已确认 \(points) 球 · 待判 \(pending) 球").font(.caption)
                Text("蓝实线  \(names[0])       金虚线  \(names[1])").font(.subheadline.bold())
                ForEach(Array(games.dropFirst(from).prefix(3)), id: \.element.id) { item in
                    let seq = sequences[item.element.id] ?? []
                    let left = seq.filter { $0 == .left }.count
                    Text("第 \(item.offset + 1) 局     \(left) : \(seq.count-left)").bold()
                    Canvas { ctx, size in
                        let peak = CGFloat(max(1,left,seq.count-left))
                        for side in sides {
                            var path = Path(), count = 0
                            path.move(to: CGPoint(x: 0,y: size.height))
                            for (j,winner) in seq.enumerated() {
                                let x = size.width * CGFloat(j+1)/CGFloat(seq.count)
                                path.addLine(to: CGPoint(x:x,y:size.height*(1-CGFloat(count)/peak)))
                                if side == winner { count += 1 }
                                path.addLine(to: CGPoint(x:x,y:size.height*(1-CGFloat(count)/peak)))
                            }
                            ctx.stroke(path, with:.color(side == .left ? navy : gold), style:StrokeStyle(lineWidth:2,dash:side == .left ? [] : [5,2]))
                        }
                    }.frame(height: 82).padding(5).background(Color.gray.opacity(0.05))
                    HStack {Text("开局"); Spacer(); Text("第 \(seq.count) 球")}.font(.caption)
                }
            }
        }
        for (i,p) in stats.enumerated() {
            let stages = ReviewStroke.allCases.map { stage in
                (stage, p.wins.filter { $0.key.stage == stage }.values.reduce(0,+), p.losses.filter { $0.key.stage == stage }.values.reduce(0,+))
            }.filter { $0.1+$0.2 > 0 }
            let peak = stages.map { max($0.1,$0.2) }.max() ?? 1
            try page(names[i] + " · 技术表现") {
                Text("发接发效率").font(.headline)
                bar("发球轮", value:p.serve.won,maxValue:p.serve.total,note:p.serve.label,color:navy)
                bar("接发轮", value:p.receive.won,maxValue:p.receive.total,note:p.receive.label,color:gold)
                Divider()
                Text("拍次分布　蓝 · 得分　金 · 失分").font(.headline)
                ForEach(stages.indices,id:\.self) { j in
                    VStack(spacing: 3) {
                        bar(stages[j].0.rawValue,value:stages[j].1,maxValue:peak,note:"得 \(stages[j].1)",color:navy)
                        bar("",value:stages[j].2,maxValue:peak,note:"失 \(stages[j].2)",color:gold)
                    }
                }
                if let top = p.ranked(p.losses).first {
                    Text("训练重点").font(.headline)
                    Text("\(top.key.label) · \(top.value) 分。\(top.key.drill)").fixedSize(horizontal:false,vertical:true)
                }
            }
            let scenes = p.ranked(p.wins).map { ("得", $0.key.label,$0.value) } + p.ranked(p.losses).map { ("失",$0.key.label,$0.value) }
            for from in stride(from: 0,to: scenes.count,by: 16) {
                try page(names[i] + " · 得失分场景") {
                    ForEach(from..<min(from+16,scenes.count),id:\.self) { j in
                        HStack { Text(scenes[j].0).bold().foregroundStyle(scenes[j].0 == "得" ? navy : gold)
                            Text(scenes[j].1); Spacer(); Text("\(scenes[j].2) 分").monospacedDigit() }
                    }
                }
            }
        }
        context.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }
}

import SwiftUI

/// 判分只改变被确认的结果。连续逐球模式不要求先填得失分技术标签。
struct ScoringPane: View {
    @ObservedObject var model: StudioModel
    let back: () -> Void
    let analyze: () -> Void
    let export: () -> Void
    @State private var focusedID: UUID?
    @State private var batchIDs = Set<UUID>()
    @State private var confirmBatch = false
    @State private var filter: Filter = .all

    private enum Filter: String, CaseIterable { case all = "待核对", proposed = "有建议", missing = "待判断" }
    private let ink = Color(red: 0.08, green: 0.18, blue: 0.28)
    private let teal = Color(red: 0.04, green: 0.40, blue: 0.33)
    private let amber = Color(red: 0.63, green: 0.33, blue: 0.02)

    var body: some View {
        let queue = model.scoringQueue
        let ready = queue.pending.allSatisfy { $0.isBoundaryConfirmed && model.scoreAdvice(for: $0) != nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: back) { Image(systemName: "chevron.left") }.buttonStyle(.plain).help("返回回合列表")
                Text(ready ? "判分汇总" : "确认回合").font(.headline)
                Spacer()
                Text("已勾选 \(queue.selected.count) 段").foregroundStyle(.secondary)
                Menu {
                    if !queue.confirmed.isEmpty {
                        Menu("回看已确认的球") {
                            ForEach(queue.confirmed) { clip in
                                if let award = model.scoreboard.award(for: clip) {
                                    Button("第 \(queue.number(for: clip.id)) 球 · " + name(award.winner)) {
                                        back()
                                        model.previewEnding(clip)
                                    }
                                }
                            }
                        }
                    }
                    if ready && !queue.pending.isEmpty {
                        Button("重新分析待判回合") { model.scoreSelectedRallies() }
                            .disabled(!model.canStartSelectedScoring)
                    }
                    Button("导出逐球标注（\(model.reviewedScoreLabels.count)）…") { model.exportScoreSamples() }
                        .disabled(model.reviewedScoreLabels.isEmpty || model.timelineEvents == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("导出逐球确认的标注，不含批量确认、视频或选手姓名")
            }
            Divider()
            if queue.selected.isEmpty {
                Text("请先在回合列表勾选需要判分的片段。")
                Button("选择回合",action:back)
            } else if !ready {
                preflight(queue)
            } else if let id = focusedID, let current = queue.pending.first(where: { $0.id == id }) {
                review(current, queue: queue)
            } else {
                summary(queue)
            }
        }
        .padding(12)
        .font(.callout)
        .frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
        .background(.white,in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.22)) }
        .controlSize(.small)
        .disabled(model.operation != nil)
        .onChange(of: model.scorePassFinished) { _,_ in focusedID = nil; filter = .all }
        .alert("确认所列判分？", isPresented: $confirmBatch) {
            Button("取消",role:.cancel) {}
            Button("确认 \(batchIDs.count) 球") { model.acceptScoreSuggestions(batchIDs); filter = .all }
        } message: {
            Text(batchDescription(queue) + "\n可按 ⌘Z 一次撤销。")
        }
    }

    private func batchDescription(_ queue: ScoringQueue) -> String {
        [MatchSide.left, .right].compactMap { side in
            let numbers = queue.pending.filter { batchIDs.contains($0.id) && model.suggestedRallyWinner($0) == side }
                .map { String(queue.number(for: $0.id)) }
            return numbers.isEmpty ? nil : name(side) + " 得分 · 第 " + numbers.joined(separator: "、") + " 球"
        }.joined(separator: "\n")
    }

    private func preflight(_ queue: ScoringQueue) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("已记分 \(queue.confirmed.count) 球 · 待判分 \(queue.pending.count) 球")
                .font(.subheadline.weight(.semibold))
            if !queue.nonPoints.isEmpty { Text("不计分 \(queue.nonPoints.count) 段，自动跳过。") }
            if queue.toConfirm > 0 {
                Text("继续会确认勾选范围内剩余 \(queue.toConfirm) 段的剪点。需要调整时请先返回回合列表。")
                    .foregroundStyle(amber).fixedSize(horizontal:false,vertical:true)
            }
            Text("只分析待判回合。保留剪点和已有比分，建议经确认后才计分。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button { model.scoreSelectedRallies() } label: {
                Label(queue.toConfirm > 0 ? "确认剪点并自动判分" : "开始自动判分", systemImage: "play.fill")
                    .frame(maxWidth:.infinity).padding(.vertical,4)
            }
            .buttonStyle(.borderedProminent).controlSize(.regular).disabled(!model.canStartSelectedScoring)
            Button("返回调整回合",action:back).buttonStyle(.link)
            Spacer()
        }
    }

    private func summary(_ queue: ScoringQueue) -> some View {
        let suggestions = queue.pending.filter { model.suggestedRallyWinner($0) != nil }
        let trusted = model.eligibleScoreSuggestions
        let remaining = queue.pending.filter { model.suggestedRallyWinner($0) == nil }
        let rows = filter == .proposed ? suggestions : filter == .missing ? remaining : queue.pending
        return VStack(alignment:.leading, spacing:9) {
            HStack {
                metric("已确认", queue.confirmed.count, teal)
                metric("有建议", suggestions.count, ink)
                metric("待判断", remaining.count, amber)
            }
            if !queue.confirmed.isEmpty {
                let left = queue.confirmed.count { model.scoreboard.award(for: $0)?.winner == .left }
                HStack {
                    Text("所选得分").foregroundStyle(.secondary)
                    Spacer()
                    Text(name(.left) + " " + String(left)).lineLimit(1)
                    Text("·")
                    Text(name(.right) + " " + String(queue.confirmed.count - left)).lineLimit(1)
                }.font(.caption.monospacedDigit())
            }
            if !queue.nonPoints.isEmpty { Text("另有 \(queue.nonPoints.count) 段不计分").font(.caption).foregroundStyle(.secondary) }
            if queue.pending.isEmpty {
                Label("所选回合已核对完成",systemImage:"checkmark.circle.fill").foregroundStyle(teal).font(.headline)
                Text("可以进入比赛分析或导出视频。得失分技术标签可稍后再补。")
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
                Spacer()
            } else {
                if !trusted.isEmpty {
                    Button {
                        batchIDs = Set(trusted.map(\.id))
                        confirmBatch = true
                    } label: {
                        Text("确认 \(trusted.count) 条一致建议").frame(maxWidth:.infinity)
                    }.help("仅限多项证据一致的建议")
                }
                Picker("筛选",selection:$filter) {
                    ForEach(Filter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { clip in
                            Button { open(clip) } label: {
                                HStack(spacing: 6) {
                                    Text("第 \(queue.number(for:clip.id)) 球").fontWeight(.medium)
                                    Text(sequenceTime(clip.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    if let winner = model.suggestedRallyWinner(clip) {
                                        Text(name(winner)).foregroundStyle(ink).lineLimit(1)
                                        if trusted.contains(where: { $0.id == clip.id }) {
                                            Image(systemName:"checkmark.seal").foregroundStyle(teal)
                                        }
                                    } else { Text("待判断").foregroundStyle(amber) }
                                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                                }
                                .padding(7).background(ink.opacity(0.045),in:RoundedRectangle(cornerRadius:5))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if rows.isEmpty { Text("该类已核对完成").padding().foregroundStyle(.secondary) }
                    }
                }
                Button { if let first = rows.first ?? queue.pending.first { open(first) } } label: {
                    Label("逐球核对",systemImage:"play.fill").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).controlSize(.regular)
            }
            Divider()
            HStack {
                Button("比赛分析", action:analyze)
                Spacer()
                Button("导出视频…",action:export).disabled(model.includedCount == 0)
            }
        }
    }

    private func metric(_ label: String, _ count: Int, _ color: Color) -> some View {
        VStack(spacing: 3) {
            Text(String(count)).font(.title2.bold().monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption)
        }.frame(maxWidth:.infinity).padding(.vertical,6).background(color.opacity(0.07),in:RoundedRectangle(cornerRadius:6))
    }

    private func name(_ side: MatchSide) -> String {
        side == .left ? model.scoreboard.leftName : model.scoreboard.rightName
    }

    private func open(_ clip: Rally) {
        focusedID = clip.id
        model.previewEnding(clip)
    }

    private func advance(_ clip: Rally) {
        model.pausePlayback()
        let remaining = model.scoringQueue
        let matches = remaining.pending.filter { item in
            filter == .all || (model.suggestedRallyWinner(item) != nil) == (filter == .proposed)
        }
        let number = remaining.number(for: clip.id)
        if let next = matches.first(where: { remaining.number(for: $0.id) > number }) ?? matches.first, next.id != clip.id {
            open(next)
        } else {
            focusedID = nil
            filter = .all
        }
    }

    private func review(_ clip: Rally, queue: ScoringQueue) -> some View {
        let suggestion = model.suggestedRallyWinner(clip)
        return ScrollView {
            VStack(alignment: .leading,spacing:12) {
                HStack {
                    Text("第 \(queue.number(for:clip.id)) 球").font(.headline)
                    Text("第 \(model.selectedGameNumber(at:clip.start)) 局").foregroundStyle(.secondary)
                    Spacer()
                    Text("剩余 \(queue.pending.count) 球").foregroundStyle(ink)
                }
                if let hint = model.scoreAdvice(for:clip) {
                    Text(suggestion.map { "建议 " + name($0) + " 得分" } ?? "请人工判断")
                        .font(.headline).foregroundStyle(suggestion == nil ? amber : teal)
                    Text(hint.sourceWinner != nil && hint.visual != nil && suggestion == nil ? "原片比分与球路判断不一致，请人工确认。" : hint.reason).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Button("回看末板") { model.previewEnding(clip) }
                        Button("播放整球") { model.preview(clip) }
                    }
                }
                Text("确认得分方").font(.caption.weight(.semibold))
                HStack {
                    ForEach([MatchSide.left,.right],id:\.self) { side in
                        Button {
                            model.markWinner(side,for:clip)
                            advance(clip)
                        } label: {
                            Text(name(side) + " +1").fontWeight(.semibold).lineLimit(1)
                                .frame(maxWidth:.infinity).padding(.vertical,4)
                        }.buttonStyle(.borderedProminent).tint(suggestion == side ? teal : ink)
                    }
                }
                HStack {
                    Menu("不计分") {
                        Button("重发球") { model.markServiceLet(clip); advance(clip) }
                        Button("非比赛片段") { model.setNonPoint(clip,ignored:true); advance(clip) }
                    }.fixedSize()
                    Spacer()
                    Button("跳过") { advance(clip) }
                }
                Divider()
                Button("返回汇总") { model.pausePlayback(); focusedID = nil; filter = .all }.buttonStyle(.link)
                Text("判分后自动进入下一球。⌘Z 撤销，技术标签可稍后补。").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

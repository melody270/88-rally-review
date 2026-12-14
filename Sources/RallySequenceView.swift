import SwiftUI

/// Shared by the timeline, the sequence diagram and the legend.
struct TimelineEventMark: View {
    let kind: TimelineEvent.Kind
    var status: TimelineEvent.Status = .observed
    var side: MatchSide?
    var size: CGFloat = 10

    var tint: Color {
        if status == .excluded { return .secondary }
        switch kind {
        case .boundaryCheck, .toss, .serve, .serviceLet: return Color(red: 0.57, green: 0.39, blue: 0.02)
        case .crossing: return Color(red: 0.10, green: 0.46, blue: 0.26)
        case .swing: return Color(red: 0.50, green: 0.23, blue: 0.70)
        case .racketSound, .strike: return Color(red: 0.74, green: 0.15, blue: 0.22)
        case .bounceSound, .bounce: return Color(red: 0.11, green: 0.36, blue: 0.71)
        case .tableExit, .net, .long, .doubleBounce, .start, .end:
            return Color(red: 0.23, green: 0.28, blue: 0.34)
        case .activity, .pause, .impact, .softImpact, .unknownSound:
            return Color(red: 0.39, green: 0.45, blue: 0.52)
        }
    }

    private var symbol: String {
        switch status {
        case .inferred: return "diamond"
        case .uncertain: return "questionmark.circle"
        case .excluded: return "xmark.circle"
        case .observed: break
        }
        switch kind {
        case .toss: return "arrow.up"
        case .serve: return "play.fill"
        case .serviceLet: return "arrow.clockwise"
        case .crossing:
            switch side {
            case .left: return "arrow.right"
            case .right: return "arrow.left"
            case nil: return "arrow.left.and.right"
            }
        case .strike: return "burst.fill"
        case .swing: return "figure.table.tennis"
        case .boundaryCheck: return "scissors"
        case .racketSound, .bounceSound, .unknownSound: return "waveform"
        case .bounce: return "circle.bottomhalf.filled"
        case .tableExit, .net, .long, .doubleBounce: return "stop.fill"
        case .activity: return "circle.fill"
        case .pause: return "pause.fill"
        case .impact, .softImpact: return "waveform"
        case .start, .end: return "circle.fill" // Displayed as brackets in body.
        }
    }

    var body: some View {
        Group {
            if status == .inferred && (kind == .start || kind == .end || (kind == .crossing && side != nil)) {
                ZStack {
                    Image(systemName: "diamond").font(.system(size: size + 3, weight: .regular))
                    Text(kind == .start ? "[" : kind == .end ? "]" : side == .left ? "→" : "←")
                        .font(.system(size: size * 0.66, weight: .semibold, design: .monospaced))
                }
            } else if kind == .bounce && status == .observed {
                VStack(spacing: 1.5) {
                    Circle().frame(width: size * 0.45, height: size * 0.45)
                    Capsule().frame(width: size * 0.8, height: 1.2)
                }
            } else if status == .observed && (kind == .start || kind == .end) {
                Text(kind == .start ? "[" : "]").monospaced()
            } else {
                Image(systemName: symbol)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(tint)
        .opacity(kind == .softImpact && status == .observed ? 0.65 : 1)
        .accessibilityHidden(true)
    }
}

struct TimelineEventLegendButton: View {
    @State private var isShowing = false

    var body: some View {
        Button { isShowing.toggle() } label: {
            Label("图例", systemImage: "list.bullet.rectangle")
        }
        .fixedSize()
        .help("查看事件颜色、方向和状态")
        .accessibilityLabel("关键事件图例")
        .popover(isPresented: $isShowing) {
            TimelineEventLegend()
        }
    }
}

struct TimelineEventLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("关键事件图例").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    item(.toss, "抛球")
                    item(.serve, "发球")
                    item(.serviceLet, "重发球")
                }
                HStack(spacing: 14) {
                    item(.crossing, "过网")
                    item(.strike, "击球")
                    item(.bounce, "落台")
                }
                HStack(spacing: 14) {
                    item(.tableExit, "结束线索")
                    item(.start, "回合开始")
                    item(.end, "回合结束")
                }
                HStack(spacing: 14) {
                    item(.swing, "挥拍")
                    item(.racketSound, "击球声")
                    item(.bounceSound, "落台声")
                }
                HStack(spacing: 14) {
                    item(.activity, "双方活动")
                    item(.pause, "活动减弱")
                    item(.impact, "声音峰值")
                }
            }
            Text("过网箭头表示画面里的飞行方向。结束线索包括出台、下网、出界和二跳。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("事件状态").font(.subheadline.weight(.semibold))
            HStack(spacing: 12) {
                item(.activity, "检测")
                item(.activity, "推断", status: .inferred)
                item(.activity, "存疑", status: .uncertain)
                item(.activity, "排除", status: .excluded)
            }
            Text("存疑保留事件颜色，排除统一用灰色叉号。时间轴上的数字可点开查看重叠事件。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(14)
        .frame(width: 315, alignment: .leading)
    }

    private func item(_ kind: TimelineEvent.Kind, _ title: String,
                      status: TimelineEvent.Status = .observed) -> some View {
        HStack(spacing: 3) {
            TimelineEventMark(kind: kind, status: status, side: kind == .crossing ? .left : nil, size: 12)
                .frame(width: 16)
            Text(title).fixedSize()
        }
    }
}

/// The diagram stays beside the player so seeking and reviewing evidence share the same video clock.
struct RallySequenceView: View {
    @ObservedObject var model: StudioModel
    let rally: Rally
    let close: () -> Void

    @State private var sequenceIndex = 0
    @State private var selected: Row.ID?
    @State private var showOtherEvents = false
    private let ink = Color(red: 0.08, green: 0.2, blue: 0.33)
    private let teal = Color(red: 0, green: 0.39, blue: 0.39)
    private let amber = Color(red: 0.64, green: 0.31, blue: 0.03)

    private struct Row: Identifiable {
        enum ID: Hashable {
            case event(TimelineEvent.Key)
            case decision(Int)
        }
        let id: ID
        let time: Double
        var event: TimelineEvent?
        var decision: RallyDecision?
    }

    var body: some View {
        let matches = model.matchingSequences(for: rally)
        let summary = matches.indices.contains(sequenceIndex) ? matches[sequenceIndex] : matches.first
        let events = model.timelineEvents ?? []
        let rows = diagramRows(summary, events: events)
        let hidden = rows.filter { $0.event?.status == .uncertain || $0.event?.status == .excluded }
        let visible = showOtherEvents ? rows : rows.filter { $0.event?.status != .uncertain && $0.event?.status != .excluded }
        return VStack(spacing: 0) {
            navigation
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let review = model.pointSequence(for: rally) { strokeOverview(review) }
                        overview(summary, matches: matches)
                        if model.timelineEvents == nil {
                            Text("扫描当前分析范围后，可以对照原片查看逐项依据。")
                            Button("扫描关键事件") { model.requestTimelineEvents() }
                                .disabled(model.operation != nil || model.rangeStart != nil)
                        } else {
                            HStack {
                                if !hidden.isEmpty {
                                    Toggle("显示存疑和排除事件（\(hidden.count)）", isOn: $showOtherEvents)
                                        .toggleStyle(.checkbox)
                                }
                                Spacer(minLength: 4)
                                TimelineEventLegendButton()
                            }
                            if visible.isEmpty {
                                Text("当前范围没有可显示的事件。").foregroundStyle(.secondary)
                            } else {
                                laneHeader
                                VStack(spacing: 0) {
                                    ForEach(visible) { row in
                                        VStack(alignment: .leading, spacing: 0) {
                                            rowButton(row, decisive: summary?.qualification)
                                            if selected == row.id {
                                                detail(row, events: events, reader: reader)
                                            }
                                        }
                                        .id(row.id)
                                    }
                                }
                            }
                        }
                    }
                    .padding(13)
                }
                .onChange(of: sequenceIndex) { _, _ in selected = nil }
                .onChange(of: model.timelineEvents) { _, _ in
                    if let selected, !visible.contains(where: { $0.id == selected }) { self.selected = nil }
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.2)))
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            Button(action: close) { Image(systemName: "chevron.left") }
                .accessibilityLabel("返回回合列表").help("返回回合列表")
            Text("事件顺序图").font(.headline)
            Spacer()
            let previous = model.adjacentRally(offset: -1)
            let next = model.adjacentRally(offset: 1)
            Button { if let previous { model.select(previous) } } label: { Image(systemName: "chevron.up") }
                .disabled(previous == nil).accessibilityLabel("上一球").help("上一球")
            Menu {
                ForEach(Array(model.visibleRallies.enumerated()), id: \.element.id) { index, clip in
                    Button("第\(index + 1)球 · " + sequenceTime(clip.start)) { model.select(clip) }
                }
            } label: {
                Text("第\((model.visibleRallies.firstIndex { $0.id == rally.id } ?? 0) + 1)球")
            }.fixedSize()
            Button { if let next { model.select(next) } } label: { Image(systemName: "chevron.down") }
                .disabled(next == nil).accessibilityLabel("下一球").help("下一球")
        }.padding(12)
    }

    private func diagramRows(_ summary: RallyExplanation?, events: [TimelineEvent]) -> [Row] {
        var decisions = summary?.decisions ?? model.rejectedSequences(for: rally).flatMap { $0.decisions ?? [] }
        if let join = rally.reconstruction?.continuation { decisions.append(join) }
        decisions += rally.reconstruction?.endingReview ?? []
        let range = min(rally.start, summary?.proposedRange?.start ?? rally.start)...max(rally.end, summary?.proposedRange?.end ?? rally.end)
        var keys = Set(decisions.flatMap(\.sources))
        for event in events where range.contains(event.time) { keys.formUnion(event.sources) }
        var rows = events.filter { range.contains($0.time) || keys.contains($0.id) }
            .map { Row(id: .event($0.id), time: $0.time, event: $0) }
        rows += decisions.enumerated().map { Row(id: .decision($0.offset), time: $0.element.time, decision: $0.element) }
        return rows.sorted { $0.time < $1.time }
    }

    private func strokeOverview(_ review: PointSequence.Review) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("逐板还原").font(.headline)
                Spacer()
                if model.scoreboard.isConfirmed(rally) {
                    Text("保留人工结果").foregroundStyle(.secondary)
                } else if let winner = model.suggestedRallyWinner(rally) {
                    Text("建议 " + (winner == .left ? model.scoreboard.leftName : model.scoreboard.rightName) + " 得分")
                        .foregroundStyle(teal).bold()
                } else {
                    Text("待核对").foregroundStyle(amber)
                }
            }
            if !review.shots.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    GridRow { Text("板次"); Text("击球"); Text("过网"); Text("落台") }
                        .foregroundStyle(.secondary)
                    ForEach(Array(review.shots.enumerated()), id: \.offset) { index, shot in
                        GridRow {
                            Text("\(index + 1) · " + (shot.side == .left ? "左" : "右"))
                            stamp(shot.hit)
                            if let block = shot.block {
                                Button("网区折返") { model.seek(to: block) }.buttonStyle(.link)
                            } else { stamp(shot.crossing) }
                            stamp(shot.landing)
                        }
                    }
                }.monospacedDigit()
                Text("按画面左右标注 · 点击时间回看 · — 表示缺少观测").foregroundStyle(.secondary)
            }
            if model.hasConflictingWinnerSuggestion(for: rally) {
                Text("判分依据存在冲突，需核对。").foregroundStyle(amber)
            } else if let ending = review.ending, let prior = rally.reviewSuggestion?.winnerEnd, prior != ending.winner {
                Text("末段和逐板判断冲突，需核对。").foregroundStyle(amber)
            } else {
                Text(review.reason).fixedSize(horizontal: false, vertical: true)
            }
            if let ending = review.ending {
                Button("回看末板 · " + sequenceTime(ending.time)) {
                    model.previewTimelineRange(.init(start: max(rally.start,ending.time-1.2),
                                                     end: min(rally.end,ending.time+0.65)))
                }
            }
        }.font(.caption).frame(maxWidth: .infinity,alignment: .leading)
            .padding(10).background(teal.opacity(0.07),in: RoundedRectangle(cornerRadius:6))
    }

    @ViewBuilder private func stamp(_ time: Double?) -> some View {
        if let time {
            Button(sequenceTime(time)) { model.seek(to: time) }.buttonStyle(.link).fixedSize()
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func overview(_ summary: RallyExplanation?, matches: [RallyExplanation]) -> some View {
        HStack {
            Text("当前剪点").foregroundStyle(.secondary)
            Button(sequenceTime(rally.start)) { model.seek(to: rally.start) }
            Text("–")
            Button(sequenceTime(rally.end)) { model.seek(to: rally.end) }
        }.monospacedDigit()
        if model.scoreboard.isServiceLet(rally) {
            Text("已标记重发，本段不计分。")
        } else if model.scoreboard.isNonPoint(rally) {
            Text("本段已标记为不计分。")
        } else if let award = model.scoreboard.award(for: rally) {
            Text((award.winner == .left ? model.scoreboard.leftName : model.scoreboard.rightName) +
                 (award.automatic ? " 得分待确认" : " 得分已确认"))
        }
        if rally.timingEdited || rally.isBoundaryConfirmed {
            Text(rally.timingEdited ? "剪点经过人工调整。" : "剪点已人工确认。").foregroundStyle(.secondary)
        }
        if let saved = rally.reconstruction {
            if let ending = saved.endingReview?.last {
                Button("上次结束估计 · " + sequenceTime(ending.time)) { model.seek(to: ending.time) }
                Text(ending.detail).foregroundStyle(amber).fixedSize(horizontal: false, vertical: true)
            }
            if let join = saved.continuation {
                Button("上次接续位置 · " + sequenceTime(join.time)) { model.seek(to: join.time) }
                Text(join.detail).foregroundStyle(amber).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("上次剪辑依据") {
                VStack(alignment: .leading, spacing: 5) {
                    let checkedPlay = (saved.requiresReview == true || rally.softAudioRecovery == true) ? model.observedPlay(for: rally) : nil
                    Text(model.hasVerifiedServiceStart(rally) ? ServiceStartRepair.exchangeSummary :
                        checkedPlay?.rawValue ?? saved.existence).bold()
                    if let range = saved.proposedRange {
                        Text("初始建议 " + sequenceTime(range.start) + " – " + sequenceTime(range.end))
                    }
                    ForEach(Array((saved.transitions + (saved.cutNotes ?? [])).enumerated()), id: \.offset) { _, note in
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !rally.detectedImpacts.isEmpty {
            DisclosureGroup("片段记录的声音峰值（\(rally.detectedImpacts.count)）") {
                ForEach(rally.detectedImpacts.indices, id: \.self) { index in
                    let time = rally.detectedImpacts[index]
                    Button(sequenceTime(time)) { model.seek(to: time) }.buttonStyle(.link)
                }
            }
        }
        if matches.count > 1 {
            Picker("重叠的交手", selection: $sequenceIndex) {
                ForEach(matches.indices, id: \.self) { index in
                    Text(sequenceTime(matches[index].first) + " – " + sequenceTime(matches[index].last)).tag(index)
                }
            }
            Text("当前剪点覆盖多段交手，请检查是否需要拆分。").foregroundStyle(amber)
        }
        if let summary, let basis = summary.qualification {
            VStack(alignment: .leading, spacing: 5) {
                Text("当前成段依据 · " + basis.title).font(.headline)
                Text(basis.detail).fixedSize(horizontal: false, vertical: true)
                Text("起点 · " + summary.start + "　终点 · " + summary.end).font(.caption)
                if !model.scoreboard.isReviewed(rally) { Text(summary.outcome).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            if summary.first < rally.start || summary.last > rally.end {
                Text("交手证据延伸到剪点外。点击图中「剪点外」事件核对边界。").foregroundStyle(amber)
            }
        } else if model.timelineEvents != nil {
            Text("当前事件未独立组成这段回合。可对照已有剪点、声音和未通过的判定。")
                .foregroundStyle(amber)
        }
    }

    private var laneHeader: some View {
        HStack {
            Text("原片时间").frame(width: 66, alignment: .leading)
            Text("画面左侧")
            Spacer()
            Text("画面右侧")
        }.font(.caption.bold()).foregroundStyle(.secondary)
    }

    private func rowButton(_ row: Row, decisive: RallyDecision?) -> some View {
        Button {
            selected = selected == row.id ? nil : row.id
            model.seek(to: row.time)
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(sequenceTime(row.time)).font(.caption.monospacedDigit())
                    if row.time < rally.start || row.time > rally.end {
                        Text("剪点外").font(.caption2).foregroundStyle(amber)
                    }
                }.frame(width: 66, alignment: .leading)
                if let event = row.event {
                    let key = decisive?.sources.contains(event.id) == true
                    eventLane(event, key: key)
                } else if let step = row.decision {
                    Label(step == decisive ? "判为回合 · " + step.title : step.title,
                          systemImage: step == decisive ? "checkmark.seal.fill" : "arrow.turn.down.right")
                        .font(.callout.bold()).foregroundStyle(step == decisive ? teal : ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 3).frame(minHeight: 35)
            .background(selected == row.id ? Color.blue.opacity(0.12) : row.decision != nil ? teal.opacity(0.07) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(row.event?.observationReason ?? row.decision?.detail ?? "")
    }

    private func eventLane(_ event: TimelineEvent, key: Bool) -> some View {
        let mark = TimelineEventMark(kind: event.kind, status: event.status, side: event.side, size: 11)
        let color = mark.tint
        let crossing = event.kind == .crossing
        return ZStack {
            GeometryReader { geometry in
                let w = geometry.size.width, y = geometry.size.height / 2
                Path { path in
                    for x in [CGFloat(5), w - 5] {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: y * 2))
                    }
                }.stroke(ink.opacity(0.22), lineWidth: 1)
                if crossing, let side = event.side {
                    let start: CGFloat = side == .left ? 5 : w - 5
                    let end = w - start
                    Path { path in
                        path.move(to: CGPoint(x: start, y: y))
                        path.addLine(to: CGPoint(x: end, y: y))
                    }.stroke(color, style: StrokeStyle(lineWidth: key ? 2 : 1.3, dash: event.status == .inferred ? [4, 3] : []))
                    Image(systemName: side == .left ? "arrowtriangle.right.fill" : "arrowtriangle.left.fill")
                        .font(.system(size: 11)).foregroundStyle(color).position(x: end, y: y)
                }
            }
            HStack(spacing: 3) {
                if key { Text("依据").font(.caption2.bold()).foregroundStyle(teal) }
                mark
                Text(event.title).strikethrough(event.status == .excluded)
            }
            .font(.caption).foregroundStyle(color)
            .padding(.horizontal, 5).background(Color.white)
            .frame(maxWidth: .infinity, alignment: crossing || event.side == nil ? .center : event.side == .left ? .leading : .trailing)
            .padding(.horizontal, 12)
        }.frame(height: 35)
    }

    private func detail(_ row: Row, events: [TimelineEvent], reader: ScrollViewProxy) -> some View {
        let sources = row.event?.sources ?? row.decision?.sources ?? []
        return VStack(alignment: .leading, spacing: 7) {
            Text(row.event?.observationReason ?? row.decision?.detail ?? "")
                .fixedSize(horizontal: false, vertical: true)
            if let span = row.event?.continuity {
                Text("扩大观察区的活动时段 " + sequenceTime(span.lowerBound) + " – " + sequenceTime(span.upperBound))
            }
            if let interval = row.event?.interval {
                Text("可能时段 " + sequenceTime(interval.lowerBound) + " – " + sequenceTime(interval.upperBound))
                    .monospacedDigit()
            }
            ForEach(sources, id: \.self) { key in
                if let event = events.first(where: { $0.id == key }) {
                    Button(sequenceTime(key.time) + "  " + event.title + event.sideLabel) {
                        selected = .event(key)
                        showOtherEvents = true
                        model.seek(to: key.time)
                        DispatchQueue.main.async { reader.scrollTo(Row.ID.event(key), anchor: .center) }
                    }.buttonStyle(.link)
                }
            }
            if let event = row.event, model.canReviewEvent(event) {
                HStack {
                    Button("保留") { model.reviewEvent(event, decision: .retain) }
                    Button("排除") { model.reviewEvent(event, decision: .exclude) }
                    Button("恢复自动判断") { model.reviewEvent(event, decision: nil) }
                }.disabled(model.operation != nil)
            }
        }
        .font(.caption)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.045), in: RoundedRectangle(cornerRadius: 5))
    }
}

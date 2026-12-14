import Foundation

@main struct PointSequenceSmoke {
    typealias Event = TimelineEvent
    static let table = TableCorners(points: [[0.1,0.4], [0.1,0.8], [0.9,0.8], [0.9,0.4]].map {
        CGPoint(x: $0[0], y: $0[1])
    }, frameAspect: 1.6, ends: .firstAndThird).layout!
    static func main() throws {
        let muted = Event(time: 1.3, kind: .bounce, side: .left)
        let rejected = Event(time: 1.5, kind: .crossing, side: .right)
        let inferred = Event(time: 1.9, kind: .strike, status: .inferred)
        let contact = ContactReview(range: .init(start: 1, end: 3),
            swings: [.init(time: 1.8, side: .left, strength: 0.7)], peaks: [])
        let track = [1.0,1.04,1.08,1.4,1.44,1.48,1.98,2.02,2.06,2.10].map {
            BallSample(time: $0, point: .init(x: 0.5,y: 0.45))
        }
        let evidence = PointSequence.collect(table: table, scopes: [.init(start: 1,end: 2),.init(start: 2,end: 3)],
            raw: [inferred,rejected,muted], tracks: [track], contacts: [contact], decisions: [rejected.id: .exclude],
            lets: [.init(start: 2.2,end: 2.6)])
        precondition(evidence.count == 3 && evidence[0].tracks.count == 2 && evidence[1].tracks.count == 1)
        precondition(evidence[0].events.map(\.kind) == [.bounce,.swing] && evidence[0].rejected.first?.id == rejected.id)
        precondition(evidence[1].events.isEmpty && evidence[2].tracks.isEmpty)
        let passes = [Event(time: 1.1, kind: .swing, side: .left),
                      Event(time: 1.3, kind: .crossing, side: .left),
                      Event(time: 1.48, kind: .bounce, side: .right),
                      Event(time: 1.63, kind: .swing, side: .right),
                      Event(time: 1.9, kind: .crossing, side: .right)]
        let segment = PointSequence.Evidence(range: .init(start: 0,end: 4), table: table, events: passes, tracks: [], rejected: [])
        let groups = PointSequence.exchanges(segment, gap: 1.7)
        precondition(groups.count == 1 && groups[0].supported && groups[0].shots.map(\.side) == [.left,.right])
        precondition(groups[0].shots[0].landing == 1.48 && groups[0].shots[1].landing == nil)
        let two = PointSequence.exchanges(.init(range:.init(start:0,end:8), table:table,
            events: passes + passes.map { Event(time:$0.time+4, kind:$0.kind, side:$0.side) }, tracks:[],rejected:[]), gap:1.7)
        let old = Rally(start: 0,end: 7,score: 1,impulseCount: 2)
        func cut(_ clips: [Rally], _ fixed:[Rally] = [], _ skip:[AnalysisRange] = []) -> [Rally] {
            PointSequence.cuts(clips, exchanges:two,locked:fixed,reviewed:skip,gap:1.7,tail:1.2)
        }
        let split = cut([old])
        precondition(split.count == 2 && split[0].end <= split[1].start && split[1].id == old.id)
        precondition(cut([old], [old]) == [old])
        var annotated = old
        annotated.serverOverride = .right
        precondition(cut([annotated]) == [annotated])
        annotated.serverOverride = nil
        annotated.included = false
        precondition(cut([annotated]).allSatisfy { !$0.included })
        precondition(cut([]).count == 2 && cut([],[],[.init(start:0,end:3)]).count == 1)
        precondition(cut(split) == split)
        let query = PointSequence.Analysis([segment],gap:1.7).review(old)
        precondition(query.ending == nil)
        let net = PointSequence.Review(shots:groups[0].shots,ending:.init(kind:.net,time:2,hitter:.right),reason:"折返",conflict:false)
        precondition(net.resolving(nil) == .left && net.resolving(.right) == nil)
        let clipped = Rally(start:0,end:1.6,score:0,impulseCount:1)
        precondition(PointSequence.Analysis([segment],gap:1.7).review(clipped).resolving(.right) == nil)
        for t in [1.58, 1.75] {
            var stream = passes
            stream.append(Event(time:t, kind:.bounce, side:.right))
            if t < 1.63 { stream[2] = Event(time:1.35,kind:.bounce,side:.right) }
            let signals = PointSequence.Evidence(range:.init(start:0,end:4), table:table,
                events:stream.sorted(by:Event.chronological),tracks:[],rejected:[])
            precondition(PointSequence.Analysis([signals],gap:1.7).review(old).conflict)
        }
        print("PASS 4 末板冲突、未见结局和跨剪点弃权")
        print("PASS 3 合并拆分、补球、已核对范围、重复执行与人工保护")
        print("PASS 2 静音往返、击球方、缺落台不补造")
        print("PASS 1 分局、重发球、断轨、静音挥拍、人工排除、拒绝循环推断")
    }
}

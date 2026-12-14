import Foundation

@main
struct ContactReviewSmoke {
    static func main() {
        let swing = SwingDetector.Swing(time: 1.0, side: .right, strength: 0.75)
        let contact = ContactAudio.Peak(time: 1.04, kind: .racket, strength: 0.7, confidence: 0.62)
        let bounce = TimelineEvent(time: 1.31, kind: .bounce, side: .left)
        let sound = ContactAudio.Peak(time: 1.33, kind: .table, strength: 0.8, confidence: 0.67)
        let noise = ContactAudio.Peak(time: 1.76, kind: .unknown, strength: 0.9, confidence: 0)
        let scope = AnalysisRange(start: 0, end: 2)
        let review = ContactReview(range: scope, swings: [swing], peaks: [contact, sound, noise])
        let events = review.events(visual: [bounce], decisions: [:])
        precondition(events.map(\.kind) == [.swing, .racketSound, .bounceSound, .unknownSound])
        precondition(events[1].side == .right && events[1].sources == [events[0].id])
        precondition(events[2].side == .left && events[2].sources == [bounce.id])
        precondition(events[3].status == .uncertain)
        let excluded = review.events(visual: [bounce], decisions: [events[0].id: .exclude, bounce.id: .exclude])
        precondition(excluded[0].status == .excluded && excluded[1].status == .uncertain && excluded[2].status == .uncertain)
        let silent = ContactReview(range: scope, swings: [swing], peaks: []).events(visual: [], decisions: [:])
        precondition(silent.count == 1 && silent[0].kind == .swing && silent[0].status == .uncertain)
        let again = ContactAudio.Peak(time: 1.09, kind: .racket, strength: 0.7, confidence: 0.62)
        let pairing = ContactReview(range: scope, swings: [swing], peaks: [contact, again])
        let strike = TimelineEvent(time: 1.09, kind: .strike, side: .right)
        let first = pairing.events(visual: [strike], decisions: [:])
        precondition(first.count { $0.kind == .racketSound && $0.status == .observed } == 1)
        let key = first[1].reviewKey
        let reassigned = pairing.events(visual: [], decisions: [key: .exclude])
        precondition(reassigned[1].status == .excluded && reassigned[2].status == .observed)
        let removed = pairing.events(visual: [], decisions: [key: .exclude, first[0].id: .exclude])
        precondition(removed[1].status == .excluded && removed[0].status == .excluded)

        let update = ContactReview(range: .init(start: 1.02, end: 1.2), swings: [], peaks: [contact])
        let joined = ContactReview.replacing([review], with: [update], gameStarts: [0])
        precondition(joined.count == 1 && joined[0].peaks.count == 3 && joined[0].swings.count == 1)
        let split = ContactReview.replacing([review], with: [update], gameStarts: [0,1.02])
        precondition(split.count == 2 && split[0].peaks.isEmpty && split[1].swings.isEmpty)

        func exchange(_ t: Double) -> [TimelineEvent] {
            [TimelineEvent(time: t, kind: .swing, side: .left, status: .uncertain),
             TimelineEvent(time: t + 0.15, kind: .crossing, side: .left),
             TimelineEvent(time: t + 0.6, kind: .crossing, side: .right)]
        }
        func clip(_ start: Double, _ end: Double) -> Rally {
            Rally(start: start, end: end, score: 1, impulseCount: 3)
        }
        func checks(_ events: [TimelineEvent], _ clips: [Rally]) -> [TimelineEvent] {
            ContactBoundaries.hints(events: events, ranges: [.init(start: 0, end: 8)], rallies: clips, gap: 1.7)
        }
        let a = exchange(1), b = exchange(5)
        precondition(checks(a + b, [clip(0,7)]).count == 1)
        precondition(checks(a, [clip(0,1.3)]).first?.time == 1.3)
        precondition(checks(a, [clip(0,1.3),clip(1.3,2)]).first?.reason.contains("误切") == true)
        precondition(checks(a, [clip(1.4,2)]).first?.reason.contains("截头") == true)
        precondition(checks(a, []).first?.reason.contains("漏球") == true)
        precondition(checks(a, [clip(0,2)]).isEmpty && checks(events, []).isEmpty)
        precondition(checks([a[0],a[1]], []).isEmpty)
        precondition(ContactBoundaries.hints(events: a, ranges: [.init(start: 0,end: 1.4),.init(start: 1.4,end: 2)],
                                             rallies: [], gap: 1.7).isEmpty)
        print("PASS: 挥拍与触球分离、球声类别、噪声、排除和无声")
    }
}

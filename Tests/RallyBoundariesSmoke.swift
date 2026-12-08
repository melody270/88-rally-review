import Foundation

@main
struct RallyBoundariesSmoke {
    static func main() {
        checkMarkedOpening()
        checkInterruptedExchange()
        checkSilentContinuation()
        checkRecoveredLeadIn()
        checkSeparateServes()
        checkPreparation()
        checkForegroundObstruction()
        checkAlignedContacts()
        checkReviewedExchange()
        print("PASS: marked openings, continuous play, separate serves, preparation, aligned contacts, and reviewed exchanges")
    }

    private static func checkMarkedOpening() {
        let later = rally(10, 12, hits: [11, 11.4])
        let scope = AnalysisRange(start: 0, end: 30)
        let motion = samples(upTo: 12) { time in
            (2.8...4.2).contains(time) ? (0.05, 0.09) : (0.01, 0.04)
        }
        let crossing = signal(3.2, .crossing, .left)
        let hits = [3.45, 3.7][...]
        let recovered = PointDetector.keepMarkedOpening([later], at: 0.6, scope: scope,
                                                        signals: [crossing], players: motion, impacts: hits)
        precondition(recovered.count == 2 && recovered[1] == later)
        precondition(recovered[0].start < 0.6 && recovered[0].end > 4.2)
        precondition(!recovered[0].included && recovered[0].softAudioRecovery == true)
        precondition(PointDetector.keepMarkedOpening([later], at: 0.6, scope: scope, signals: [],
                                                     players: motion, impacts: hits) == [later])
    }

    private static func checkInterruptedExchange() {
        let first = rally(1.2, 4.8, hits: [3.1, 4.0])
        let second = rally(5.7, 8.3, hits: [6.1, 7.5])
        let motion = samples(upTo: 9) { _ in (0.065, 0.11) }
        let crossings = [signal(2, .serve, .left), signal(4.85, .crossing, .left),
                         signal(5.25, .crossing, .right), signal(5.65, .crossing, .left)]
        let joined = PointDetector.joinInterruptedExchangeCuts([first, second], signals: crossings, movement: motion)
        precondition(joined.count == 1 && joined[0].start == first.start && joined[0].end == second.end)
        precondition(joined[0].detectedImpacts == first.detectedImpacts + second.detectedImpacts)
        let separate = PointDetector.joinInterruptedExchangeCuts([first, second],
            signals: crossings + [signal(5.0, .serve, .right)], movement: motion)
        precondition(separate == [first, second])
    }

    private static func checkSeparateServes() {
        var clip = rally(1, 12, hits: [2.4, 3.1, 4.2, 5.2, 7.5, 8.5, 10.5])
        clip.motionEnd = 10.9
        let signals = [signal(2.25, .serve, .left), signal(2.65, .crossing, .left),
                       signal(5.1, .crossing, .right), signal(8.7, .crossing, .left),
                       signal(9.1, .finish)]
        let pause = samples(upTo: 12) { time in
            (5.8...7.8).contains(time) ? (0.04, 0.07) : (0.12, 0.10)
        }
        let split = PointDetector.splitExchangesAtReset([clip], signals: signals, movement: pause)
        precondition(split.count == 2 && split[0].end < split[1].start && split[1].id != clip.id)
        precondition(split[0].impulseCount == 4 && split[1].impulseCount == 3)
        let continuous = samples(upTo: 12) { _ in (0.12, 0.10) }
        precondition(PointDetector.splitExchangesAtReset([clip], signals: signals, movement: continuous) == [clip])
    }

    private static func checkSilentContinuation() {
        let clip = rally(1.2, 5.0, hits: [2.0, 3.9])
        let scope = AnalysisRange(start: 0, end: 12)
        let motion = samples(upTo: 8) { _ in (0.08, 0.12) }
        let passes = [signal(2.1, .serve, .left), signal(4.6, .crossing, .left),
                      signal(4.95, .crossing, .right), signal(5.35, .crossing, .left),
                      signal(5.7, .crossing, .left)]
        let recovered = PointDetector.recoverExchangeTails([clip], scope: scope, signals: passes, movement: motion)
        precondition(recovered.count == 1 && recovered[0].start == clip.start && recovered[0].end > 6.6)
        precondition(recovered[0].detectedImpacts == clip.detectedImpacts)
        let restarted = passes + [signal(5.1, .serve, .left)]
        precondition(PointDetector.recoverExchangeTails([clip], scope: scope, signals: restarted, movement: motion) == [clip])
    }

    private static func checkRecoveredLeadIn() {
        let previous = rally(1, 4, hits: [2.2, 3.5])
        var late = rally(9, 15, hits: [13.9])
        late.motionEnd = 14.3
        late.softAudioRecovery = true
        let clips = [previous, late]
        let scope = AnalysisRange(start: 0, end: 20)
        let crossings = [signal(6.65, .crossing, .right), signal(7.45, .crossing, .left),
                         signal(8.14, .crossing, .right)]
        let continuous = samples(upTo: 15) { _ in (0.06, 0.13) }
        let recovered = PointDetector.restoreMotionLeadIns(clips, scope: scope, signals: crossings, movement: continuous)
        precondition(recovered.count == 2 && recovered[0] == previous)
        precondition(abs(recovered[1].start - 6.2) < 0.01 && recovered[1].id == late.id && recovered[1].end == late.end)
        let waiting = samples(upTo: 15) { time in
            time < 8.24 ? (0.06, 0.13) : (0.01, 0.03)
        }
        precondition(PointDetector.restoreMotionLeadIns(clips, scope: scope, signals: crossings, movement: waiting) == clips)
        let nextServe = crossings + [signal(8.55, .serve, .left)]
        precondition(PointDetector.restoreMotionLeadIns(clips, scope: scope, signals: nextServe, movement: continuous) == clips)
    }

    private static func checkAlignedContacts() {
        let impacts = [2.0, 2.16, 3.5]
        let exchange = samples(upTo: 5) { time in
            (1.8...2.3).contains(time) || (3.3...3.7).contains(time) ? (0.13, 0.13) : (0.01, 0.02)
        }
        let retrieval = samples(upTo: 5) { time in
            (1.8...2.3).contains(time) ? (0.13, 0.13) : (0.02, 0.13)
        }
        precondition(PointDetector.hasAlignedContacts(impacts, movement: exchange, players: exchange))
        precondition(!PointDetector.hasAlignedContacts(impacts, movement: exchange, players: retrieval))
        precondition(!PointDetector.hasAlignedContacts([2.0, 2.16], movement: exchange, players: exchange))
    }

    private static func checkPreparation() {
        var waiting = rally(1, 6, hits: [4.7, 4.9])
        waiting.softAudioRecovery = true
        let exchange = rally(6, 11, hits: [7.3, 7.8, 8.2])
        let motion = samples(upTo: 11) { time in time < 6 ? (0.04, 0.09) : (0.09, 0.13) }
        let passes = [signal(3.8, .crossing, .left), signal(7.9, .crossing, .right)]
        precondition(PointDetector.discardPreparationOnly([waiting, exchange], signals: passes, players: motion) == [exchange])
        let earlierPlay = passes + [signal(4.8, .crossing, .left)]
        precondition(PointDetector.discardPreparationOnly([waiting, exchange], signals: earlierPlay,
                                                          players: motion) == [waiting, exchange])
    }

    private static func checkReviewedExchange() {
        var reviewed = rally(11.0, 16.2, hits: [11.7, 12.5, 13.5, 14.5])
        reviewed.boundariesConfirmed = true
        var repeated = rally(8.3, 18.0, hits: [8.9, 9.5, 11.72, 12.46, 13.5, 14.5, 16.7])
        repeated.motionEnd = 17.3
        precondition(repeated.repeatsReviewedExchange(reviewed))
        var shifted = rally(11.8, 17.6, hits: [12.0, 13.0, 16.3])
        shifted.motionEnd = 16.9
        precondition(shifted.repeatsReviewedExchange(reviewed))
        repeated.motionEnd = 18.0
        precondition(repeated.repeatsReviewedExchange(reviewed))
        let newServe = rally(15.8, 21.0, hits: [17.3, 18.1, 19.4])
        precondition(!newServe.repeatsReviewedExchange(reviewed))
        reviewed.boundariesConfirmed = false
        precondition(!repeated.repeatsReviewedExchange(reviewed))
    }

    private static func checkForegroundObstruction() {
        var clip = rally(1, 7, hits: [2.3, 3.15])
        clip.motionEnd = 6
        let motion = samples(upTo: 7) { time in
            (1.15...1.65).contains(time) ? (0.52, 0.01) : (0.015, 0.12)
        }
        precondition(PointDetector.hasObstructedExchange(clip, movement: motion))
        let corroborated = motion.map { sample in
            abs(sample.time - 2.3) > 0.12 ? sample : PlayerMotion(time: sample.time, near: 0.07, far: 0.12)
        }
        precondition(!PointDetector.hasObstructedExchange(clip, movement: corroborated))
    }

    private static func samples(upTo end: Double, levels: (Double) -> (Double, Double)) -> [PlayerMotion] {
        stride(from: 0.0, through: end, by: 0.08).map { time in
            let (near, far) = levels(time)
            return PlayerMotion(time: time, near: near, far: far)
        }
    }

    private static func rally(_ start: Double, _ end: Double, hits: [Double]) -> Rally {
        Rally(start: start, end: end, score: 0, impulseCount: hits.count, lastImpact: hits.last,
              detectedImpacts: hits)
    }

    private static func signal(_ time: Double, _ kind: RallySignal.Kind, _ side: MatchSide? = nil) -> RallySignal {
        RallySignal(time: time, kind: kind, fromSide: side)
    }
}

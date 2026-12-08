import Foundation

@main
struct RallyBoundariesSmoke {
    static func main() {
        checkMarkedOpening()
        checkInterruptedExchange()
        checkSeparateServes()
        print("PASS: marked opening, continuous play, and separate serves")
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

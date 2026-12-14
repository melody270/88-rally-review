import Foundation

@main
struct BallLandingSmoke {
    static func main() throws {
        let table = TableCorners(points: [
            CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5),
            CGPoint(x: 0.9, y: 0.8), CGPoint(x: 0.1, y: 0.8)
        ], frameAspect: 16.0 / 9).layout!
        let track = (-8...8).map { i in
            BallSample(time: 100 + Double(i) / 30,
                       point: CGPoint(x: 0.7 + Double(i) * 0.018, y: 0.63 - Double(abs(i)) * 0.025))
        }
        let detected = try BallLanding.fuse([], tracks: [track], table: table)
        precondition(detected.count == 1 && detected[0].status == .observed && detected[0].side == .right)
        precondition(abs(detected[0].time - 100) < 0.001)
        for label in ["BlurBall", "原规则", "TT3D"] { precondition(detected[0].reason.contains(label)) }

        precondition(detected[0].supplementalLanding == true)
        let incoming = TimelineEvent(time: 99.5, kind: .crossing, side: .left)
        let first = TimelineEvent(time: 99.7, kind: .bounce, side: .right)
        let review = RallyReconstruction.evaluate([incoming, first, detected[0]],
            scopes: [AnalysisRange(start: 99, end: 101)], gap: 1.7, decisions: [detected[0].id: .retain])
        let reason = review.events.first { $0.id == detected[0].id }!.reason
        precondition(reason.contains("人工保留") && reason.contains("TT3D") && reason.contains("二跳"))

        let audio = TimelineEvent(time: 100, kind: .impact, reason: "声音")
        for status in TimelineEvent.Status.allCases {
            let original = TimelineEvent(time: 100.03, kind: .bounce, side: .right, status: status,
                                         reason: "人工复核", sources: [audio.id])
            let fused = try BallLanding.fuse([audio, original], tracks: [track], table: table)
            precondition(fused.count == 2 && fused[0] == audio)
            var augmented = original
            augmented.reason = fused[1].reason
            precondition(augmented == fused[1] && augmented.reason.hasPrefix(original.reason))
            precondition(augmented.reason.contains("TT3D") && augmented.reason.contains("原规则"))
            let repeated = try BallLanding.fuse(fused, tracks: [track], table: table)
            precondition(repeated == fused)
        }

        let close = [
            TimelineEvent(time: 99.95, kind: .bounce, side: .right),
            TimelineEvent(time: 100.01, kind: .bounce, side: .right, status: .excluded),
            TimelineEvent(time: 100, kind: .bounce, side: .left)
        ]
        let near = try BallLanding.fuse(close, tracks: [track], table: table)
        precondition(near.count == 3 && near[0] == close[0] && near[1] == close[2])
        precondition(near[2].id == close[1].id && near[2].status == .excluded && near[2].reason.contains("BlurBall"))

        let broken = track.filter { abs($0.time - 100) > 0.08 }
        let separated = [Array(track.prefix(8)), Array(track.suffix(9))]
        let offTable = track.map { BallSample(time: $0.time, point: CGPoint(x: $0.point.x, y: $0.point.y - 0.3)) }
        for tracks in [[broken], separated, [offTable]] {
            let unchanged = try BallLanding.fuse([audio], tracks: tracks, table: table)
            precondition(unchanged == [audio])
        }

        func bounce(_ time: Double, _ side: MatchSide) -> TimelineEvent {
            TimelineEvent(time: time, kind: .bounce, side: side)
        }
        let singles = BallLanding.merge(rule: [bounce(1, .left), bounce(2, .left)],
                                         tt3d: [bounce(1.02, .right), bounce(2.12, .left)])
        precondition(singles.count == 4 && singles.allSatisfy { $0.status == .uncertain })
        precondition(singles[0].reason.contains("原规则") && singles[1].reason.contains("TT3D"))
        let nearest = BallLanding.merge(rule: [bounce(1, .right), bounce(1.13, .right)],
                                         tt3d: [bounce(1.066, .right)])
        precondition(nearest.map(\.status) == [.uncertain, .observed])
        print("PASS: BlurBall 原规则、TT3D、近邻一对一匹配、断轨、台外过滤、人工状态及重复扫描")
    }
}

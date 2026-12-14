import Foundation

@main
struct BallTimingSmoke {
    static func main() {
        func sample(_ time: Double, _ x: Double) -> BallSample {
            BallSample(time: time, point: .init(x: x, y: 0.5))
        }
        let run = [sample(1.013, 0.15), sample(1.046, 0.20), sample(1.112, 0.30), sample(1.145, 0.35)]
        let missing = BallTrail.visible(in: [run], at: 1.079)
        precondition(abs(missing.last!.x - 0.25) < 0.00001, "漏检时黄圈仍停在前一帧")
        precondition(BallTrail.visible(in: [run], at: 1.196).isEmpty, "长断轨保留旧球位")
        precondition(BallTrail.visible(in: [Array(run.prefix(2)),Array(run.suffix(2))], at: 1.09).isEmpty)
        precondition(BallTrail.visible(in: [run], at: 1.013).last == run.first!.point)
        precondition(BallTrail.visible(in: [run], at: 1.112).last == run[2].point)
        let ticks = BallTrail.ticks(in: [run], start: 1, end: 1.3, step: 1.0/30)
        precondition(ticks.first == 1 && ticks.allSatisfy { $0 < 1.3 })
        precondition(zip(ticks,ticks.dropFirst()).allSatisfy { $0 < $1 })
        precondition(run.allSatisfy { ticks.contains($0.time) })
        precondition(ticks.contains { abs($0 - 1.079) < 0.001 })
        let jumped = [sample(2, 0.1), sample(2.066, 0.82)]
        precondition(BallTrail.visible(in: [jumped], at: 2.04).isEmpty)
        precondition(BallTrail.visible(in: [jumped], at: 2.066).count == 1)
        let fast = [sample(3.014,0.1),sample(3.031,0.15),sample(3.047,0.17)]
        let stamps = BallTrail.ticks(in: [fast], start: 3, end: 3.05, step: 1.0/60)
        precondition(fast.allSatisfy { stamps.contains($0.time) })
        precondition(BallTrail.visible(in: [fast], at: 3.02, frameStep: 1.0/60).last == fast[0].point)
        print("PASS: 缺帧不滞留、选段隔离、保留观测坐标")
    }
}

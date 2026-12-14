import Foundation

@main struct FinalStrokeSmoke {
    static func main() {
        let table = TableCorners(points: [CGPoint(x: 0.3, y: 0.46), CGPoint(x: 0.3, y: 0.54),
                                           CGPoint(x: 0.7, y: 0.54), CGPoint(x: 0.7, y: 0.46)],
                                 frameAspect: 1.6, ends: .firstAndThird).layout!
        let clip = Rally(start: 0, end: 3, score: 0, impulseCount: 0)
        typealias Path = [(Double, Double)]
        func samples(_ path: Path, at start: Double = 1) -> [BallSample] {
            path.enumerated().map { i, point in
                BallSample(time: start + Double(i) * 0.05,
                           point: CGPoint(x: 0.5 + point.0 * 0.4, y: 0.5 + point.1 * 0.64))
            }
        }
        func winner(_ path: Path, later: Path = []) -> MatchSide? {
            FinalStrokeDetector.detect(tracks: [samples(path), samples(later, at: 2.4)],
                                       table: table, clip: clip)?.winner
        }
        let out: Path = [(-0.3,-0.15), (-0.14,-0.16), (0,-0.15), (0.14,-0.12),
                         (0.27,-0.08), (0.4,-0.03), (0.53,0.04), (0.66,0.14)]
        precondition(winner(out) == .right)
        precondition(winner(out.map { (-$0.0, $0.1) }) == .left)
        precondition(winner(Array(out.dropLast())) == nil)
        let bounce: Path = [(-0.3,-0.12), (-0.15,-0.14), (0,-0.12), (0.14,-0.07),
                            (0.25,0), (0.4,-0.08), (0.55,-0.1), (0.7,-0.08)]
        precondition(winner(bounce) == nil)
        let deep = bounce + [(0.85,-0.03), (1.03,0.02)]
        precondition(winner(deep) == .left)
        let otherEnd = [samples([(-0.3, 0)], at: 2.4)]
        precondition(FinalStrokeDetector.detect(tracks: [samples(deep)], table: table, clip: clip, context: otherEnd) == nil)
        precondition(FinalStrokeDetector.detect(tracks: [], table: table, clip: clip, context: [samples(deep)]) == nil)
        precondition(winner(deep, later: [(-0.3,0)]) == nil)
        precondition(winner(bounce + [(0.8,0.01), (0.9,0.14)]) == .left)
        let net: Path = [(-0.48,-0.11), (-0.33,-0.1), (-0.18,-0.08), (-0.04,-0.04),
                         (-0.06,-0.06), (-0.09,-0.05), (-0.11,-0.02), (-0.14,0),
                         (-0.16,-0.02), (-0.18,-0.03), (-0.2,-0.01)]
        precondition(winner(net) == .right)
        precondition(winner(net, later: [(-0.35,-0.13), (-0.18,-0.14), (0.04,-0.12)]) == .right)
        precondition(winner(net, later: [(-0.4,-0.12), (-0.1,-0.15), (0.2,-0.1), (0.05,-0.12)]) == nil)
        let own: Path = [(0.55,-0.09), (0.42,-0.06), (0.28,0), (0.22,-0.04), (0.16,-0.06)]
        precondition(winner(bounce + own) == .left)
        precondition(winner(own) == nil)
        precondition(winner(bounce + [(0.75,-0.04), (0.78,0), (0.81,-0.03)]) == nil)
        precondition(FinalStrokeDetector.detect(tracks: [samples(Array(out.prefix(4))),
            samples(Array(out.suffix(4)), at: 2)], table: table, clip: clip) == nil)
        print("FinalStrokeSmoke passed")
    }
}

import Foundation

@main
struct SwingSmoke {
    typealias Pose = ServeActivityDetector.Pose
    typealias Frame = ServeActivityDetector.Frame

    static func pose(_ step: Double, side: MatchSide, shift: Double = 0, turned: Bool = false) -> Pose {
        let direction = side == .left ? 1.0 : -1.0
        let x = (side == .left ? 0.2 : 0.8) + shift
        func joint(_ offset: Double, _ y: Double) -> ServeActivityDetector.Joint {
            .init(x: x + offset * direction, y: y, confidence: 0.9)
        }
        return Pose(neck: joint(0, 0.35), root: joint(turned ? 0.04 : -0.02, 0.53),
                    rightWrist: joint(0.02 + 0.08 * step, 0.49 - 0.06 * step),
                    rightElbow: joint(0.04 * step, 0.45 - 0.03 * step))
    }

    static func main() async throws {
        let table = TableCorners(points: [
            CGPoint(x: 0.30, y: 0.50), CGPoint(x: 0.48, y: 0.56),
            CGPoint(x: 0.83, y: 0.47), CGPoint(x: 0.63, y: 0.44)
        ], frameAspect: 16.0 / 9)
        let bounds = SwingDetector.bounds(for: table.layout!)!
        precondition(bounds.nearOnLeft && bounds.near.minX == 0 && bounds.far.maxX == 1)
        precondition(SwingDetector.bounds(for: table.rotated(1).layout!) == nil)
        func samples(_ build: (Double) -> (Pose, Pose)) -> [Frame] {
            (0...4).map { i in
                let (near, far) = build(Double(i) / 4)
                return Frame(time: Double(i) / 15, near: near, far: far)
            }
        }
        func none(_ build: (Double) -> (Pose, Pose)) {
            precondition(SwingDetector.detect(samples(build), bounds: bounds).isEmpty)
        }
        none { _ in (Pose(), Pose()) }
        none { t in (pose(0, side: .left), pose(0, side: .right, shift: t * 0.04)) }
        none { t in (pose(1 - t, side: .left), pose(t, side: .right, turned: true)) }
        let frames = samples { t in (pose(t, side: .left), pose(t, side: .right)) }
        let swings = SwingDetector.detect(frames, bounds: bounds)
        precondition(swings.count == 2 && Set(swings.map(\.side)) == [.left, .right])
        precondition(swings.allSatisfy { $0.strength > 0 && $0.strength <= 1 })
        precondition(SwingDetector.detect([frames[0], frames[1], frames[4]], bounds: bounds).isEmpty)
        let empty = try await SwingDetector.scan(URL(fileURLWithPath: "/unused"), scopes: [],
                                                 table: table.layout!, turns: 0) { _ in }
        precondition(empty.isEmpty)
        print("PASS: 边界裁剪、空段、缺姿态、静止、平移、转身、反向、左右挥拍和跨段隔离")

        // 参数为 1547 项目副本，可选第 2 个参数为从第 68 秒截取的 7 秒无声片段。
        guard CommandLine.arguments.count > 1 else { return }
        struct Project: Decodable { let source: URL; let table: TableCorners }
        let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let expected: [(Double, MatchSide)] = [(70.38, .left), (71.09, .right), (71.68, .left),
                                               (72.30, .right), (72.94, .left), (73.50, .right)]
        func check(_ video: URL, offset: Double) async throws {
            let scope = AnalysisRange(start: 68.5 - offset, end: 74.5 - offset)
            let actions = try await SwingDetector.scan(video, scopes: [scope], table: project.table.layout!, turns: 0) { _ in }
            for action in actions { print(action.time + offset, action.side.rawValue, action.strength) }
            precondition(actions.count == expected.count)
            for (action, label) in zip(actions, expected) {
                precondition(action.side == label.1 && abs(action.time + offset - label.0) <= 0.22)
            }
        }
        try await check(project.source, offset: 0)
        if CommandLine.arguments.count > 2 {
            try await check(URL(fileURLWithPath: CommandLine.arguments[2]), offset: 68)
        }
        print("PASS: 1547 第七回合挥拍侧别与时序")
    }
}

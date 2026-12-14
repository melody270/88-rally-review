import Foundation
import simd

@main
struct BallFlightSmoke {
    @MainActor static func main() async throws {
        // Independent pinhole camera, principal point at centre, focal length = frame width.
        let aspect = 16.0 / 9
        func pixel(_ p: SIMD3<Double>) -> CGPoint {
            let depth = 5 - 0.8 * p.y - 0.6 * p.z
            return CGPoint(x: 0.5 + p.x / depth, y: 0.5 + aspect * (0.6 * p.y - 0.8 * p.z) / depth)
        }
        let corners = [pixel([-1.37,-0.7625,0]), pixel([-1.37,0.7625,0]),
                       pixel([1.37,0.7625,0]), pixel([1.37,-0.7625,0])]
        func position(_ dt: Double) -> SIMD3<Double> {
            let flight = dt < 0 ? dt : dt * 0.9
            return [0.52 + 5 * flight, -0.12 + 0.45 * flight,
                    0.02 + 2.7 * abs(dt) * (dt < 0 ? 1 : 0.85) - 4.905 * dt * dt]
        }
        let track = (-9...6).map { i -> BallSample in
            let dt = Double(i) / 30
            return BallSample(time: 2 + dt, point: pixel(position(dt)))
        }
        let bounce = TimelineEvent(time: 2, kind: .bounce, side: .right)
        for points in [corners, Array(corners.reversed()), Array(corners.dropFirst()) + [corners[0]]] {
            let table = TableCorners(points: points, frameAspect: aspect).layout!
            let shots = BallFlight.reconstruct(table: table, tracks: [track], events: [bounce])
            precondition(shots.count == 1)
            let shot = shots[0]
            precondition(distance(shot.contact, position(0)) < 0.001)
            precondition(shot.arc.count > 10 && shot.ball(at: 1.95) != nil)
            precondition(distance(shot.ball(at: 1.95)!, position(-0.05)) < 0.01)
            precondition(shot.ball(at: 3) == nil)
            let sparse = BallFlight.reconstruct(table: table, tracks: [Array(track.prefix(10)), Array(track.suffix(6))], events: [bounce])
            precondition(sparse.count == 1 && sparse[0].arc.isEmpty)
            var excluded = bounce
            excluded.status = .excluded
            precondition(BallFlight.reconstruct(table: table, tracks: [track], events: [excluded]).isEmpty)
        }
        let flat = TableCorners(points: [.init(x: 0.1, y: 0.25), .init(x: 0.1, y: 0.75),
                                         .init(x: 0.9, y: 0.75), .init(x: 0.9, y: 0.25)], frameAspect: aspect).layout!
        let planar = BallFlight.reconstruct(table: flat, tracks: [track], events: [bounce])
        precondition(planar.count == 1 && planar[0].arc.isEmpty)
        let missing = track.filter { abs($0.time - 2) > 0.1 }
        precondition(BallFlight.reconstruct(table: flat, tracks: [missing], events: [bounce]).isEmpty)
        let arrive = (0..<3).map { i in
            BallFlight.Sample(time: 1 + Double(i) * 0.05, point: [0.6 + Double(i)*0.2, 0, 0.25])
        }
        let leave = (0..<3).map { i in
            BallFlight.Sample(time: 1.35 + Double(i) * 0.05, point: [1 - Double(i)*0.2, 0, 0.25])
        }
        let bridge = BallFlight.Replay.bridge(arrive,leave)
        precondition(!bridge.isEmpty && bridge.allSatisfy { $0.estimated })
        precondition(BallFlight.Replay.bridge(arrive,leave.map {
            .init(time: $0.time + 1, point: $0.point)
        }).isEmpty)
        precondition(BallFlight.Replay.bridge(arrive,leave.map {
            .init(time: $0.time, point: [-$0.point.x,0,0.25])
        }).isEmpty)
        print("PASS: 合成相机、落点与飞行、台角顺序、分段与排除")
        if let path = CommandLine.arguments.dropFirst().first {
            struct Scan: Decodable {
                let table: TableCorners
                let turns: Int
                let events: [TimelineEvent]
                let ballTracks: [[BallSample]]
            }
            struct Saved: Decodable { struct Edit: Decodable {let rallies:[Rally]}; let timelineEventScan: Scan; let edit: Edit; let source: URL }
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let scan = saved.timelineEventScan
            let shots = BallFlight.reconstruct(table: scan.table.rotated(scan.turns).layout!, tracks: scan.ballTracks, events: scan.events)
            let sequence = BallFlight.Replay(table: scan.table.rotated(scan.turns).layout!, tracks: scan.ballTracks, events: scan.events, rallies: saved.edit.rallies)
            print("衔接段",sequence.paths.filter { $0.first?.estimated == true }.map { $0[0].time })
            for seq in sequence.paths {
                for (u,v) in zip(seq,seq.dropFirst()) { precondition(v.time > u.time && v.time-u.time <= 0.15) }
            }
            print("原片落点", shots.count, "可拟合球路", shots.count { !$0.arc.isEmpty })
            precondition(!shots.isEmpty && shots.contains { !$0.arc.isEmpty })
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let copy = dir.appendingPathComponent("review.rallyproject")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
            let model = StudioModel(recoveryURL: dir.appendingPathComponent("recovery.rallyproject"))
            model.openProject(copy)
            for _ in 0..<300 where model.operation != nil { try await Task.sleep(for: .milliseconds(50)) }
            precondition(model.operation == nil && model.showingEditor && model.hasBallTracks)
            let clips = model.rallies, board = model.scoreboard
            let initial = model.position
            // 1547 的四段独立目视参考，首个落台至最后一次落台，按原片时间检查显示覆盖率。
            if saved.source.lastPathComponent == "1547_raw.MP4" {
                for (a,b) in [(621,665),(849,905),(1077,1130),(2114,2198)] {
                    var previous = 0, current = 0, inferred = 0
                    for frame in a...b {
                        let t = Double(frame) / 30 + 0.033
                        if shots.contains(where: { $0.ball(at:t) != nil }) { previous += 1 }
                        model.seek(to: t)
                        let window = model.visibleFlights
                        if window.ball != nil {
                            current += 1
                            if window.paths.contains(where: { $0[0].estimated && $0[0].time <= t && t <= $0.last!.time }) {
                                inferred += 1
                            }
                        }
                    }
                    print(a,b,"原有/连续/其中估算衔接/总采样",previous,current,inferred,b-a+1)
                    precondition(current >= previous)
                }
                model.seek(to: 71.12)
                precondition(model.visibleFlights.ball != nil)
                precondition(model.visibleFlights.paths.contains { $0.first?.estimated == true })
                model.seek(to: initial)
            }
            guard let flight = model.visibleFlights.contacts.first(where: { $0.ball(at: model.position) != nil }),
                  let event = model.timelineEvents?.first(where: { $0.kind == .bounce && $0.time == flight.time }) else {
                fatalError("测试项目需停在含有可拟合球路的回合内")
            }
            model.seek(to: flight.time)
            precondition(!model.previewBallTrail.isEmpty && model.visibleFlights.contacts.contains { $0.time == flight.time })
            model.reviewEvent(event, decision: .exclude)
            precondition(!model.visibleFlights.contacts.contains { $0.time == flight.time })
            model.reviewEvent(event, decision: nil)
            precondition(model.visibleFlights.contacts.contains { $0.time == flight.time })
            precondition(clips == model.rallies && board == model.scoreboard)
            print("PASS: 旧项目重开、时间同步、落台排除及恢复、剪点和比分保护")
        }
    }
}

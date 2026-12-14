import Foundation

/// 仅使用侧视画面的实测球心。坐标按球台长轴投影，以台长为单位，向右、向下为正。
enum FinalStrokeDetector {
    struct Finding: Sendable {
        let winner: MatchSide
        let time: Double
        let reason: String
    }

    private struct Dot {
        let time: Double
        let x: Double
        let y: Double
        let onTable: Bool

        func follows(_ other: Dot) -> Bool {
            let dt = time - other.time
            return dt > 0 && dt <= 0.105 && hypot(x - other.x, y - other.y) <= 0.04 + 6 * dt
        }
    }

    static func detect(tracks: [[BallSample]], table: TableLayout, clip: Rally,
                       context: [[BallSample]] = []) -> Finding? {
        guard let centre = table.sideViewNetCentre, table.length > 0 else { return nil }
        let floor = table.points.map { table.tableVerticalChange(from: centre, to: $0) / table.length }.max() ?? 0
        let runs = project(tracks, table: table, centre: centre, clip: clip)
        // 局部放大可能裁掉接球者。全画幅球心仅能否决结论，不能构成局部命中。
        let evidence = runs + project(context, table: table, centre: centre, clip: clip)
        for run in runs.reversed() where run.count >= 6 {
            for i in (3..<run.count).reversed() {
                let net = netFailure(run, i)
                let own = ownBounce(run, i)
                let candidate = net ?? own ?? exit(run, i, floor: floor)
                guard let candidate else { continue }
                let p = run[i]
                let wideExit = net == nil && own == nil && p.y <= floor + 0.025
                if wideExit && clip.end - p.time < 0.40 { return nil }
                guard !hasReturn(in: evidence, after: p, wideExit: wideExit, net: net != nil) else { return nil }
                return candidate
            }
        }
        return nil
    }

    private static func project(_ tracks: [[BallSample]], table: TableLayout, centre: CGPoint, clip: Rally) -> [[Dot]] {
        var runs: [[Dot]] = []
        for track in tracks {
            var run: [Dot] = []
            for sample in track where sample.time >= max(clip.start, clip.end - 5) && sample.time <= clip.end {
                let dot = Dot(time: sample.time,
                              x: table.travel(from: centre, to: sample.point) / table.length,
                              y: table.tableVerticalChange(from: centre, to: sample.point) / table.length,
                              onTable: table.contains(sample.point, margin: table.length * 0.022))
                if let last = run.last, !dot.follows(last) {
                    if !run.isEmpty { runs.append(run) }
                    run = []
                }
                run.append(dot)
            }
            if !run.isEmpty { runs.append(run) }
        }
        runs.sort { $0[0].time < $1[0].time }
        return runs
    }

    private static func hasReturn(in runs: [[Dot]], after p: Dot, wideExit: Bool, net: Bool) -> Bool {
        let sign = p.x > 0 ? 1.0 : -1.0
        var directions = Set<MatchSide>()
        for run in runs {
            let later = run.drop(while: { $0.time <= p.time + 0.12 })
            // 只见球飞出画面，后续即使仅有一帧对侧球心也应否决。
            if wideExit && later.contains(where: { $0.x * sign < 0 }) { return true }
            for (a, b) in zip(later, later.dropFirst()) {
                let dx = b.x - a.x
                guard abs(dx) > 1.35 * (b.time - a.time), abs(b.x) < 0.5 else { continue }
                // 下网后停顿再回送允许单向过网。立即回击或再次往返应弃权。
                if !net || b.time - p.time < 0.65 { return true }
                directions.insert(dx > 0 ? .right : .left)
            }
        }
        return directions.count > 1
    }

    private static func netFailure(_ run: [Dot], _ i: Int) -> Finding? {
        let p = run[i]
        guard abs(p.x) < 0.22, abs(p.y) < 0.105 else { return nil }
        let before = run[..<i].drop(while: { $0.time < p.time - 0.30 })
        let after = run[(i + 1)...].prefix { $0.time <= p.time + 0.60 }
        guard let start = before.first, let last = after.last, last.time - p.time >= 0.25 else { return nil }
        let sign = start.x < p.x ? 1.0 : -1.0
        guard (p.x - start.x) * sign > 0.20, start.x * sign < -0.19,
              p.x * sign < 0.11, before.allSatisfy({ ($0.x - p.x) * sign <= 0.01 }),
              after.allSatisfy({ ($0.x - p.x) * sign <= 0.025 }),
              (last.x - p.x) * sign < -0.085,
              (last.x - p.x) * sign > -0.40,
              after.contains(where: { $0.onTable && $0.x * sign < -0.03 }),
              after.allSatisfy({ abs($0.y) < 0.25 }) else { return nil }
        // 急停、反弹并留在原侧。正常回击的加速离网或单独一次发球首跳均不采信。
        let slow = abs(last.x - p.x) / (last.time - p.time)
        guard slow < 0.68, slow < 0.6 * abs(p.x - start.x) / (p.time - start.time) else { return nil }
        return Finding(winner: sign > 0 ? .right : .left, time: p.time, reason: "回球在网区急停折返，随后落回击球侧。")
    }

    // 己台首跳只有在同一条球迹中先看到对方来球、落台和触拍换向才成立，排除发球与连续小跳。
    private static func ownBounce(_ run: [Dot], _ i: Int) -> Finding? {
        let p = run[i]
        guard p.onTable, abs(p.x) > 0.20, i + 2 < run.count,
              run[i - 2].y < p.y - 0.03, run[i + 2].y < p.y - 0.03,
              p.y > run[i - 1].y, p.y >= run[i + 1].y else { return nil }
        let sign = p.x > 0 ? 1.0 : -1.0
        let approach = run[..<i].drop(while: { $0.time < p.time - 0.65 })
        guard let contact = approach.indices.max(by: { run[$0].x * sign < run[$1].x * sign }),
              i - contact >= 2, p.time - run[contact].time <= 0.25,
              (run[contact].x - p.x) * sign > 0.18,
              (p.x - run[i + 2].x) * sign > 0.07,
              let incoming = approach[..<contact].lastIndex(where: { $0.x * sign < -0.05 }),
              contact - incoming >= 4,
              ((incoming + 1)..<contact).contains(where: { j in
                  run[j].onTable && run[j].x * sign > 0.10 &&
                  run[j].y > run[contact].y + 0.03 && run[j].y > run[incoming].y + 0.03
              }) else { return nil }
        return Finding(winner: sign > 0 ? .left : .right, time: p.time, reason: "来球落台后触拍换向，回击先落在己方台面。")
    }

    private static func exit(_ run: [Dot], _ i: Int, floor: Double) -> Finding? {
        let p = run[i]
        guard abs(p.x) > 0.20, p.y > floor + 0.025 || abs(p.x) > 1.00 else { return nil }
        let sign = p.x > 0 ? 1.0 : -1.0
        let receiver: MatchSide = sign > 0 ? .right : .left
        var j = i
        while j > 0, p.time - run[j - 1].time <= 0.95, (run[j].x - run[j - 1].x) * sign >= -0.012 {
            j -= 1
        }
        guard i - j >= 5, run[j].x * sign < 0.40, abs(p.x - run[j].x) > 0.40 else { return nil }
        let path = run[j...i]
        let turns = path.indices.dropFirst().dropLast().filter { k in
            let a = run[k]
            guard a.onTable, a.x * sign > 0.025,
                  a.y >= run[k - 1].y, a.y >= run[k + 1].y else { return false }
            return path[..<k].suffix(3).contains { $0.y < a.y - 0.025 }
                && path[(k + 1)...].prefix(3).contains { $0.y < a.y - 0.025 }
        }
        if turns.count == 1, run[j].x * sign < 0.1 {
            return Finding(winner: receiver.opposite, time: p.time, reason: "来球落台反弹后继续飞离接球端。")
        }
        // 直出必须连续看到球从台面上方下降到台下，不能仅凭未检出落台。
        guard turns.isEmpty, p.y > floor + 0.025,
              let high = path.indices.min(by: { run[$0].y < run[$1].y }),
              run[high].y < -0.04, run[high].x * sign < 0.40,
              i - high >= 4, (high..<i).allSatisfy({ run[$0 + 1].y > run[$0].y - 0.003 }) else { return nil }
        return Finding(winner: receiver, time: p.time, reason: "球连续越过接球侧台面落到台下，未发生反弹。")
    }
}

import Foundation
import simd

// 球台中心为原点，x 指向右方选手，y 指向近侧边线，z 向上，单位米。
// 仅为回放估算。落台约束下拟合短时飞行，不参与事件识别或判分。
struct BallFlight: Sendable {
    typealias Point = SIMD3<Double>
    struct Sample: Sendable {
        let time: Double
        let point: Point
        var estimated = false
    }

    let time: Double
    let contact: Point
    let uncertain: Bool
    let arc: [Sample]

    func ball(at time: Double) -> Point? {
        guard let first = arc.first, let last = arc.last, first.time <= time, time <= last.time else { return nil }
        let index = arc.firstIndex(atOrAfter: time, by: \.time)
        if index == 0 { return first.point }
        let a = arc[index - 1], b = arc[index]
        return a.point + (b.point - a.point) * ((time - a.time) / (b.time - a.time))
    }

    static func reconstruct(table: TableLayout, tracks: [[BallSample]], events: [TimelineEvent]) -> [Self] {
        guard let camera = Camera(table) else { return [] }
        let hits = events.filter { $0.kind == .bounce && ($0.status == .observed || $0.status == .uncertain) }
            .sorted { $0.time < $1.time }
        var shots: [Self] = []
        for track in tracks {
            guard let first = track.first, let last = track.last else { continue }
            let start = hits.firstIndex(atOrAfter: first.time, by: \.time)
            for index in start..<hits.count {
                let hit = hits[index]
                if hit.time > last.time { break }
                let split = track.firstIndex(atOrAfter: hit.time, by: \.time)
                guard split < track.count else { continue }
                let next = track[split]
                var pixel = next.point
                if next.time > hit.time {
                    guard split > 0 else { continue }
                    let previous = track[split - 1]
                    let gap = next.time - previous.time
                    guard gap > 0, gap < 0.08 else { continue }
                    let ratio = (hit.time - previous.time) / gap
                    pixel = CGPoint(x: previous.point.x + (next.point.x - previous.point.x) * ratio,
                                    y: previous.point.y + (next.point.y - previous.point.y) * ratio)
                }
                guard let contact = camera.contact(pixel) else { continue }
                let low = index == 0 ? first.time : max(first.time, hits[index - 1].time)
                let high = index + 1 == hits.count ? last.time : min(last.time, hits[index + 1].time)
                var lower = split, upper = split
                // 两端遇到断轨、明显反向、相邻落台或超出局部窗口就停止。
                func continues(_ i: Int, _ j: Int, _ k: Int) -> Bool {
                    guard abs(track[i].time - hit.time) <= 0.38,
                          abs(track[i].time - track[j].time) < 0.08 else { return false }
                    let a = table.travel(from: track[i].point, to: track[j].point)
                    let b = table.travel(from: track[j].point, to: track[k].point)
                    return a * b >= 0 || min(abs(a), abs(b)) < table.length * 0.008
                }
                while lower > 0, track[lower - 1].time >= low,
                      continues(lower - 1, lower, min(lower + 1, split)) { lower -= 1 }
                while upper + 1 < track.count, track[upper + 1].time <= high,
                      continues(upper + 1, upper, max(upper - 1, split)) { upper += 1 }
                let arc = camera.fit(track[lower...upper], around: hit.time, contact: contact)
                shots.append(Self(time: hit.time, contact: contact, uncertain: hit.status == .uncertain, arc: arc))
            }
        }
        return shots
    }


    // 为逐帧回放沿相机射线估计球位。斜侧机位用相邻落台的球台横向位置
    // 约束深度，解决只播放局部弹道时，击球至下次落台之间整段消失的问题。
    // 当机位沿台长方向、射线病态或离落点太远时，只采用有支撑的弹道。
    struct Replay: Sendable {
        var contacts: [BallFlight] = []
        var paths: [[Sample]] = []

        init() {}

        init(table: TableLayout, tracks: [[BallSample]], events: [TimelineEvent], rallies: [Rally] = []) {
            guard let camera = Camera(table) else { return }
            for track in tracks {
                guard let first = track.first, let last = track.last else { continue }
                let local = events.filter { first.time <= $0.time && $0.time <= last.time }
                var anchors = BallFlight.reconstruct(table: table, tracks: [track], events: local)
                contacts += anchors
                guard !anchors.isEmpty else { continue }
                // 未形成正式落台事件的台面内下落转上升点，仅作可视化的横向约束。
                // 不展示为检测落点，不覆盖已排除或已确认的事件。
                // 事件状态机的推断只提供时间范围，不能替代画面中的几何约束。
                let marked = local.filter { $0.kind == .bounce && $0.status != .inferred }
                for i in track.indices.dropFirst().dropLast() {
                    let p = track[i], a = track[i-1], b = track[i+1]
                    guard b.time - a.time < 0.105, p.point.y > a.point.y, p.point.y >= b.point.y,
                          2*p.point.y - a.point.y - b.point.y > 0.007,
                          table.travel(from: a.point, to: p.point) * table.travel(from: p.point, to: b.point) > 0,
                          let contact = camera.contact(p.point),
                          !marked.contains(where: { abs($0.time - p.time) < 0.10 }) else { continue }
                    anchors.append(BallFlight(time: p.time, contact: contact, uncertain: true, arc: []))
                }
                anchors.sort { $0.time < $1.time }
                var path: [Sample] = []
                let firstPath = paths.count
                func finish() {
                    if path.count >= 3 {
                        if paths.count > firstPath, let previous = paths.last, let a = previous.last, let b = path.first,
                           b.time - a.time <= 0.46, b.time - a.time > 0.15,
                           rallies.contains(where: { !$0.excludedAsDuplicate && $0.start <= a.time && $0.end >= b.time }),
                           !marked.contains(where: { $0.time > a.time && $0.time < b.time }) {
                            let link = Self.bridge(previous, path)
                            if !link.isEmpty { paths.append(link) }
                        }
                        paths.append(path)
                    }
                    path = []
                }
                for sample in track {
                    let i = anchors.firstIndex(atOrAfter: sample.time, by: \.time)
                    let nearby = anchors[max(0,i-2)..<min(anchors.count,i+2)]
                    let before = nearby.last { $0.time <= sample.time }
                    let after = nearby.first { $0.time >= sample.time }
                    guard let anchor = nearby.min(by: { abs($0.time - sample.time) < abs($1.time - sample.time) }),
                          abs(anchor.time - sample.time) <= 0.8 else { finish(); continue }
                    let lateral: Double
                    // 两个支撑窗口相交时整段使用同一对锚点。避免跨过 0.8 秒阈值时横向跳变。
                    if let before, let after, after.time > before.time, after.time - before.time <= 1.6 {
                        let fraction = (sample.time - before.time) / (after.time - before.time)
                        lateral = before.contact.y + fraction * (after.contact.y - before.contact.y)
                    } else {
                        lateral = anchor.contact.y
                    }
                    let fitted = nearby.compactMap { $0.ball(at: sample.time) }.first
                    guard let point = camera.lift(sample.point, lateral: lateral) ?? fitted else { finish(); continue }
                    if let previous = path.last {
                        let dt = sample.time - previous.time
                        if dt <= 0 || dt > 0.15 || distance(previous.point, point) > 25 * dt { finish() }
                    }
                    path.append(Sample(time: sample.time, point: point))
                }
                finish()
            }
        }

        // 同一回合内，短暂遮挡前后的两条轨迹都明确指向同一端时，估计一次折返。
        // 连接段始终用虚线，不能用于落点检测、击球事件或计分。
        static func bridge(_ a: [Sample], _ b: [Sample]) -> [Sample] {
            guard a.count >= 3, b.count >= 3 else { return [] }
            let start = a[a.count-1], end = b[0]
            let gap = end.time - start.time
            guard gap > 0.15, gap <= 0.46 else { return [] }
            let incoming = (start.point - a[a.count-3].point) / (start.time - a[a.count-3].time)
            let outgoing = (b[2].point - end.point) / (b[2].time - end.time)
            guard incoming.x * outgoing.x < 0, abs(incoming.x) > 1.5, abs(outgoing.x) > 1.5,
                  abs(incoming.x) < 16, abs(outgoing.x) < 16 else { return [] }
            let turn = (end.point.x - start.point.x - outgoing.x * gap) / (incoming.x - outgoing.x)
            let x = start.point.x + turn * incoming.x
            guard turn > 0.012, gap - turn > 0.012, x * incoming.x > 0, (1.18...2.1).contains(abs(x)),
                  abs(start.point.y-end.point.y) < 0.85 else { return [] }
            let z1 = start.point.z + incoming.z * turn - 4.905 * turn * turn
            let z2 = end.point.z - outgoing.z * (gap-turn) - 4.905 * (gap-turn) * (gap-turn)
            let z = (z1 + z2) / 2
            guard (0.05...0.85).contains(z), abs(z1-z2) <= 0.35 else { return [] }
            let pivot = Point(x, start.point.y + (end.point.y-start.point.y) * turn / gap, z)
            var positions: [Sample] = []
            for (p,q,t,dt) in [(start.point,pivot,start.time,turn), (pivot,end.point,start.time+turn,gap-turn)] {
                let steps = Int(ceil(dt * 60))
                for i in 0..<steps {
                    let fraction = Double(i) / Double(steps)
                    var point = p + (q-p) * fraction
                    point.z += 4.905 * dt * dt * fraction * (1-fraction)
                    positions.append(Sample(time: t + dt * fraction, point: point, estimated: true))
                }
            }
            positions.append(Sample(time: end.time, point: end.point, estimated: true))
            return positions
        }

        func window(at time: Double, from lower: Double, to upper: Double) -> Window {
            let start = contacts.firstIndex(atOrAfter: lower, by: \.time)
            let visible = Array(contacts[start...].prefix { $0.time <= upper })
            var strokes: [[Sample]] = []
            let left = max(lower,time - 0.85), right = min(upper,time + 0.32)
            var index = 0, end = paths.count
            while index < end {
                let mid = (index + end) / 2
                if paths[mid].last!.time < left { index = mid + 1 } else { end = mid }
            }
            for path in paths[index...] {
                guard path[0].time <= right else { break }
                let a = path.firstIndex(atOrAfter: left, by: \.time)
                let b = path.firstIndex(atOrAfter: right, by: \.time)
                if a < b { strokes.append(Array(path[a..<b])) }
            }
            return Window(contacts: visible, paths: strokes, time: time)
        }
    }

    struct Window {
        let contacts: [BallFlight]
        let paths: [[Sample]]
        let time: Double

        var ball: Point? {
            for samples in paths {
                guard let first = samples.first, let last = samples.last,
                      first.time <= time, time <= last.time else { continue }
                let i = samples.firstIndex(atOrAfter: time, by: \.time)
                guard i > 0 else { return first.point }
                let a = samples[i-1], b = samples[i]
                return a.point + (b.point-a.point) * ((time-a.time)/(b.time-a.time))
            }
            return nil
        }
    }

    private struct Camera {
        let aspect: Double
        let plane: simd_double3x3
        let normal: Point?

        init?(_ table: TableLayout) {
            aspect = table.frameAspect
            let p = table.points
            var i = table.ends.firstEdge
            let mid = CGPoint(x: (p[i].x + p[i + 1].x) / 2, y: (p[i].y + p[i + 1].y) / 2)
            if table.side(at: mid) == .right { i += 2 }
            var edge = (0..<4).map { p[(i + $0) % 4] }
            let u = edge[1], v = edge[0], w = edge[3]
            if (u.y - v.y) * (w.x - v.x) < (u.x - v.x) * (w.y - v.y) {
                edge = [edge[1], edge[0], edge[3], edge[2]]
            }
            let q = edge.map { Point($0.x - 0.5, ($0.y - 0.5) / table.frameAspect, 1) }
            // 用平行四边形的齐次关系恢复台面每米的两个基向量。
            let basis = simd_double3x3(columns: (q[0],q[1],q[3]))
            guard abs(basis.determinant) > 1e-8 else { return nil }
            let weights = basis.inverse * q[2]
            let a = -weights.x * q[0], b = weights.y * q[1], d = weights.z * q[3]
            let x = (d - a) / 2.74, y = (b - a) / 1.525, origin = (a + q[2]) * 0.5
            plane = simd_double3x3(columns: (x,y,origin))
            guard abs(plane.determinant) > 1e-9 else { return nil }
            // 假设主点居中、方形像素，用台面两轴等长和正交约束估计焦距。
            let m = SIMD2(x.z * x.z - y.z * y.z, 2 * x.z * y.z)
            let n = SIMD2(y.x*y.x + y.y*y.y - x.x*x.x - x.y*x.y, -2 * (x.x*y.x + x.y*y.y))
            let f2 = dot(m,n) / dot(m,m)
            guard (0.08...25).contains(f2) else { normal = nil; return }
            let f = sqrt(f2)
            let r = Point(x.x / f, x.y / f, x.z), s = Point(y.x / f, y.y / f, y.z)
            guard abs(dot(normalize(r),normalize(s))) < 0.2,
                  (0.78...1.28).contains(length(r) / length(s)) else { normal = nil; return }
            let up = -normalize(cross(r,s)) * ((length(r) + length(s)) / 2)
            normal = Point(up.x * f, up.y * f, up.z)
        }

        func ray(_ p: CGPoint) -> Point { Point(p.x - 0.5, (p.y - 0.5) / aspect, 1) }

        func contact(_ pixel: CGPoint) -> Point? {
            var surface = plane
            surface.columns.2 += (normal ?? .zero) * 0.02
            let p = surface.inverse * ray(pixel)
            let x = p.x / p.z, y = p.y / p.z
            guard abs(x) <= 1.41, abs(y) <= 0.803 else { return nil }
            return Point(x,y,0.02)
        }

        func lift(_ pixel: CGPoint, lateral: Double) -> Point? {
            guard let normal else { return nil }
            // 固定 y 后，射线与纵向竖直平面求交，得到纵向位置和高度。
            let target = ray(pixel)
            let axes = simd_double3x3(columns: (plane.columns.0, normal, -target))
            guard abs(axes.determinant) > 0.002 else { return nil }
            let hit = axes.inverse * (-plane.columns.2 - plane.columns.1 * lateral)
            guard hit.z > 0, abs(hit.x) <= 2.6, (-0.06...1.45).contains(hit.y) else { return nil }
            return Point(hit.x, lateral, max(0.02, hit.y))
        }

        func fit(_ samples: ArraySlice<BallSample>, around time: Double, contact: Point) -> [Sample] {
            guard let normal, let first = samples.first, let last = samples.last,
                  samples.count(where: { $0.time < time }) >= 3, samples.count(where: { $0.time > time }) >= 3,
                  time - first.time >= 0.055, last.time - time >= 0.055 else { return [] }
            let projection = simd_double3x3(columns: (plane.columns.0, plane.columns.1, normal))
            // 短时弹道近似。反弹后保留水平速度的 90%、垂直速度的 85%。
            func factors(_ dt: Double) -> Point {
                let horizontal = dt < 0 ? dt : 0.9 * dt
                return Point(horizontal, horizontal, abs(dt) * (dt < 0 ? 1 : 0.85))
            }
            func base(_ dt: Double) -> Point { contact - Point(0,0,4.905 * dt * dt) }
            var lhs = simd_double3x3(0), rhs = Point.zero
            for sample in samples {
                let dt = sample.time - time, target = ray(sample.point)
                let offset = plane.columns.2 + projection * base(dt)
                for axis in 0...1 {
                    let row = (projection.transpose[axis] - target[axis] * projection.transpose[2]) * factors(dt)
                    lhs += simd_double3x3(columns: (row * row.x, row * row.y, row * row.z))
                    rhs += row * (target[axis] * offset.z - offset[axis])
                }
            }
            guard abs(lhs.determinant) > 1e-15 else { return [] }
            let velocity = lhs.inverse * rhs
            guard (0.3...30).contains(length(velocity)), (0.2...10).contains(velocity.z) else { return [] }
            func position(_ dt: Double) -> Point { base(dt) + velocity * factors(dt) }
            var sum = 0.0
            for sample in samples {
                let predicted = position(sample.time - time)
                guard predicted.z >= 0, abs(predicted.x) < 3, abs(predicted.y) < 1.8 else { return [] }
                let screen = plane.columns.2 + projection * predicted
                let error = length(screen / screen.z - ray(sample.point))
                guard error <= 0.025 else { return [] }
                sum += error * error
            }
            guard sqrt(sum / Double(samples.count)) < 0.012 else { return [] }
            return (0...40).map { i in
                let t = first.time + (last.time - first.time) * Double(i) / 40
                return Sample(time: t, point: position(t - time))
            }
        }
    }
}

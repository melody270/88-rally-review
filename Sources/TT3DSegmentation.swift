import Foundation
import CoreGraphics

// TT3D 作者的二维分段目标：逐段二次曲线 SSE + L * 段数，L = 200。
// 来源：https://github.com/cogsys-tuebingen/tt3d/blob/a2ef524ea0400262d6808db6cacf4a0b90bd0ad7/tt3d/traj_seg/segmenter.py
// 本实现是有界 Swift XY-only 适配：段长 <= 2 秒且 <= 120 个观测；不是完整 TT3D 三维重建。
// 不复制作者的图像 x 速度正负分类或独立 x/y 交点平均；输出仅为运动变化候选，触台仍需外部验证。
enum TT3DSegmentation {
    struct Sample { let time: Double; let pixel: SIMD2<Double> }
    struct Event {
        let time: Double
        let pixel: SIMD2<Double>
    }
    private static let window = 120
    private static let maximumDuration = 2.0
    private static let penalty = 200.0
    private struct InputError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func detect(_ samples: [Sample], imageSize: CGSize) throws -> [Event] {
        try Task.checkCancellation()
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0 else {
            throw InputError(message: "TT3D 需要有效的视频尺寸。")
        }
        for i in samples.indices {
            if i % 256 == 0 { try Task.checkCancellation() }
            let p = samples[i]
            guard p.time.isFinite, p.time >= 0, p.pixel.x.isFinite, p.pixel.y.isFinite,
                  (0...imageSize.width).contains(p.pixel.x), (0...imageSize.height).contains(p.pixel.y) else {
                throw InputError(message: "TT3D 观测时间或像素坐标无效。")
            }
            if i > 0 && p.time <= samples[i - 1].time {
                throw InputError(message: "TT3D 观测时间必须严格递增，不能重复或倒序。")
            }
        }
        // 横向以 1920 宽为参考；竖向以长边为准，避免旋转 90° 后改变同一轨迹的惩罚单位。
        let scale = 1920 / max(imageSize.width, imageSize.height)
        let origin = SIMD2<Double>(imageSize.width / 2, imageSize.height / 2)
        var result: [Event] = [], start = 0
        guard samples.count >= 6 else { return [] }
        for end in 1...samples.count {
            if end == samples.count || samples[end].time - samples[end - 1].time > 0.18 {
                if end - start >= 6 {
                    result += try segment(samples, range: start..<end, scale: scale, origin: origin)
                }
                start = end
            }
        }
        try Task.checkCancellation()
        return result
    }

    // 每块至多 120 点，时间归一至 [0,1]，避免长视频绝对时间四次幂的前缀相减失精。
    // 任一 DP 窗口最多跨两块；查询只做固定数量的矩运算，不遍历窗口，也不分配拟合矩阵。
    private struct Moments {
        var n = 0.0, t1 = 0.0, t2 = 0.0, t3 = 0.0, t4 = 0.0, square = 0.0
        var p = SIMD2<Double>.zero, tp = SIMD2<Double>.zero, t2p = SIMD2<Double>.zero
        mutating func add(time: Double, point: SIMD2<Double>) {
            let squared = time * time
            n += 1; t1 += time; t2 += squared; t3 += squared * time; t4 += squared * squared
            p += point; tp += time * point; t2p += squared * point; square += dot(point, point)
        }
        static func - (a: Self, b: Self) -> Self {
            Self(n: a.n - b.n, t1: a.t1 - b.t1, t2: a.t2 - b.t2, t3: a.t3 - b.t3,
                 t4: a.t4 - b.t4, square: a.square - b.square, p: a.p - b.p, tp: a.tp - b.tp, t2p: a.t2p - b.t2p)
        }
        mutating func add(_ other: Self, a: Double, b: Double) {
            let a2 = a * a, b2 = b * b
            n += other.n; p += other.p; square += other.square
            t1 += a * other.t1 + b * other.n
            t2 += a2 * other.t2 + 2 * a * b * other.t1 + b2 * other.n
            t3 += a2 * a * other.t3 + 3 * a2 * b * other.t2 + 3 * a * b2 * other.t1 + b2 * b * other.n
            t4 += a2 * a2 * other.t4 + 4 * a2 * a * b * other.t3 + 6 * a2 * b2 * other.t2 + 4 * a * b2 * b * other.t1 + b2 * b2 * other.n
            tp += a * other.tp + b * other.p
            t2p += a2 * other.t2p + 2 * a * b * other.tp + b2 * other.p
        }
    }
    private struct Block { let first: Int; let time: Double; let duration: Double; let prefix: [Moments] }
    private struct Fit {
        let c0, c1, c2: SIMD2<Double>
        let sse: Double
        let count, mean, meanSquare, variance, quadraticLinear, quadraticVariance: Double
        func point(_ t: Double) -> SIMD2<Double> { c0 + t * (c1 + t * c2) }
        func derivative(_ t: Double) -> SIMD2<Double> { c1 + 2 * t * c2 }
        func leverage(_ t: Double) -> Double {
            let linear = t - mean, quadratic = t * t - meanSquare - quadraticLinear * linear
            return 1 / count + linear * linear / variance + quadratic * quadratic / quadraticVariance
        }
    }

    private static func fit(_ m: Moments) -> Fit? {
        let mean = m.t1 / m.n, meanSquare = m.t2 / m.n
        let variance = m.t2 - m.t1 * mean
        guard variance > 1e-12 else { return nil }
        let quadraticLinear = (m.t3 - mean * m.t2) / variance
        let quadraticVariance = m.t4 - m.t2 * meanSquare - quadraticLinear * quadraticLinear * variance
        guard quadraticVariance > 1e-12 else { return nil }
        let linearProjection = m.tp - mean * m.p
        let quadraticProjection = m.t2p - meanSquare * m.p - quadraticLinear * linearProjection
        let c2 = quadraticProjection / quadraticVariance
        let c1 = linearProjection / variance - quadraticLinear * c2
        let c0 = m.p / m.n - mean * c1 - meanSquare * c2
        let error = m.square - dot(m.p, m.p) / m.n - dot(linearProjection, linearProjection) / variance
            - dot(quadraticProjection, quadraticProjection) / quadraticVariance
        guard error.isFinite, c0.x.isFinite, c0.y.isFinite, c1.x.isFinite, c1.y.isFinite, c2.x.isFinite, c2.y.isFinite else { return nil }
        return Fit(c0: c0, c1: c1, c2: c2, sse: max(0, error), count: m.n, mean: mean,
                   meanSquare: meanSquare, variance: variance, quadraticLinear: quadraticLinear, quadraticVariance: quadraticVariance)
    }

    private static func segment(_ samples: [Sample], range: Range<Int>, scale: Double, origin: SIMD2<Double>) throws -> [Event] {
        let n = range.count
        var blocks: [Block] = []
        for first in stride(from: 0, to: n, by: window) {
            try Task.checkCancellation()
            let end = min(first + window, n), startTime = samples[range.lowerBound + first].time
            let duration = max(samples[range.lowerBound + end - 1].time - startTime, 1e-12)
            var prefix = [Moments()]
            for index in first..<end {
                var next = prefix.last!
                let sample = samples[range.lowerBound + index]
                next.add(time: (sample.time - startTime) / duration, point: (sample.pixel - origin) * scale)
                prefix.append(next)
            }
            blocks.append(Block(first: first, time: startTime, duration: duration, prefix: prefix))
        }
        var costs = [Double](repeating: .infinity, count: n + 1), previous = [Int](repeating: -1, count: n + 1)
        costs[0] = -penalty
        var earliest = 0
        for end in 3...n {
            if end % 32 == 0 { try Task.checkCancellation() }
            let endTime = samples[range.lowerBound + end - 1].time
            while earliest < end && endTime - samples[range.lowerBound + earliest].time > maximumDuration { earliest += 1 }
            let minimum = max(earliest, end - window)
            guard minimum <= end - 3 else { continue }
            for start in minimum...(end - 3) where costs[start].isFinite {
                let duration = endTime - samples[range.lowerBound + start].time
                let error: Double
                if end - start == 3 {
                    error = 0 // 三个不同时刻的点能被二次曲线精确拟合。
                } else {
                    let center = samples[range.lowerBound + start].time + duration / 2
                    var moments = Moments()
                    for blockIndex in (start / window)...((end - 1) / window) {
                        let block = blocks[blockIndex]
                        let low = max(start - block.first, 0), high = min(end - block.first, block.prefix.count - 1)
                        let part = block.prefix[high] - block.prefix[low]
                        moments.add(part, a: block.duration / (duration / 2), b: (block.time - center) / (duration / 2))
                    }
                    guard let fitted = fit(moments) else { continue }
                    error = fitted.sse
                }
                let cost = costs[start] + error + penalty
                if cost < costs[end] - 1e-8 { costs[end] = cost; previous[end] = start }
            }
        }
        guard costs[n].isFinite else { throw InputError(message: "TT3D 二次拟合不稳定，请检查时间戳和观测坐标。") }
        var boundaries = [n], end = n
        while end > 0 {
            let start = previous[end]
            guard start >= 0 && start < end else { throw InputError(message: "TT3D 分段结果无效。") }
            boundaries.append(start); end = start
        }
        boundaries.reverse()
        guard boundaries.count > 2 else { return [] }
        var events: [Event] = []
        for index in 1..<(boundaries.count - 1) {
            try Task.checkCancellation()
            let split = boundaries[index] + range.lowerBound
            let left = max(boundaries[index - 1] + range.lowerBound, split - 6)
            let right = min(boundaries[index + 1] + range.lowerBound, split + 6)
            if let event = refine(samples, left: left, split: split, right: right, scale: scale, origin: origin) { events.append(event) }
        }
        return events
    }

    private static func refine(_ samples: [Sample], left: Int, split: Int, right: Int, scale: Double, origin: SIMD2<Double>) -> Event? {
        guard split - left >= 3, right - split >= 3 else { return nil }
        let before = samples[split - 1].time, after = samples[split].time
        let center = before + (after - before) / 2, unit = (samples[right - 1].time - samples[left].time) / 2
        var leftMoments = Moments(), rightMoments = Moments()
        // 仅最终断点各侧最多 6 点直接累积，保持精修时间中心化；DP 段代价完全使用前缀和。
        for index in left..<right {
            let sample = samples[index], time = (sample.time - center) / unit, point = (sample.pixel - origin) * scale
            if index < split { leftMoments.add(time: time, point: point) }
            else { rightMoments.add(time: time, point: point) }
        }
        guard let pre = fit(leftMoments), let post = fit(rightMoments) else { return nil }
        let d0 = pre.c0 - post.c0, d1 = pre.c1 - post.c1, d2 = pre.c2 - post.c2
        let lower = (before - center) / unit, upper = (after - center) / unit
        let a = 2 * dot(d2, d2), b = 3 * dot(d1, d2), c = dot(d1, d1) + 2 * dot(d0, d2), d = dot(d0, d1)
        func derivative(_ t: Double) -> Double { ((a * t + b) * t + c) * t + d }
        var partitions = [lower, upper]
        partitions += quadraticRoots(3 * a, 2 * b, c).filter { $0 > lower && $0 < upper }
        partitions.sort()
        var candidates = partitions
        for index in 1..<partitions.count {
            var low = partitions[index - 1], high = partitions[index]
            var lowValue = derivative(low)
            let highValue = derivative(high)
            if lowValue == 0 || highValue == 0 || (lowValue < 0) == (highValue < 0) { continue }
            // 四次距离函数的导数是三次式；由驻点分区后单调，固定 40 次二分足够亚帧精度。
            for _ in 0..<40 {
                let mid = low + (high - low) / 2, value = derivative(mid)
                if (value < 0) == (lowValue < 0) { low = mid; lowValue = value } else { high = mid }
            }
            candidates.append(low + (high - low) / 2)
        }
        func distance(_ t: Double) -> Double { let value = d0 + t * (d1 + t * d2); return dot(value, value) }
        let time = candidates.min { x, y in
            let a = distance(x), b = distance(y)
            return abs(a - b) < 1e-10 ? abs(x) < abs(y) : a < b
        }!
        let residual = sqrt((pre.sse + post.sse) / Double(right - left))
        // 独立拟合的两条二维曲线通常不会精确相交，尤其只有三点时训练残差恒为零。
        // 强制共同位置所增加的最小 SSE = ||pre-post||²/(h_pre+h_post)，h 为最小二乘杠杆量。
        // 沿用分段的 L=200 代价预算，不能用近零训练残差或固定像素距离判交接可靠性。
        let preLeverage = pre.leverage(time), postLeverage = post.leverage(time)
        let continuityCost = distance(time) / (preLeverage + postLeverage)
        guard continuityCost.isFinite, continuityCost <= penalty else { return nil }
        let jump = length(pre.derivative(time) - post.derivative(time)) / unit
        let horizon = min(before - samples[left].time, samples[right - 1].time - after)
        // 有界窗口可能强制切开平滑长轨迹；只有超过定位残差的运动变化才输出候选。
        // 不设双侧最低速度，不看图像 x 的正负，因此允许近竖直和一侧减速的反弹。
        guard jump * horizon > max(1, 3 * residual) else { return nil }
        // 连续模型的共同位置估计；不是添加的球观测，也不是作者失败时的两端点中点回退。
        let pixel = (pre.point(time) * postLeverage + post.point(time) * preLeverage) / ((preLeverage + postLeverage) * scale) + origin
        let eventTime = min(after, max(before, center + time * unit))
        guard pixel.x.isFinite, pixel.y.isFinite, eventTime.isFinite else { return nil }
        return Event(time: eventTime, pixel: pixel)
    }

    private static func quadraticRoots(_ a: Double, _ b: Double, _ c: Double) -> [Double] {
        let epsilon = 1e-12 * max(1, abs(a), abs(b), abs(c))
        if abs(a) <= epsilon { return abs(b) > epsilon ? [-c / b] : [] }
        let discriminant = b * b - 4 * a * c
        guard discriminant >= 0 else { return [] }
        let root = sqrt(discriminant), q = -0.5 * (b + (b < 0 ? -root : root))
        return abs(q) <= epsilon ? [-b / (2 * a)] : [q / a, c / q]
    }
    private static func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
    private static func length(_ point: SIMD2<Double>) -> Double { hypot(point.x, point.y) }
}

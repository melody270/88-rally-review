import AVFoundation
import CoreImage
import CoreML
import Foundation
import simd

/// BlurBallLab 的三帧模型。台角和返回的球心都按编辑器旋转后的画面左上角归一化。
enum BlurBallDetector {
    private static let width = 512, height = 288
    private static let plane = width * height

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func scan(
        _ source: URL, modelURL: URL, scopes: [AnalysisRange], table: TableLayout, turns: Int,
        crop: CGRect? = nil,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [[BallSample]] {
        try Task.checkCancellation()
        guard !scopes.isEmpty else { return [] }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let geometry = VideoGeometry(naturalSize: size, orientation: transform, frameRate: fps)
            .rotated(((turns % 4) + 4) % 4)
        // AVFoundation 和 Core Image 的纵轴方向相反，渲染时取变换后的完整 extent。
        let t = geometry.orientation
        let upright = CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: t.tx, ty: -t.ty)
        let cadence = fps > 0 && fps.isFinite ? 1 / Double(fps) : 1 / 30.0
        let context = CIContext(options: [.cacheIntermediates: false])
        let model = try MLModel(contentsOf: modelURL)
        let input = try MLMultiArray(shape: [1, 9, 288, 512], dataType: .float32)
        guard input.strides.dropFirst().map(\.intValue) == [plane, width, 1] else {
            throw Failure("三帧模型的输入内存布局不兼容。")
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["frames": MLFeatureValue(multiArray: input)])
        let total = scopes.reduce(0) { $0 + max(0, $1.duration) }
        var results = [[BallSample]](), elapsed = 0.0
        for scope in scopes {
            try Task.checkCancellation()
            guard scope.duration > 0 else { results.append([]); continue }
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: scope.start, preferredTimescale: 1_000_000),
                                           end: CMTime(seconds: scope.end, preferredTimescale: 1_000_000))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaError.cannotTrackVideo }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? MediaError.cannotTrackVideo }
            defer { reader.cancelReading() }

            var tracker = Tracker(table: table, size: geometry.uprightBounds.size)
            var window = [Frame](), samples = [BallSample]()
            var count = 0
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard time.isFinite, time >= scope.start, time < scope.end else { continue }
                if let previous = window.last {
                    guard previous.time < time else { continue }
                    if time - previous.time > 1.5 * cadence { window.removeAll() }
                }
                try autoreleasepool {
                    guard let pixels = CMSampleBufferGetImageBuffer(sample) else { window.removeAll(); return }
                    let ci = CIImage(cvPixelBuffer: pixels).transformed(by: upright)
                    // 局部重看仅缩小模型输入范围。跟踪器及台角始终使用旋转后的整帧坐标。
                    let extent = ci.extent
                    var region = extent
                    if let crop {
                        region = CGRect(x: extent.minX + crop.minX * extent.width,
                                        y: extent.maxY - crop.maxY * extent.height,
                                        width: crop.width * extent.width, height: crop.height * extent.height)
                            .integral.intersection(extent)
                    }
                    guard !region.isEmpty, let image = context.createCGImage(ci, from: region) else {
                        throw MediaError.cannotTrackVideo
                    }
                    let origin = SIMD2(region.minX - extent.minX, extent.maxY - region.maxY)
                    window.append(try Frame(image, time: time, origin: origin))
                    guard window.count == 3 else { return }
                    let buffer = input.dataPointer.assumingMemoryBound(to: Float.self)
                    for (index, frame) in window.enumerated() {
                        frame.values.withUnsafeBufferPointer {
                            buffer.advanced(by: index * 3 * plane).update(from: $0.baseAddress!, count: $0.count)
                        }
                    }
                    let prediction = try model.prediction(from: provider)
                    let candidates = try window[1].candidates(prediction.featureValue(for: "heatmaps")?.multiArrayValue)
                    if let point = tracker.select(candidates, time: window[1].time, cadence: cadence) {
                        samples.append(point)
                    }
                    window.removeFirst()
                }
                count += 1
                if count.isMultiple(of: 10) { await progress(min(1, (elapsed + time - scope.start) / total)) }
            }
            try Task.checkCancellation()
            guard reader.status == .completed else { throw reader.error ?? MediaError.cannotTrackVideo }
            results.append(samples)
            elapsed += scope.duration
            await progress(elapsed / total)
        }
        try Task.checkCancellation()
        return results
    }

    private struct Candidate {
        let pixel: SIMD2<Double>
        let score: Double
    }

    private struct Frame {
        let time: Double
        let values: [Float]
        let offset, scale, size, origin: SIMD2<Double>

        init(_ image: CGImage, time: Double, origin: SIMD2<Double>) throws {
            self.time = time
            self.origin = origin
            let w = Double(image.width), h = Double(image.height)
            let ratio = min(Double(width) / w, Double(height) / h)
            let nw = max(1, Int((w * ratio).rounded())), nh = max(1, Int((h * ratio).rounded()))
            let left = (width - nw) / 2, top = (height - nh) / 2
            size = SIMD2(w, h)
            scale = SIMD2(Double(nw) / w, Double(nh) / h)
            offset = SIMD2(Double(left), Double(top))
            var bytes = [UInt8](repeating: 0, count: plane * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                else { throw Failure("无法预处理视频帧。") }
                ctx.interpolationQuality = .medium
                ctx.draw(image, in: CGRect(x: left, y: height - nh - top, width: nw, height: nh))
            }
            var rgb = [Float](repeating: 0, count: plane * 3)
            let means: [Float] = [0.485, 0.456, 0.406], std: [Float] = [0.229, 0.224, 0.225]
            for c in 0..<3 {
                for i in 0..<plane { rgb[c * plane + i] = (Float(bytes[i * 4 + c]) / 255 - means[c]) / std[c] }
            }
            values = rgb
        }

        // 仅取中帧热图。按八邻域连通分量计算加权重心，反算缩放及黑边。
        func candidates(_ output: MLMultiArray?) throws -> [Candidate] {
            guard let output, output.dataType == .float32,
                  output.shape.map(\.intValue) == [1, 3, height, width] else {
                throw Failure("模型需输出 Float32 [1,3,288,512] 的 heatmaps。")
            }
            let stride = output.strides.map(\.intValue)
            let source = output.dataPointer.assumingMemoryBound(to: Float.self)
            var heat = [Float](repeating: 0, count: plane), result = [Candidate]()
            for y in 0..<height {
                for x in 0..<width {
                    let value = source[stride[1] + y * stride[2] + x * stride[3]]
                    guard value.isFinite else { throw Failure("白球热图包含无效数值。") }
                    heat[y * width + x] = value
                }
            }
            for start in heat.indices where heat[start] > 0.7 {
                var queue = [start], cursor = 0, mass = 0.0, peak = 0.0
                var sum = SIMD2<Double>.zero
                while cursor < queue.count {
                    let i = queue[cursor], x = i % width, y = i / width
                    cursor += 1
                    let value = Double(heat[i])
                    guard value > 0 else { continue }
                    heat[i] = 0
                    mass += value
                    peak = max(peak, value)
                    sum += SIMD2(Double(x), Double(y)) * value
                    for ny in max(0, y - 1)...min(height - 1, y + 1) {
                        for nx in max(0, x - 1)...min(width - 1, x + 1) {
                            let neighbor = ny * width + nx
                            if heat[neighbor] > 0.7 { queue.append(neighbor) }
                        }
                    }
                }
                let pixel = (sum / mass - offset + 0.5) / scale - 0.5
                if peak <= 1, pixel.x >= 0, pixel.x < size.x, pixel.y >= 0, pixel.y < size.y {
                    result.append(Candidate(pixel: pixel + origin, score: peak + 0.04 * log1p(mass)))
                }
            }
            return result
        }
    }

    private struct Tracker {
        let size: SIMD2<Double>
        let polygon: [SIMD2<Double>]
        let diagonal, margin: Double
        var last: (time: Double, pixel: SIMD2<Double>)?
        var velocity: SIMD2<Double>?
        var lastNear: Double?

        init(table: TableLayout, size: CGSize) {
            self.size = SIMD2(size.width, size.height)
            diagonal = hypot(size.width, size.height)
            let corners = table.points.map { SIMD2($0.x * size.width, $0.y * size.height) }
            polygon = corners
            var twiceArea = 0.0
            for i in corners.indices {
                let a = corners[i], b = corners[(i + 1) % corners.count]
                twiceArea += a.x * b.y - b.x * a.y
            }
            margin = 0.2 * sqrt(abs(twiceArea) / 2)
        }

        private func signedDistance(_ pixel: SIMD2<Double>) -> Double {
            var distance = Double.infinity, positive = false, negative = false
            for i in polygon.indices {
                let edge = polygon[(i + 1) % polygon.count] - polygon[i], offset = pixel - polygon[i]
                let cross = edge.x * offset.y - edge.y * offset.x
                positive = positive || cross > 1e-8
                negative = negative || cross < -1e-8
                let t = max(0, min(1, dot(offset, edge) / dot(edge, edge)))
                distance = min(distance, length(offset - t * edge))
            }
            return positive && negative ? -distance : distance
        }

        mutating func select(_ candidates: [Candidate], time: Double, cadence: Double) -> BallSample? {
            if let previous = last, time - previous.time > 0.18 || time - (lastNear ?? time) > 0.4 {
                last = nil
                velocity = nil
                lastNear = nil
            }
            var ranked: [(score: Double, pixel: SIMD2<Double>, near: Bool)] = []
            for candidate in candidates {
                let pixel = candidate.pixel
                let distance = signedDistance(pixel), near = distance > -margin
                guard distance > -0.13 * diagonal else { continue }
                var penalty = 0.0
                if let previous = last {
                    let dt = time - previous.time, steps = max(1, dt / cadence)
                    guard near || dt <= 2 * cadence,
                          length(pixel - previous.pixel) <= diagonal * 0.2 * steps else { continue }
                    let prediction = previous.pixel + (velocity ?? .zero) * dt
                    let residual = length(pixel - prediction)
                    if !near && residual > diagonal * 0.06 * steps { continue }
                    penalty = min(near ? 0.6 : 1.5, residual / (diagonal * 0.12))
                } else if !near { continue }
                ranked.append((candidate.score - penalty, pixel, near))
            }
            ranked.sort { $0.score > $1.score }
            // 多球难以区分时保留缺帧，不补点。
            guard let chosen = ranked.first, ranked.count == 1 || chosen.score - ranked[1].score >= 0.1 else { return nil }
            if let previous = last {
                let measured = (chosen.pixel - previous.pixel) / (time - previous.time)
                velocity = velocity.map { 0.8 * measured + 0.2 * $0 } ?? measured
            }
            last = (time, chosen.pixel)
            if chosen.near { lastNear = time }
            let point = chosen.pixel / size
            return BallSample(time: time, point: CGPoint(x: point.x, y: point.y))
        }
    }
}

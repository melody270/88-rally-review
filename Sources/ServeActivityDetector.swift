import AVFoundation
import CoreImage
import Foundation
import Vision

struct ServePoseBounds: Sendable {
    let near: CGRect
    let far: CGRect
    let nearOnLeft: Bool
    let aspect: CGFloat
}

enum ServeActivityDetector {
    struct Joint: Sendable {
        let x: Double
        let y: Double
        let confidence: Float

        func distance(from other: Self, aspect: Double) -> Double {
            hypot((x - other.x) * aspect, y - other.y)
        }
    }

    struct Pose: Sendable {
        var neck: Joint?
        var head: Joint?
        var root: Joint?
        var leftHip: Joint?
        var rightHip: Joint?
        var leftWrist: Joint?
        var rightWrist: Joint?
        var leftElbow: Joint?
        var rightElbow: Joint?
        var leftShoulder: Joint?
        var rightShoulder: Joint?
    }

    struct Frame: Sendable {
        let time: Double
        let near: Pose
        let far: Pose
    }

    private struct BodyFrame {
        let time: Double
        let arm: Double
        let headHeight: Double?
        let facingTable: Bool
    }

    private struct Stroke {
        let time: Double
        let strength: Double
    }

    private struct Motion {
        let time: Double
        let near: Double
        let far: Double
    }

    private struct ActivityWindow {
        let begin: Double
        let end: Double
        let activeStart: Double
        let near: [Stroke]
        let far: [Stroke]
    }

    static func readPoses(
        _ asset: AVURLAsset, track: AVAssetTrack, scope: AnalysisRange, bounds: ServePoseBounds, display: CGAffineTransform = .identity,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [Frame] {
        let reader = AnalysisVideoReader(asset, track: track, start: max(0, scope.start - 0.10),
                                         end: scope.end + 0.10, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let context = CIContext(options: [.cacheIntermediates: false])
        let nearRequest = VNDetectHumanBodyPoseRequest()
        let farRequest = VNDetectHumanBodyPoseRequest()
        var samples: [Frame] = []
        var lastTick = -1
        var lastProgress = 0.0
        while let buffer = try reader.next() {
            let time = buffer.presentationTimeStamp.seconds
            guard time.isFinite, let pixels = buffer.imageBuffer else { continue }
            let tick = Int((time * 15).rounded())
            guard tick > lastTick else { continue }
            lastTick = tick
            let raw = CIImage(cvPixelBuffer: pixels)
            // Core Image uses a bottom-left origin. Convert the video display transform before cropping players.
            let linear = CGAffineTransform(a: display.a,b: -display.b,c: -display.c,d: display.d,tx: 0,ty: 0)
            let oriented = raw.transformed(by: linear)
            let image = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX,y: -oriented.extent.minY))
            let near = try pose(in: bounds.near, image: image, context: context, request: nearRequest)
            let far = try pose(in: bounds.far, image: image, context: context, request: farRequest)
            samples.append(Frame(time: time, near: near, far: far))
            let fraction = min(1, max(0, (time - scope.start) / scope.duration))
            if fraction - lastProgress >= 0.025 {
                await progress(fraction)
                lastProgress = fraction
            }
        }
        try Task.checkCancellation()
        await progress(1)
        return samples
    }

    private static func pose(in crop: CGRect, image: CIImage,
                             context: CIContext, request: VNDetectHumanBodyPoseRequest) throws -> Pose {
        let size = image.extent.size
        let rect = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                          width: crop.width * size.width, height: crop.height * size.height).integral
        guard let thumbnail = context.createCGImage(image, from: rect) else { return Pose() }
        try VNImageRequestHandler(cgImage: thumbnail, options: [:]).perform([request])
        var best: [VNHumanBodyPoseObservation.JointName: VNRecognizedPoint] = [:]
        var bestScore = -Double.infinity
        for person in request.results ?? [] {
            guard let points = try? person.recognizedPoints(.all),
                  let neck = points[.neck], let root = points[.root],
                  neck.confidence > 0.2, root.confidence > 0.2 else { continue }
            let score = neck.location.y - root.location.y - 0.35 * abs(0.49 - root.location.x)
            if score > bestScore {
                best = points
                bestScore = score
            }
        }
        func joint(_ name: VNHumanBodyPoseObservation.JointName) -> Joint? {
            best[name].map { point in
                Joint(x: crop.minX + point.location.x * crop.width,
                      y: 1 - crop.minY - point.location.y * crop.height, confidence: point.confidence)
            }
        }
        return Pose(neck: joint(.neck), head: joint(.nose), root: joint(.root),
                    leftHip: joint(.leftHip), rightHip: joint(.rightHip),
                    leftWrist: joint(.leftWrist), rightWrist: joint(.rightWrist),
                    leftElbow: joint(.leftElbow), rightElbow: joint(.rightElbow),
                    leftShoulder: joint(.leftShoulder), rightShoulder: joint(.rightShoulder))
    }

    static func tossSide(in poses: [Frame], bounds: ServePoseBounds) -> MatchSide? {
        func raisedHand(_ side: KeyPath<Frame, Pose>) -> Double? {
            var heights: [Double] = []
            for frame in poses {
                let body = frame[keyPath: side]
                guard let neck = body.neck, let root = body.root,
                      min(neck.confidence, root.confidence) >= 0.32, root.y - neck.y > 0.05 else { continue }
                let wrists = [body.leftWrist, body.rightWrist].compactMap { $0 }.filter { $0.confidence > 0.38 }
                if let high = wrists.map({ (neck.y - $0.y) / (root.y - neck.y) }).max() { heights.append(high) }
            }
            guard heights.count >= 5 else { return nil }
            return heights.sorted(by: >)[1]
        }
        guard let near = raisedHand(\.near), let far = raisedHand(\.far),
              max(near, far) >= 0.38, abs(near - far) >= 0.50 else { return nil }
        return (near > far) == bounds.nearOnLeft ? .left : .right
    }

    private static func body(for side: MatchSide, bounds: ServePoseBounds) -> KeyPath<Frame, Pose> {
        (side == .left) == bounds.nearOnLeft ? \.near : \.far
    }

    private static func lean(_ pose: Pose, side: MatchSide, bounds: ServePoseBounds) -> Double? {
        guard let neck = pose.neck, let root = pose.root, min(neck.confidence, root.confidence) >= 0.36,
              root.y - neck.y >= 0.045 else { return nil }
        return (side == .left ? 1.0 : -1.0) * (neck.x - root.x) * bounds.aspect / (root.y - neck.y)
    }

    private static func tossPeak(in poses: [Frame], body: KeyPath<Frame, Pose>, hand: KeyPath<Pose, Joint?>,
                                 window: ClosedRange<Double>) -> Double? {
        poses.last { frame in
            let pose = frame[keyPath: body]
            guard window.contains(frame.time), let wrist = pose[keyPath: hand], let neck = pose.neck,
                  min(wrist.confidence, neck.confidence) >= 0.45, wrist.y <= neck.y + 0.015 else { return false }
            return poses.contains { earlier in
                let previous = earlier[keyPath: body]
                guard (0.15...0.50).contains(frame.time - earlier.time), let prior = previous[keyPath: hand],
                      let priorNeck = previous.neck, min(prior.confidence, priorNeck.confidence) >= 0.45,
                      abs(priorNeck.x - neck.x) <= 0.07 else { return false }
                return (prior.y - priorNeck.y) - (wrist.y - neck.y) >= 0.075
            }
        }?.time
    }

    static func isCasualDelivery(in poses: [Frame], sender: MatchSide, crossing: Double, bounds: ServePoseBounds) -> Bool {
        let receiver = body(for: sender.opposite, bounds: bounds)
        let approach = poses.filter { (crossing - 1.25...crossing - 0.34).contains($0.time) }
            .compactMap { lean($0[keyPath: receiver], side: sender.opposite, bounds: bounds) }
        guard approach.count >= 6, approach.filter({ $0 < 0.16 }).count * 5 >= approach.count * 4,
              !approach.contains(where: { $0 >= 0.25 }) else { return false }
        let sending = body(for: sender, bounds: bounds)
        return [\Pose.leftWrist, \Pose.rightWrist].allSatisfy {
            tossPeak(in: poses, body: sending, hand: $0, window: crossing - 1.30...crossing - 0.20) == nil
        }
    }

    static func shortServe(in poses: [Frame], contact: Double, end: Double,
                           bounds: ServePoseBounds) -> (toss: Double, side: MatchSide)? {
        for side in [MatchSide.left, .right] {
            let serving = body(for: side, bounds: bounds)
            let receiving = body(for: side.opposite, bounds: bounds)
            let ready = poses.filter { (contact - 0.86...contact - 0.28).contains($0.time) &&
                (lean($0[keyPath: receiving], side: side.opposite, bounds: bounds) ?? 0) >= 0.22 }
            guard ready.count >= 3, let readyNeck = ready.first?[keyPath: receiving].neck,
                  poses.contains(where: { frame in
                      guard (contact...end + 0.15).contains(frame.time), let neck = frame[keyPath: receiving].neck,
                            neck.confidence >= 0.45 else { return false }
                      return abs(neck.x - readyNeck.x) <= 0.06 && readyNeck.y - neck.y >= 0.025
                  }) else { continue }
            let hands = [(\Pose.leftWrist, \Pose.rightWrist), (\Pose.rightWrist, \Pose.leftWrist)]
            for (tossHand, paddleHand) in hands {
                guard let toss = tossPeak(in: poses, body: serving, hand: tossHand, window: contact - 1.10...contact - 0.27),
                      hasForwardSwing(in: poses, serving: serving, hand: paddleHand, side: side, at: contact) else { continue }
                return (toss, side)
            }
        }
        return nil
    }

    private static func hasForwardSwing(in poses: [Frame], serving: KeyPath<Frame, Pose>, hand: KeyPath<Pose, Joint?>,
                                        side: MatchSide, at contact: Double) -> Bool {
        let frames = poses.filter { (contact - 0.30...contact + 0.18).contains($0.time) }
        return zip(frames, frames.dropFirst()).contains { first, second in
            let before = first[keyPath: serving], after = second[keyPath: serving]
            guard second.time - first.time <= 0.18, let a = before[keyPath: hand], let b = after[keyPath: hand],
                  let neckA = before.neck, let neckB = after.neck, min(a.confidence, b.confidence) >= 0.43,
                  abs(neckB.x - neckA.x) <= 0.035 else { return false }
            return (side == .left ? 1 : -1) * ((b.x - neckB.x) - (a.x - neckA.x)) >= 0.032
        }
    }

    static func find(poses: [Frame], movement: [PlayerMotion], sound: [Double],
                     scope: AnalysisRange, bounds: ServePoseBounds) -> [Rally] {
        guard poses.count >= 20, movement.count >= 12 else { return [] }
        let direction: Double = bounds.nearOnLeft ? 1 : -1
        let nearBody = bodyFrames(poses, using: \.near, aspect: bounds.aspect, direction: direction,
                                  minLean: 0.40)
        let farBody = bodyFrames(poses, using: \.far, aspect: bounds.aspect, direction: -direction,
                                 minLean: 0.29)
        let nearStrokes = strokes(in: nearBody, threshold: 0.39)
        let farStrokes = strokes(in: farBody, threshold: 0.27)
        let frameInterval = median(zip(poses, poses.dropFirst()).map { $1.time - $0.time }) ?? 1.0 / 15
        let motion = movement.indices.map { i in
            let local = movement[max(0, i - 2)...min(i + 2, movement.count - 1)]
            return Motion(time: movement[i].time, near: local.map(\.near).max() ?? 0, far: local.map(\.far).max() ?? 0)
        }
        let primary = activityWindows(motion, sound: sound, near: nearStrokes, far: farStrokes)
        let recovered = activityWindows(motion, sound: sound, near: nearStrokes, far: farStrokes, partialView: true).filter { window in
            !primary.contains { $0.begin < window.end && window.begin < $0.end } &&
                window.near.count >= 4 && window.far.count >= 2 &&
                between(sound, window.begin, window.end, by: \.self).count >= 2
        }
        let windows = (primary + recovered).sorted { $0.begin < $1.begin }
        var result: [Rally] = []
        for (index, window) in windows.enumerated() {
            let earlyNear = between(nearBody, window.activeStart - 0.60, window.activeStart + 1.05, by: \.time)
            let earlyFar = between(farBody, window.activeStart - 0.60, window.activeStart + 1.05, by: \.time)
                .filter(\.facingTable)
            let farReadySeconds = Double(earlyFar.count) * frameInterval
            let nearReadySeconds = Double(earlyNear.count(where: \.facingTable)) * frameInterval
            let nearStrong = window.near.count { $0.strength >= 0.45 }
            let farStrong = window.far.count { $0.strength >= 0.43 }
            let exchange = min(nearStrong, farStrong) >= 2 && nearStrong + farStrong >= 6
            let clearFarExchange = farStrong >= 4 && nearStrong >= 1
            let earlyFarStroke = window.far.contains { $0.time <= window.activeStart + 2.05 && $0.strength >= 0.35 }
            guard window.near.contains(where: { $0.strength >= 0.54 }) ||
                    window.far.contains(where: { $0.strength >= 0.54 }),
                  earlyFarStroke || (farReadySeconds >= 1 && nearStrong >= 3),
                  nearReadySeconds >= 0.10 || window.near.count >= 2 || (nearStrong >= 1 && farStrong >= 3) else { continue }
            let readyFar = farReadySeconds >= 0.34 ? earlyFar :
                between(farBody, window.activeStart - 0.45, window.activeStart + 2.40, by: \.time).filter(\.facingTable)
            guard farReadySeconds >= 0.34 ||
                    ((exchange || clearFarExchange) && Double(readyFar.count) * frameInterval >= 0.38) else { continue }
            let serve = (window.near + window.far).filter { stroke in
                (window.activeStart - 0.95...window.activeStart + 0.8).contains(stroke.time) &&
                    readyFar.contains { abs($0.time - stroke.time) < 0.58 }
            }.map(\.time).min()
            guard serve != nil || exchange || clearFarExchange else { continue }
            let inferredStart = serve.map { min(window.begin, max(window.activeStart - 0.94, $0 - 0.34)) } ?? window.begin
            let previousEnd = result.last?.end ?? scope.start
            let start = max(previousEnd, inferredStart - 0.28)
            let reset = visibleReset(near: nearBody, far: farBody, start: start, before: window.end)
            var end = reset ?? window.end
            if let near = window.near.last(where: { $0.strength >= 0.58 && (end - 0.23...end + 0.30).contains($0.time) }),
               let far = window.far.last(where: { $0.strength >= 0.34 && (end - 0.23...end + 0.30).contains($0.time) }) {
                end = min(window.end + 0.30, max(near.time, far.time) + 0.34)
            }
            if reset == nil {
                let nextStart = index + 1 < windows.count ? windows[index + 1].begin - 0.03 : scope.end
                end = continueThroughOcclusion(end, limit: min(nextStart, end + 2.55), sound: sound,
                                               motion: motion, near: nearStrokes, far: farStrokes, farBody: farBody)
            }
            end = min(scope.end, end)
            guard end - start >= 1.10 else { continue }
            let impacts = Array(between(sound, start, end, by: \.self))
            let strength = window.near.count + window.far.count
            result.append(Rally(start: start, end: end,
                                score: min(90, (end - start) * 5 + Double(strength) * 2.6),
                                impulseCount: impacts.count, isHighlightCandidate: strength >= 4,
                                lastImpact: impacts.last, detectedImpacts: impacts, motionEnd: end))
        }
        return result
    }

    private static func bodyFrames(_ poses: [Frame], using side: KeyPath<Frame, Pose>,
                                   aspect: Double, direction: Double, minLean: Double) -> [BodyFrame] {
        let body = poses.map { $0[keyPath: side] }
        let lengths = body.compactMap { pose -> Double? in
            guard let neck = pose.neck, let root = pose.root, min(neck.confidence, root.confidence) > 0.25 else { return nil }
            return neck.distance(from: root, aspect: aspect)
        }
        let reference = max(0.09, median(lengths) ?? 0.13)
        let heights = body.map { pose -> Double? in
            if let head = pose.head, head.confidence > 0.37 { return head.y }
            if let neck = pose.neck, neck.confidence > 0.43 { return neck.y - 0.039 }
            return nil
        }
        return poses.indices.map { index in
            let sample = body[index]
            let head = median(heights[max(0, index - 2)...min(heights.count - 1, index + 2)].compactMap { $0 })
            var arm = 0.0
            if index >= 2, index + 2 < poses.count, poses[index + 1].time - poses[index - 1].time <= 0.23 {
                let before = body[index - 1]
                let after = body[index + 1]
                let wrist = max(armSpeed(before.leftWrist, after.leftWrist, from: before.neck, to: after.neck,
                                         aspect: aspect, reference: reference),
                                armSpeed(before.rightWrist, after.rightWrist, from: before.neck, to: after.neck,
                                         aspect: aspect, reference: reference))
                let elbow = max(armSpeed(before.leftElbow, after.leftElbow, from: before.neck, to: after.neck,
                                         aspect: aspect, reference: reference),
                                armSpeed(before.rightElbow, after.rightElbow, from: before.neck, to: after.neck,
                                         aspect: aspect, reference: reference))
                arm = wrist * 0.72 + elbow * 0.28
            }
            return BodyFrame(time: poses[index].time, arm: arm, headHeight: head,
                             facingTable: ready(sample, aspect: aspect, direction: direction, minLean: minLean))
        }
    }

    private static func armSpeed(_ before: Joint?, _ after: Joint?, from oldNeck: Joint?, to newNeck: Joint?,
                                 aspect: Double, reference: Double) -> Double {
        guard let before, let after, let oldNeck, let newNeck,
              min(before.confidence, after.confidence, oldNeck.confidence, newNeck.confidence) >= 0.27 else { return 0 }
        let dx = after.x - before.x - 0.85 * (newNeck.x - oldNeck.x)
        let dy = after.y - before.y - 0.85 * (newNeck.y - oldNeck.y)
        let amount = hypot(dx * aspect, dy) / reference
        return amount < 1.45 ? amount : 0
    }

    private static func ready(_ pose: Pose, aspect: Double, direction: Double, minLean: Double) -> Bool {
        guard let head = pose.head, let neck = pose.neck, head.confidence > 0.4, neck.confidence > 0.28 else { return false }
        let root: Joint
        if let a = pose.leftHip, let b = pose.rightHip, min(a.confidence, b.confidence) > 0.28 {
            root = Joint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, confidence: 1)
        } else if let joint = pose.root, joint.confidence > 0.29 {
            root = joint
        } else {
            return false
        }
        let torso = neck.distance(from: root, aspect: aspect)
        guard torso > 0.045 else { return false }
        let scale = direction * aspect / max(0.09, torso)
        return (head.x - root.x) * scale >= minLean && (head.x - neck.x) * scale >= 0.15
    }

    private static func strokes(in body: [BodyFrame], threshold: Double) -> [Stroke] {
        guard body.count >= 5 else { return [] }
        return (2..<(body.count - 2)).compactMap { i in
            let sample = body[i]
            guard sample.arm >= threshold, body[(i - 2)...(i + 2)].allSatisfy({ $0.arm <= sample.arm }) else { return nil }
            return Stroke(time: (sample.time * 100).rounded() / 100, strength: (sample.arm * 100).rounded() / 100)
        }
    }

    private static func activityWindows(_ motion: [Motion], sound: [Double], near: [Stroke], far: [Stroke], partialView: Bool = false) -> [ActivityWindow] {
        let nearFloor = partialView ? 0.145 : 0.156
        let farFloor = partialView ? 0.046 : 0.043
        var active = motion.map { $0.near >= nearFloor && $0.far >= farFloor }
        for gap in runs(active, value: false) where gap.lowerBound > 0 && gap.upperBound < motion.count {
            let start = motion[gap.lowerBound]
            let after = motion[gap.upperBound]
            let duration = after.time - motion[gap.lowerBound - 1].time
            guard duration <= (partialView ? 1.05 : 0.85) else { continue }
            let bridged = !between(sound, start.time - 0.10, after.time + 0.10, by: \.self).isEmpty &&
                motion[gap].contains { $0.near >= nearFloor * (partialView ? 0.80 : 0.87) } && motion[gap].contains { $0.far >= farFloor * 0.80 }
            if duration <= 0.47 || bridged {
                for index in gap { active[index] = true }
            }
        }
        return runs(active, value: true).compactMap { interval in
            guard interval.count >= 12,
                  let highNear = motion[interval].map(\.near).max(), let highFar = motion[interval].map(\.far).max(),
                  highNear >= (partialView ? 0.246 : 0.264) || (highNear >= 0.210 && highFar >= 0.115) else { return nil }
            let first = motion[interval.lowerBound].time
            let last = motion[interval.upperBound - 1].time
            let near = Array(between(near, first - 0.55, last + 0.20, by: \.time))
            let far = Array(between(far, first - 0.55, last + 0.20, by: \.time))
            guard !near.isEmpty, !far.isEmpty, near.count >= 2 || far.count >= 3 else { return nil }
            let starts = near.flatMap { a in
                far.compactMap { b in (0.12...1.05).contains(abs(b.time - a.time)) ? min(a.time, b.time) : nil }
            }
            guard let initiation = starts.min() else { return nil }
            let begin = (min(first - 0.23, initiation - 0.34) * 100).rounded() / 100
            return ActivityWindow(begin: begin, end: ((last + 0.47) * 100).rounded() / 100,
                                  activeStart: (first * 100).rounded() / 100, near: near, far: far)
        }
    }

    private static func visibleReset(near: [BodyFrame], far: [BodyFrame], start: Double, before end: Double) -> Double? {
        for frame in between(near, start + 1.60, end - 0.10, by: \.time) {
            let t = frame.time
            func rise(_ body: [BodyFrame]) -> Double? {
                let earlier = between(body, t - 0.60, t - 0.14, by: \.time).compactMap(\.headHeight)
                let later = between(body, t + 0.08, t + 0.48, by: \.time).compactMap(\.headHeight)
                guard earlier.count >= 3, later.count >= 3, let a = median(earlier), let b = median(later) else { return nil }
                return a - b
            }
            guard let a = rise(near), let b = rise(far), a >= 0.022, b >= 0.019 else { continue }
            let nearReply = between(near, t + 0.12, t + 0.73, by: \.time).contains { $0.arm >= 0.62 }
            let farReply = between(far, t + 0.12, t + 0.73, by: \.time).contains { $0.arm >= 0.40 }
            if !nearReply || !farReply { return t + 0.58 }
        }
        return nil
    }

    private static func continueThroughOcclusion(_ stop: Double, limit: Double, sound: [Double],
                                                  motion: [Motion], near: [Stroke], far: [Stroke],
                                                  farBody: [BodyFrame]) -> Double {
        var end = stop
        for time in between(sound, stop - 0.12, limit - 0.25, by: \.self) {
            guard time <= end + 1.25 else { break }
            let local = between(motion, time - 0.22, time + 0.22, by: \.time)
            let nearMotion = local.map(\.near).max() ?? 0
            let farMotion = local.map(\.far).max() ?? 0
            let nearSwing = between(near, time - 0.19, time + 0.19, by: \.time).contains { $0.strength >= 0.41 }
            let farSwing = between(far, time - 0.25, time + 0.25, by: \.time).contains { $0.strength >= 0.40 }
            let farReady = between(farBody, time - 0.27, time + 0.15, by: \.time).contains(where: \.facingTable)
            let occludedReply = (farSwing && farMotion >= 0.10) ||
                (nearMotion >= 0.245 && farMotion >= 0.060 && (farReady || nearMotion >= 0.260))
            if (nearSwing && farMotion >= 0.052) || (farSwing && nearMotion >= 0.093) ||
                (nearMotion >= 0.183 && farMotion >= 0.096) || occludedReply {
                end = min(limit, max(end, time + 0.42))
            }
        }
        return end
    }

    private static func runs(_ mask: [Bool], value: Bool) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var begin: Int?
        for (index, item) in mask.enumerated() {
            if item == value {
                if begin == nil { begin = index }
            } else if let start = begin {
                result.append(start..<index)
                begin = nil
            }
        }
        if let begin { result.append(begin..<mask.count) }
        return result
    }

    private static func between<T>(_ items: [T], _ start: Double, _ end: Double,
                                   by key: KeyPath<T, Double>) -> ArraySlice<T> {
        items[items.firstIndex(atOrAfter: start, by: key)...].prefix { $0[keyPath: key] <= end }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

// The two ends are physical image regions. Never map a forehand from screen
// left/right alone: both handedness and a change of ends reverse that mapping.
extension ServeActivityDetector {
    static func strokePosition(in frames: [Frame], bounds: ServePoseBounds,
                               side: MatchSide, ball: BallSample) -> ReviewStroke.CourtPosition? {
        let near = (side == .left) == bounds.nearOnLeft
        let aspect = Double(bounds.aspect)
        let contact = Joint(x: ball.point.x, y: ball.point.y, confidence: 1)
        let local = frames.filter { abs($0.time - ball.time) <= 0.19 }
        func classify(right: Bool) -> ReviewStroke.CourtPosition? {
            var samples: [(time: Double, x: Double, y: Double, distance: Double, offset: Double, scale: Double)] = []
            for frame in local {
                let body = near ? frame.near : frame.far
                guard let leftShoulder = body.leftShoulder, let rightShoulder = body.rightShoulder,
                      let root = body.root, let neck = body.neck,
                      let wrist = right ? body.rightWrist : body.leftWrist,
                      let elbow = right ? body.rightElbow : body.leftElbow,
                      [leftShoulder, rightShoulder, root, neck, wrist, elbow].allSatisfy({ $0.confidence >= 0.5 })
                else { continue }
                let length = root.distance(from: neck, aspect: aspect)
                let shoulder = right ? rightShoulder : leftShoulder
                let other = right ? leftShoulder : rightShoulder
                let dx = (shoulder.x - other.x) * aspect, dy = shoulder.y - other.y
                let span = hypot(dx, dy)
                guard length > 0.055, root.y > neck.y, (0.33...1.15).contains(span / length),
                      abs(dx) > 1.5 * abs(dy),
                      (0.10...0.85).contains(wrist.distance(from: elbow, aspect: aspect) / length),
                      (0.10...0.90).contains(elbow.distance(from: shoulder, aspect: aspect) / length)
                else { continue }
                let x = (wrist.x - (shoulder.x + other.x) / 2) * aspect
                let y = wrist.y - (shoulder.y + other.y) / 2
                let distance = wrist.distance(from: contact, aspect: aspect) / length
                if abs(frame.time - ball.time) <= 0.06,
                   let free = right ? body.leftWrist : body.rightWrist, free.confidence > 0.4,
                   free.distance(from: contact, aspect: aspect) / length < distance + 0.16 { return nil }
                samples.append((frame.time, x / length, y / length, distance,
                                (x * dx + y * dy) / (span * length), length))
            }
            guard let first = samples.first, let last = samples.last,
                  first.time <= ball.time - 0.055, last.time >= ball.time + 0.035,
                  samples.allSatisfy({ (0.78...1.28).contains($0.scale / first.scale) }),
                  let hit = samples.min(by: { abs($0.time - ball.time) < abs($1.time - ball.time) }),
                  abs(hit.time - ball.time) <= 0.052, hit.distance <= 0.46 else { return nil }
            let close = samples.filter { abs($0.time - ball.time) <= 0.105 }
            guard close.count >= 3, let start = close.first, let end = close.last,
                  start.time < ball.time, end.time > ball.time,
                  zip(close, close.dropFirst()).allSatisfy({ a, b in
                      b.time - a.time <= 0.095 && hypot(b.x - a.x, b.y - a.y) <= 0.80
                  }),
                  hypot(end.x - start.x, end.y - start.y) >= 0.19 else { return nil }
            if close.allSatisfy({ $0.offset >= 0.19 }) { return .forehand }
            if close.allSatisfy({ $0.offset <= -0.17 }) { return .backhand }
            return nil
        }
        let votes = [classify(right: true), classify(right: false)].compactMap { $0 }
        return votes.count == 1 ? votes.first : nil
    }
}

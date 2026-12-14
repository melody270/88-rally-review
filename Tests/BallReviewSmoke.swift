import AVFoundation
import Foundation

@main @MainActor
struct BallReviewSmoke {
    static func main() async throws {
        let samples = [0.0, 0.033, 0.067, 0.4, 0.433].map { BallSample(time: $0, point: CGPoint(x: $0, y: 0.5)) }
        precondition(BallTrail.visible(in: [samples], at: 0.067).count == 3)
        precondition(BallTrail.visible(in: [samples], at: 0.3).isEmpty)
        precondition(BallTrail.visible(in: [samples], at: 0.4).count == 1)
        precondition(BallTrail.visible(in: [Array(samples.prefix(1)), Array(samples.dropFirst())], at: 0.033).count == 1)
        let geometry = VideoGeometry(naturalSize: CGSize(width: 1920, height: 1080), orientation: .identity, frameRate: 30)
        let crop = FrameCrop(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), aspect: .free)
        let mapped = BallTrail.project([CGPoint(x: 0.375, y: 0.5)], geometry: geometry, leveling: .init(), crop: crop, spanCrop: nil)
        precondition(mapped == [CGPoint(x: 0.25, y: 0.5)])
        let vertical = FrameCrop.full.changingAspect(to: .portrait, in: geometry.naturalSize)
        let bottom = BallTrail.project([CGPoint(x: 0.5, y: 1)], geometry: geometry, leveling: .init(),
                                       crop: vertical, spanCrop: vertical)
        precondition(abs(bottom[0].y - 1) < 0.0001)
        let center = BallTrail.project([CGPoint(x: 0.5, y: 0.5)], geometry: geometry.rotated(1),
                                       leveling: .init(degrees: 10), crop: .full, spanCrop: nil)
        precondition(abs(center[0].x - 0.5) < 0.0001 && abs(center[0].y - 0.5) < 0.0001)
        print("PASS: 球迹定位、断轨、分段和裁剪")
        guard CommandLine.arguments.count > 1 else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent("input.rallyproject")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: copy)
        let model = StudioModel(recoveryURL: directory.appendingPathComponent("recovery.rallyproject"))
        model.openProject(copy)
        try await idle(model)
        if model.page == .selectRanges { model.openCrop() }
        if model.page == .cropFrame { model.openGameSetup() }
        if model.page == .markGames { model.enterEditor() }
        precondition(model.showingEditor && model.scoringTable != nil)
        let cuts = model.rallies, board = model.scoreboard
        let initial = model.timelineEvents
        model.requestTimelineEvents(trackingBall: true)
        precondition(model.operation == StudioModel.ballReviewOperation)
        model.cancel()
        try await idle(model)
        precondition(model.timelineEvents == initial && model.rallies == cuts && model.scoreboard == board)
        let started = Date()
        model.requestTimelineEvents(trackingBall: true)
        try await idle(model)
        precondition(model.hasBallTracks && model.rallies == cuts && model.scoreboard == board)
        print(model.status, Date().timeIntervalSince(started))
        let bounces = model.timelineEvents!.filter { $0.kind == .bounce && $0.reason.contains("BlurBall") }
        precondition(!bounces.isEmpty)
        let event = bounces[0]
        model.reviewEvent(event, decision: .exclude)
        precondition(model.timelineEvents!.contains { $0.id == event.id && $0.status == .excluded })
        let result = directory.appendingPathComponent("review.rallyproject")
        try model.saveProject(to: result)
        let restored = StudioModel(recoveryURL: directory.appendingPathComponent("reopen.rallyproject"))
        restored.openProject(result)
        try await idle(restored)
        precondition(restored.rallies == cuts && restored.scoreboard == board && restored.hasBallTracks)
        precondition(restored.timelineEvents!.contains { $0.id == event.id && $0.status == .excluded })
        restored.reviewEvent(event, decision: nil)
        precondition(restored.timelineEvents!.contains { $0.id == event.id && $0.status == event.status })
        for candidate in bounces {
            restored.seek(to: candidate.time)
            if !restored.previewBallTrail.isEmpty { break }
        }
        precondition(!restored.previewBallTrail.isEmpty)
        restored.showsBallTrail = false
        precondition(restored.previewBallTrail.isEmpty)
        try restored.saveProject(to: result)
        print("PASS: 取消、扫描、排除和恢复、保存重开、拖尾开关，剪点与比分未变", cuts.count, result.path)
    }

    static func idle(_ model: StudioModel) async throws {
        let deadline = Date().addingTimeInterval(900)
        while model.operation != nil {
            precondition(Date() < deadline)
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(model.errorMessage == nil, model.errorMessage ?? "")
    }
}

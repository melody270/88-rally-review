import SwiftUI

struct BallViews: View {
    let model: StudioModel
    let replay: BallFlight.Window
    private var shots: [BallFlight] { replay.contacts }
    let seek: (Double) -> Void
    @State private var yaw = -1.36
    @State private var elevation = 0.70
    @GestureState private var rotation = CGSize.zero

    var body: some View {
        HStack(spacing: 2) {
            viewport(top: false)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).updating($rotation) { drag, state, _ in
                    state = drag.translation
                }.onEnded { drag in
                    yaw += drag.translation.width / 100
                    elevation = tilt(drag.translation.height)
                })
                .onTapGesture(count: 2) { reset() }
                .overlay(alignment: .topTrailing) {
                    Button(action: reset) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                    .help("复位视角").accessibilityLabel("复位视角")
                }
                .help("拖动旋转，双击复位。高度由单机位估算，白虚线为后续轨迹，黄虚线为空档估计。")
            viewport(top: true)
                .help("点击落点定位原片。实心为检测，空心为存疑。")
        }
        .background(Color.white.opacity(0.12))
    }

    private func tilt(_ delta: CGFloat) -> Double { min(1.42, max(0.12, elevation - delta / 120)) }
    private func reset() { yaw = -1.36; elevation = 0.70 }

    private func viewport(top: Bool) -> some View {
        GeometryReader { geo in
            let camera = CourtCamera(size: geo.size, top: top, yaw: yaw + rotation.width / 100,
                                     tilt: tilt(rotation.height))
            Canvas { ctx, _ in
                camera.drawTable(in: &ctx)
            }
            .overlay { BallPlayback(model: model, camera: camera).allowsHitTesting(false) }
            .background(LinearGradient(colors: [Color(red: 0.065, green: 0.13, blue: 0.17),
                                                Color(red: 0.09, green: 0.19, blue: 0.23)],
                                       startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .topLeading) {
                Text(top ? "俯视 · 落点" : "透视 · 估算")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.88))
                    .padding(.leading, 8).padding(.top, 5)
            }
            .overlay(alignment: .bottomTrailing) {
                if replay.paths.isEmpty {
                    Text(shots.isEmpty ? "暂无落点" : "仅落点")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.78)).padding(5)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let location = tap.location
                let near = shots.map { shot in
                    let point = camera.project(shot.contact)
                    return (shot.time, hypot(point.x - location.x, point.y - location.y))
                }.min { $0.1 < $1.1 }
                if let near, near.1 < 14 { seek(near.0) }
            }, including: top ? .gesture : .none)
        }
    }
}

struct CourtCamera: Equatable {
    typealias Point = BallFlight.Point
    let top: Bool
    let yaw, elevation: Double
    let scale: Double
    let center: CGPoint

    init(size: CGSize, top: Bool, yaw: Double, tilt: Double) {
        self.top = top
        self.yaw = top ? -.pi / 2 : yaw
        elevation = top ? .pi / 2 : tilt
        let c = top ? 0 : abs(cos(yaw)), s = top ? 1 : abs(sin(yaw))
        let width = 2.74*c + 1.525*s
        let height = (1.525*c + 3.77*s) * sin(elevation) + 0.33 * cos(elevation)
        let inset = min(20, size.height * 0.16)
        scale = max(0, min((size.width - 16) / width, (size.height - inset - 10) / height)) * (top ? 1 : 0.90)
        center = CGPoint(x: size.width / 2, y: (size.height + inset - 3) / 2 + (top ? 0 : 0.085 * scale))
    }

    func project(_ p: Point) -> CGPoint {
        let along = p.x * cos(yaw) - p.y * sin(yaw)
        let depth = p.x * sin(yaw) + p.y * cos(yaw)
        let k = top ? scale : scale / (1 - (depth * cos(elevation) + p.z * sin(elevation)) / 9)
        return CGPoint(x: center.x + along * k, y: center.y + (depth * sin(elevation) - p.z * cos(elevation)) * k)
    }

    func drawTable(in ctx: inout GraphicsContext) {
        func path(_ points: [Point], close: Bool = false) -> Path {
            Path { result in
                result.addLines(points.map(project))
                if close { result.closeSubpath() }
            }
        }
        let x = 1.37, y = 0.7625, h = 0.1525
        let corners: [Point] = [[-x,-y,0],[x,-y,0],[x,y,0],[-x,y,0]]
        if !top {
            for i in 0..<4 {
                let a = corners[i], b = corners[(i+1)%4], drop = Point(0,0,0.06)
                ctx.fill(path([a,b,b-drop,a-drop], close: true), with: .color(.black.opacity(0.65)))
            }
        }
        let surface = path(corners, close: true)
        ctx.fill(surface, with: .color(Color(red: 0.085, green: 0.39, blue: 0.51)))
        ctx.stroke(surface, with: .color(.white.opacity(0.9)), lineWidth: 1.2)
        ctx.stroke(path([[-x,0,0],[x,0,0]]), with: .color(.white.opacity(0.65)), lineWidth: 0.7)
        let n = y + 0.09
        if !top {
            let net = path([[0,-n,0],[0,n,0],[0,n,h],[0,-n,h]], close: true)
            ctx.fill(net, with: .color(.black.opacity(0.47)))
            ctx.stroke(net, with: .color(.white.opacity(0.50)), lineWidth: 0.8)
        }
        ctx.stroke(path([[0,-n,h],[0,n,h]]), with: .color(.white), lineWidth: 1.6)

    }

    func paths(for replay: BallFlight.Window) -> [CGPath] {
        let paths = BallPlayback.Ink.court.map { _ in CGMutablePath() }
        func dot(_ index: Int, _ p: Point, _ r: CGFloat) {
            let c = project(p)
            paths[index].addEllipse(in: CGRect(x: c.x-r, y: c.y-r, width: 2*r, height: 2*r))
        }
        let ball = replay.ball
        var estimated = false
        for samples in replay.paths where samples.count > 1 {
            let split = samples.firstIndex(atOrAfter: replay.time, by: \.time)
            var before = samples[..<split].map { project($0.point) }
            var after = samples[split...].map { project($0.point) }
            if let ball, samples[0].time <= replay.time && replay.time <= samples[samples.count-1].time {
                estimated = samples[0].estimated
                before.append(project(ball))
                after.insert(project(ball),at: 0)
            }
            if before.count > 1 { paths[samples[0].estimated ? 2 : 1].addLines(between: before) }
            if after.count > 1 { paths[0].addLines(between: after) }
        }
        for shot in replay.contacts {
            dot(shot.uncertain ? 4 : 3, shot.contact, 3)
            if abs(shot.time - replay.time) < 0.12 { dot(5, shot.contact, 6) }
        }
        if let ball {
            if !top {
                paths[6].move(to: project(Point(ball.x,ball.y,0)))
                paths[6].addLine(to: project(ball))
            }
            dot(estimated ? 8 : 7, ball, 3.7)
        }
        return paths
    }
}

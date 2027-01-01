// Append this test to a temporary copy of StudioApp.swift without its @main
// line, then compile that copy with the other app sources in Swift 6 mode.
// This exercises the real private choice view with events local to a test panel.
import AppKit
import SwiftUI

@main @MainActor
struct ReasonClickSmoke {
    static var writes: [StrokeReview] = []

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await run()
            print("PASS: hover, stray release and dragging do not save. One click saves once.")
            exit(0)
        }
        app.run()
    }

    static func run() async {
        let reason = StrokeReview(stroke: .third, scenario: "拉球失误")
        let choice = ReasonChoice(entry: reason, label: reason.padTitle, current: true,
                                  hand: .backhand, choose: { writes.append($0) })
        let view = NSHostingView(rootView: choice.frame(width: 320, height: 50))
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 320, height: 50),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.01
        panel.contentView = view
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(200))

        func send(_ type: NSEvent.EventType, _ x: CGFloat) {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 25), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1, pressure: 1)!
            panel.sendEvent(event)
            if type == .mouseMoved { view.mouseMoved(with: event) }
        }

        let text: CGFloat = 120, forehand: CGFloat = 268, backhand: CGFloat = 302
        for x in [text, forehand, backhand] { send(.mouseMoved, x) }
        send(.leftMouseUp, forehand)
        precondition(writes.isEmpty)
        for (from, to) in [(forehand, text), (text, forehand), (backhand, forehand), (forehand - 9, forehand + 9), (text, text + 30)] {
            send(.leftMouseDown, from)
            send(.leftMouseDragged, to)
            send(.leftMouseUp, to)
            try? await Task.sleep(for: .milliseconds(30))
            precondition(writes.isEmpty, "Movement saved an annotation")
        }
        for x in [text, forehand, backhand] {
            send(.leftMouseDown, x)
            send(.leftMouseUp, x)
            try? await Task.sleep(for: .milliseconds(30))
        }
        precondition(writes == [reason, reason.atPosition(.forehand), reason.atPosition(.backhand)])
    }
}

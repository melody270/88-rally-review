// Compile with the DoubleClickButton declaration from StudioApp.swift.
import SwiftUI
import AppKit

@main @MainActor
struct DoubleClickSmoke {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            await test()
            print("PASS: single clicks and switching controls are safe. Each double click commits once.")
            exit(0)
        }
        app.run()
    }

    static func test() async {
        var changes: [String] = []
        let controls = HStack(spacing: 0) {
            DoubleClickButton { changes.append("point") } label: { Text("+1").frame(width: 80, height: 40) }
                .onTapGesture { }
            DoubleClickButton { changes.append("serve") } label: { Text("发球").frame(width: 80, height: 40) }
                .contextMenu { Button("换发规则") {} }
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: controls)
        panel.alphaValue = 0.01
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(250))

        func click(_ x: CGFloat, count: Int = 1) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 20),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1)!)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await click(40)
        await click(120)
        try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1))
        precondition(changes.isEmpty)
        await click(40)
        precondition(changes.isEmpty)
        await click(40, count: 2)
        precondition(changes == ["point"])
        await click(120)
        precondition(changes == ["point"])
        await click(120, count: 2)
        precondition(changes == ["point", "serve"])
    }
}

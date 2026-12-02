import AppKit
import SwiftUI

/// Dev-only helper (DEEPBLACK_SNAPSHOT=1): briefly shows the settings panel in a normal window,
/// so it can be captured with `screencapture -l <window id>` (the id is printed to stderr).
enum Snapshot {
    private static var window: NSWindow?

    static func show<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = .windowBackgroundColor
        w.contentView = host
        w.setFrameOrigin(NSPoint(x: 20, y: 80))   // briefly visible, bottom-left of the main screen
        w.orderFrontRegardless()
        window = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            host.layoutSubtreeIfNeeded()
            FileHandle.standardError.write(Data("snapshot window: \(w.windowNumber)\n".utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { w.orderOut(nil); window = nil }
        }
    }
}

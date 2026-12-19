import AppKit

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}

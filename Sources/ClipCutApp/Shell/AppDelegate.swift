import AppKit

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var toolbar: RecorderToolbarController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The recording toolbar is the first thing ClipCut shows.
        let toolbar = RecorderToolbarController(model: RecorderToolbarModel())
        toolbar.show(takingFocus: false)
        self.toolbar = toolbar
    }

    /// Clicking ClipCut in the Dock brings the toolbar back after it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let toolbar, !toolbar.isVisible { toolbar.show(takingFocus: true) }
        return true
    }
}

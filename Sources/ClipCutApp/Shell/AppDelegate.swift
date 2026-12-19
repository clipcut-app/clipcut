import AppKit

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared with the menu bar menu.
    let toolbarModel = RecorderToolbarModel()
    private var toolbar: RecorderToolbarController?
    private var hotKeys: GlobalHotKeys?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The recording toolbar is the first thing ClipCut shows.
        let toolbar = RecorderToolbarController(model: toolbarModel)
        toolbar.show(takingFocus: false)
        self.toolbar = toolbar

        let hotKeys = GlobalHotKeys { [weak self] shortcut in
            switch shortcut {
            case .toggleToolbar: self?.toggleToolbar()
            }
        }
        hotKeys.register()
        self.hotKeys = hotKeys
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeys?.unregister()
    }

    /// ⇧⌘1: opened this way, the bar takes keyboard focus.
    func toggleToolbar() {
        guard let toolbar else { return }
        if toolbar.isVisible { toolbar.hide() } else { toolbar.show(takingFocus: true) }
    }

    /// The menu's Show: a bar already showing keeps its place and takes focus.
    func showToolbar() {
        guard let toolbar else { return }
        if toolbar.isVisible { toolbar.focus() } else { toolbar.show(takingFocus: true) }
    }

    /// Clicking ClipCut in the Dock brings the toolbar back after it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let toolbar, !toolbar.isVisible { toolbar.show(takingFocus: true) }
        return true
    }
}

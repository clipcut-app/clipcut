import AppKit
import ClipCutCore

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared with the menu bar menu.
    let toolbarModel: RecorderToolbarModel
    private(set) var toolbar: RecorderToolbarController?
    private var hotKeys: GlobalHotKeys?
    let editors = EditorWindows()
    private let engine: CaptureEngine
    private let defaults: UserDefaults

    override convenience init() {
        self.init(engine: CaptureEngine())
    }

    /// Tests pass an engine with a synthetic source and their own defaults.
    init(engine: CaptureEngine, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        toolbarModel = RecorderToolbarModel(defaults: defaults)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The recording toolbar is the first thing ClipCut shows.
        let toolbar = RecorderToolbarController(model: toolbarModel, defaults: defaults)
        toolbar.engine = engine
        // Stop opens the recording just saved.
        toolbar.onOpenEditor = { [weak self] wasPressed in
            guard let self, let package = engine.package else { return }
            openInFront(package, takingKeyboard: wasPressed)
        }
        toolbar.show(takingFocus: false)
        self.toolbar = toolbar

        let hotKeys = GlobalHotKeys { [weak self] shortcut in
            switch shortcut {
            case .toggleToolbar: self?.toggleToolbar()
            case .toggleRecording: self?.toolbar?.toggleRecording()
            }
        }
        hotKeys.onEscape = { [weak self] in self?.toolbar?.escapeCountdown() }
        hotKeys.register()
        self.hotKeys = hotKeys
        toolbar.onCountdown = { [weak hotKeys] counting in hotKeys?.holdEscape(counting) }
    }

    /// A `.clipcut` package opened from Finder opens in an editor window.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL && url.pathExtension.lowercased() == ProjectFile.packageExtension {
            openInFront(url, takingKeyboard: true)
        }
    }

    /// Opens a recording and brings its window in front of every other app. The toolbar
    /// never activates ClipCut, so when a recording ends the app that was being filmed is
    /// still in front. Without `takingKeyboard` that app stays active under the editor.
    private func openInFront(_ package: URL, takingKeyboard: Bool) {
        // At once, while the press that asked for it is fresh, and so an alert about a
        // project that can't be read is in front too. Plain `activate()` is only a request
        // the app in front may leave unanswered.
        if takingKeyboard { NSApp.activate(ignoringOtherApps: true) }
        Task {
            await editors.open(package)
            // On top also while another app is active.
            editors.controller(for: package)?.window.orderFrontRegardless()
        }
    }

    /// Edits are written half a second after they are made; quitting writes any still waiting.
    /// A volume that stops answering mid-write cannot hold up quitting, logout or shutdown:
    /// ClipCut quits after `quitWaitLimit` whatever the writes are doing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // An MP4 being saved asks in its window first, and this quit (or logout or restart)
        // is cancelled, as document apps do. Stop and close quits again once the save has
        // ended, or after the save's close limit if it doesn't end; Keep saving stays open.
        if editors.askToQuit(then: { NSApp.terminate(nil) }) { return .terminateCancel }
        quitAnswered = false
        Task {
            // A recording keeps what was filmed, as Stop would; a save or discard under way
            // finishes first.
            await engine.finish()
            await editors.saveAll()
            answerQuit(sender)
        }
        Task {
            try? await Task.sleep(for: Self.quitWaitLimit)
            answerQuit(sender)
        }
        return .terminateLater
    }

    static let quitWaitLimit = Duration.seconds(5)
    private var quitAnswered = false

    private func answerQuit(_ sender: NSApplication) {
        guard !quitAnswered else { return }
        quitAnswered = true
        sender.reply(toApplicationShouldTerminate: true)
    }

    /// Back from System Settings: Record turns on as soon as Screen Recording is allowed.
    func applicationDidBecomeActive(_ notification: Notification) {
        toolbar?.checkScreenAccess()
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

    /// Closing the last editor window leaves ClipCut running with the toolbar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking ClipCut in the Dock brings the toolbar back after it was closed. With an
    /// editor open the click is for the editor, and the toolbar stays hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let toolbar, !toolbar.isVisible, !editors.hasOpenWindow { toolbar.show(takingFocus: true) }
        return true
    }
}

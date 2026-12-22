import AppKit
import ClipCutCore

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared with the menu bar menu.
    let toolbarModel = RecorderToolbarModel()
    private var toolbar: RecorderToolbarController?
    private var hotKeys: GlobalHotKeys?
    let editors = EditorWindows()
    private let engine = CaptureEngine()

    /// Set when another copy of ClipCut was open already. This one then hands over to it
    /// and quits, without showing anything or reading the screen.
    private var openedFirst: NSRunningApplication?
    private var recordingsToHandOver: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        openedFirst = OtherCopy.openedFirst
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let openedFirst {
            Task {
                await OtherCopy.handOver(recordingsToHandOver, to: openedFirst)
                NSApp.terminate(nil)
            }
            return
        }
        // The recording toolbar is the first thing ClipCut shows.
        let toolbar = RecorderToolbarController(model: toolbarModel)
        toolbar.engine = engine
        // Stop opens the recording just saved.
        toolbar.onOpenEditor = { [weak self] in
            guard let self, let package = engine.package else { return }
            Task { await self.editors.open(package) }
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
            // A recording that opened the app comes before `applicationDidFinishLaunching`.
            if openedFirst != nil {
                recordingsToHandOver.append(url)
            } else {
                Task { await editors.open(url) }
            }
        }
    }

    /// Edits are written half a second after they are made; quitting writes any still waiting.
    /// A volume that stops answering mid-write cannot hold up quitting, logout or shutdown:
    /// ClipCut quits after `quitWaitLimit` whatever the writes are doing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Nothing was opened or recorded.
        if openedFirst != nil { return .terminateNow }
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

    /// Clicking ClipCut in the Dock brings the toolbar back after it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let toolbar, !toolbar.isVisible { toolbar.show(takingFocus: true) }
        return true
    }
}

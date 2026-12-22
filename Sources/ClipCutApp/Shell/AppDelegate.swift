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

    private let onlyCopy = OnlyCopy.ofThisApp()
    /// Another copy of ClipCut that was open already. While it is set this copy shows nothing
    /// and never reads the screen.
    private var otherCopy: OnlyCopy.Other?
    /// Recordings this copy was asked to open while there was another one.
    private var recordingsWaiting: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        otherCopy = onlyCopy?.claim()
        // ClipCut is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if otherCopy == nil { start() } else { Task { await makeWayForOtherCopy() } }
    }

    /// Hands over to the copy that was open already, and quits. If that one is quitting
    /// itself, this one waits for it to end and then opens as usual.
    private func makeWayForOtherCopy() async {
        // Quitting takes at most `quitWaitLimit`. After twice that the other copy is stuck.
        let clock = ContinuousClock()
        let limit = clock.now + Self.quitWaitLimit * 2
        while otherCopy?.isQuitting == true || otherCopy?.processID == nil, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(100))
            otherCopy = onlyCopy?.claim()
            if otherCopy == nil {
                start()
                let recordings = recordingsWaiting
                recordingsWaiting = []
                application(NSApp, open: recordings)
                return
            }
        }
        guard let otherCopy else { return }
        var tried: Set<String> = []
        var notOpened = false
        repeat {
            // macOS can bring a recording back here, when both copies are the same app on
            // the disk and it picks this one. Another can also be opened meanwhile.
            let recordings = recordingsWaiting.filter { !tried.contains($0.standardizedFileURL.path) }
            if recordings.count < recordingsWaiting.count { notOpened = true }
            recordingsWaiting = []
            tried.formUnion(recordings.map(\.standardizedFileURL.path))
            let isAsked = await OnlyCopy.handOver(recordings, to: otherCopy)
            if !isAsked, !recordings.isEmpty { notOpened = true }
            if !recordings.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        } while !recordingsWaiting.isEmpty
        if notOpened {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Another copy of ClipCut is open. Quit it, then open the recording again."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    private func start() {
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
            if otherCopy != nil {
                recordingsWaiting.append(url)
            } else {
                Task { await editors.open(url) }
            }
        }
    }

    /// Edits are written half a second after they are made; quitting writes any still waiting.
    /// A volume that stops answering mid-write cannot hold up quitting, logout or shutdown:
    /// ClipCut quits after `quitWaitLimit` whatever the writes are doing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Nothing was opened or recorded, and the file is the other copy's.
        if otherCopy != nil { return .terminateNow }
        // An MP4 being saved asks in its window first, and this quit (or logout or restart)
        // is cancelled, as document apps do. Stop and close quits again once the save has
        // ended, or after the save's close limit if it doesn't end; Keep saving stays open.
        if editors.askToQuit(then: { NSApp.terminate(nil) }) { return .terminateCancel }
        quitAnswered = false
        onlyCopy?.willQuit()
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

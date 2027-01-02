import AppKit
import SymlCore

/// App-wide setup that has to happen before the first window opens.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Shared with the menu bar menu and the Settings window.
    let toolbarModel: RecorderToolbarModel
    private(set) var toolbar: RecorderToolbarController?
    private var hotKeys: GlobalHotKeys?
    let editors: EditorWindows
    let settings: SettingsWindowController
    /// Made when it is first asked for, as it then reads what this Mac is.
    private(set) lazy var report = ReportWindowController(
        model: ReportModel(system: .init(details: { [weak self] in .ofThisMac(lastError: self?.lastError) })))
    /// The last error shown, for a report. It is written nowhere and gone when Syml quits.
    private(set) var lastError: ReportedError? {
        // The window may be open, while what failed is tried again.
        didSet { if lastError != oldValue { report.model.refresh() } }
    }
    private let engine: CaptureEngine
    private let defaults: UserDefaults
    private let onlyCopy: OnlyCopy?

    override convenience init() {
        let saveFolder = SaveFolder()
        self.init(
            engine: CaptureEngine(saveFolder: saveFolder), saveFolder: saveFolder,
            editors: EditorWindows(makeModel: { opened, wasCutShort in
                EditorModel(opened, savesTo: { MP4Saver.Destination(saveFolder) }, wasCutShort: wasCutShort)
            }),
            onlyCopy: .ofThisApp())
    }

    /// Tests pass an engine with a synthetic source and their own defaults, and run beside
    /// other copies.
    init(
        engine: CaptureEngine, saveFolder: SaveFolder? = nil, editors: EditorWindows = EditorWindows(),
        defaults: UserDefaults = .standard, onlyCopy: OnlyCopy? = nil
    ) {
        self.engine = engine
        toolbarModel = RecorderToolbarModel(defaults: defaults)
        settings = SettingsWindowController(
            model: SettingsModel(folder: saveFolder ?? SaveFolder(defaults: defaults)), recorder: toolbarModel,
            loginItem: LoginItem())
        self.editors = editors
        self.defaults = defaults
        self.onlyCopy = onlyCopy
        super.init()
        let note: @MainActor (ReportedError) -> Void = { [weak self] in self?.lastError = $0 }
        toolbarModel.onError = note
        editors.onError = note
        settings.onError = note
        editors.onReport = { [weak self] in self?.showReport(of: $0) }
        editors.canReport = { [toolbarModel] in toolbarModel.phase == .idle }
    }

    /// Another copy of Syml that was open already. While it is set this copy shows only its
    /// menu bar icon and never reads the screen.
    private var otherCopy: OnlyCopy.Other?
    /// Recordings this copy was asked to open while there was another one.
    private var recordingsWaiting: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        otherCopy = onlyCopy?.claim()
        // Syml is dark in both system appearances, title bars and menus included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    /// Opened by macOS at login, Syml waits in the menu bar.
    private var openedAtLogin = false
    /// The event that opened Syml, there to read until launching has finished. Tests
    /// replace it.
    var launchEvent: () -> NSAppleEventDescriptor? = { NSAppleEventManager.shared().currentAppleEvent }

    func applicationDidFinishLaunching(_ notification: Notification) {
        openedAtLogin = LoginItem.opened(by: launchEvent())
        if otherCopy == nil { start() } else { Task { await makeWayForOtherCopy() } }
    }

    /// Hands over to the copy that was open already, and quits. If that one ends first, this
    /// one opens as usual.
    private func makeWayForOtherCopy() async {
        let clock = ContinuousClock()
        var waitingFor: OnlyCopy.Other?
        var began = clock.now
        var passedOn: [URL] = []
        while let other = otherCopy {
            guard !other.isQuitting, let app = other.app else {
                if other != waitingFor { (waitingFor, began) = (other, clock.now) }
                // Quitting takes at most `quitWaitLimit`. After twice that the other copy is
                // stuck. One that isn't quitting has only to say which process it is.
                let limit = other.isQuitting ? Self.quitWaitLimit * 2 : OnlyCopy.answerLimit
                guard clock.now - began < limit else { return giveUp(leaving: recordingsWaiting) }
                try? await Task.sleep(for: .milliseconds(100))
                otherCopy = onlyCopy?.claim()
                continue
            }
            let recordings = recordingsWaiting
            recordingsWaiting = []
            let isAsked = await OnlyCopy.handOver(recordings, to: app)
            passedOn += recordings
            // macOS can bring a recording back here, when both copies are the same app on the
            // disk and it picks this one. Another can also be opened meanwhile.
            if !recordings.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            let paths = Set(passedOn.map(\.standardizedFileURL.path))
            let new = recordingsWaiting.filter { !paths.contains($0.standardizedFileURL.path) }
            otherCopy = onlyCopy?.claim()
            guard let otherCopy, !otherCopy.isQuitting else {
                // It ended, or is about to, and may not have opened them.
                recordingsWaiting = passedOn + new
                passedOn = []
                waitingFor = nil
                continue
            }
            guard isAsked, new.count == recordingsWaiting.count else { return giveUp(leaving: passedOn) }
            if recordingsWaiting.isEmpty { return NSApp.terminate(nil) }
        }
        start()
        let recordings = recordingsWaiting
        recordingsWaiting = []
        application(NSApp, open: recordings)
    }

    /// Says that the other copy could not be asked, and quits.
    private func giveUp(leaving recordings: [URL]) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText =
            recordings.isEmpty
            ? "Another copy of Syml is open but isn’t answering. Quit it, then open this one again."
            : "Another copy of Syml is open. Quit it, then open the recording again."
        alert.addButton(withTitle: "OK")
        // The other copy may have come to the front.
        NSApp.activate()
        alert.runModal()
        NSApp.terminate(nil)
    }

    private func start() {
        // The recording toolbar is the first thing Syml shows, except at login.
        let toolbar = RecorderToolbarController(model: toolbarModel, defaults: defaults)
        toolbar.engine = engine
        editors.isRecording = { [engine] in await engine.isRecording(into: $0) }
        editors.alerts.recordingIsOver = { [toolbarModel] in await toolbarModel.becomesIdle() }
        // Stop opens the recording just saved.
        toolbar.onOpenEditor = { [weak self] wasPressed, wasCutShort in
            guard let self, let package = engine.package else { return }
            openInFront(package, takingKeyboard: wasPressed, wasCutShort: wasCutShort)
        }
        toolbar.onWillRecord = { [weak self] in
            self?.settings.close()
            self?.report.close()
        }
        toolbar.onShowSettings = { [weak self] in self?.showSettings() }
        toolbar.onReport = { [weak self] in self?.showReport(of: $0) }
        if !openedAtLogin { toolbar.show(takingFocus: false) }
        self.toolbar = toolbar

        let hotKeys = GlobalHotKeys { [weak self] shortcut in
            // A toolbar that was open under the preview is not one to hide.
            let covered = self?.editors.leaveFullScreenPreview()
            switch shortcut {
            case .toggleToolbar:
                if let covered, let bar = self?.toolbar?.panel.frame, covered.intersects(bar) {
                    self?.showToolbar()
                } else {
                    self?.toggleToolbar()
                }
            case .toggleRecording: self?.toolbar?.toggleRecording()
            }
        }
        hotKeys.onEscape = { [weak self] in self?.toolbar?.escapeCountdown() }
        hotKeys.register()
        self.hotKeys = hotKeys
        toolbar.onCountdown = { [weak hotKeys] counting in hotKeys?.holdEscape(counting) }
    }

    /// A `.syml` package opened from Finder opens in an editor window.
    func application(_ application: NSApplication, open urls: [URL]) {
        let extensions = ProjectFile.readableExtensions
        for url in urls where url.isFileURL && extensions.contains(url.pathExtension.lowercased()) {
            if otherCopy != nil {
                recordingsWaiting.append(url)
            } else {
                openInFront(url, takingKeyboard: true)
            }
        }
    }

    /// Opens a recording and brings its window in front of every other app. The toolbar
    /// never activates Syml, so when a recording ends the app that was being filmed is
    /// still in front. Without `takingKeyboard` that app stays active under the editor.
    private func openInFront(_ package: URL, takingKeyboard: Bool, wasCutShort: Bool = false) {
        // At once, while the press that asked for it is fresh, and so an alert about a
        // project that can't be read is in front too. Plain `activate()` is only a request
        // the app in front may leave unanswered.
        if takingKeyboard { NSApp.activate(ignoringOtherApps: true) }
        Task {
            await editors.open(package, wasCutShort: wasCutShort)
            // On top also while another app is active.
            editors.controller(for: package)?.window.orderFrontRegardless()
            editors.alerts.editorOpened()
        }
    }

    /// Edits are written half a second after they are made; quitting writes any still waiting.
    /// A volume that stops answering mid-write cannot hold up quitting, logout or shutdown:
    /// Syml quits after `quitWaitLimit` whatever the writes are doing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Nothing was opened or recorded, and the file is the other copy's.
        if otherCopy != nil { return .terminateNow }
        // An MP4 being saved asks in its window first, and this quit (or logout or restart)
        // is cancelled, as document apps do. Its window closes and quits again once the save
        // has ended, or after the save's own limits if it doesn't end; Keep saving stays open.
        if editors.askToQuit(then: { Self.quitFromTheRunLoop() }) { return .terminateCancel }
        onlyCopy?.willQuit()
        editors.isQuitting = true
        Task {
            await finishWork(within: Self.quitWaitLimit)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quits as a menu does. After a save the call comes from a task on the main actor, and
    /// `.terminateLater` waits inside the call: no other task could start there, so the one that
    /// finishes the work and answers never would.
    private static func quitFromTheRunLoop() {
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    static let quitWaitLimit = Duration.seconds(5)

    /// Writes the edits still waiting and ends a recording, side by side: a recorder that
    /// takes longer than `limit` doesn't cost the edits, which take a moment. An MP4 that a
    /// closed window left on its way into place gets what is left of the time.
    func finishWork(within limit: Duration) async {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let edits = Task { await editors.saveAll() }
        Task {
            // A recording keeps what was filmed, as Stop would; a save or discard under way
            // finishes first.
            await engine.finish()
            await edits.value
            // Any made since. With none it returns at once.
            await editors.saveAll()
            await editors.finishMoves()
            end.finish()
        }
        Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
    }

    /// Back from System Settings: Record turns on as soon as Screen Recording is allowed.
    func applicationDidBecomeActive(_ notification: Notification) {
        toolbar?.checkScreenAccess()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeys?.unregister()
    }

    /// ⇧⌘1: opened this way, the toolbar takes keyboard focus.
    func toggleToolbar() {
        guard let toolbar else { return }
        if toolbar.isVisible { toolbar.hide() } else { toolbar.show(takingFocus: true) }
    }

    /// The menu's Show: a bar already showing keeps its place and takes focus.
    func showToolbar() {
        guard let toolbar else { return }
        if toolbar.isVisible { toolbar.focus() } else { toolbar.show(takingFocus: true) }
    }

    func showSettings() { showWindow(settings.show) }

    func showReport() { showWindow(report.show) }

    /// From the button beside `error`, which may not be the last one: another window can have
    /// shown one since.
    private func showReport(of error: ReportedError) {
        lastError = error
        showReport()
    }

    /// Shows Settings or Report a problem. Not from Record until the toolbar is back.
    private func showWindow(_ show: (_ toolbar: CGRect?) -> Void) {
        guard toolbarModel.phase == .idle, otherCopy == nil else { return }
        // A picker would cover the window.
        toolbar?.cancelPickers()
        // From the menu bar or the toolbar Syml may not be the app in front.
        NSApp.activate(ignoringOtherApps: true)
        show(toolbar?.coveredFrame)
    }

    /// Closing the last editor window leaves Syml running with the toolbar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking Syml in the Dock brings the toolbar back after it was closed. With an
    /// editor open the click is for the editor, and the toolbar stays hidden. A strip that was
    /// put away comes back either way, since the menu bar may have no room for Syml's icon,
    /// but leaves the keyboard to an open editor.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let toolbar else { return true }
        if toolbarModel.stripIsHidden {
            toolbar.showStrip(takingFocus: !editors.hasOpenWindow)
        } else if !toolbar.isVisible, !editors.hasOpenWindow {
            toolbar.show(takingFocus: true)
        }
        return true
    }
}

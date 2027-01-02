import Accessibility
import AppKit
import SymlCapture
import SymlCore

/// What the editor says or asks about a recording when there is no window to say it in.
struct EditorAlert: Equatable, Sendable {
    enum Button: String, Sendable {
        case ok = "OK"
        case open = "Open"
        case moveToTrash = "Move to Trash"
        case cancel = "Cancel"
        case showInFinder = "Show in Finder"
    }

    var text: String
    /// What VoiceOver reads for `text`: a length as "58 seconds" where that shows `0:58`.
    var spoken: String
    /// The first is the one Return presses.
    var buttons: [Button]
    /// Nobody has just asked for something that it answers, so it takes no keyboard: a Return
    /// meant for another window would press its button unread.
    private(set) var comesByItself = false
    /// What a report calls it, when it is about an error.
    private(set) var error: ReportedError?
    /// Whether it gets the keyboard, when Syml is the active app or not and another window
    /// of it has the keyboard or not.
    func takesKeyboard(isActive: Bool, isAnotherKey: Bool) -> Bool {
        !comesByItself || (isActive && !isAnotherKey)
    }
    /// Whether it asks for a choice, and doesn't only say something.
    var isQuestion: Bool { buttons.contains(.moveToTrash) }

    /// What the line under the text calls the package at `path`: its name as the editor window's
    /// title has it, on one line and at most 60 characters long.
    static func name(ofPackageAt path: String) -> String {
        var url = URL(filePath: path)
        if ProjectFile.readableExtensions.contains(url.pathExtension.lowercased()) { url.deletePathExtension() }
        let name = String(
            String.UnicodeScalarView(
                url.lastPathComponent.unicodeScalars.map { scalar in
                    switch scalar.properties.generalCategory {
                    case .control, .lineSeparator, .paragraphSeparator: " "
                    default: scalar.properties.isBidiControl ? " " : scalar
                    }
                }))
        return name.count > 60 ? "\(name.prefix(30))…\(name.suffix(29))" : name
    }

    private init(_ text: String, spoken: String? = nil, _ buttons: Button...) {
        self.text = text
        self.spoken = spoken ?? text
        self.buttons = buttons
    }

    init(_ failure: EditorOpenFailure) {
        switch failure {
        case .newerVersion:
            self.init("This recording was made with a newer Syml. Update Syml to open it.", .ok)
        case .unreadable:
            self.init("Syml can’t read this project. The recording inside it is untouched.", .ok, .showInFinder)
        }
        error = ReportedError(failure)
    }

    /// A finished MP4 could not be put into `folder`, and the window that saved it has closed.
    init(couldNotMoveMP4To folder: SaveFolderName) {
        self.init("Could not write to \(folder.full). The MP4 was not saved.", .ok)
        comesByItself = true
        error = .notMoved
    }

    /// `folder` is where the recording is, as a sentence names it. `isRecording` when Syml
    /// records into it now.
    @MainActor init(_ state: CutShortRecording.State, folder: String, isRecording: Bool) {
        switch state {
        case .recoverable(let length):
            func question(_ length: String, _ verb: String) -> String {
                "This recording was never finished. Open the \(length) that \(verb) saved?"
            }
            let spoken = PreviewPlayback.spoken(length)
            self.init(
                question(EditorModel.savedLength(length), "was"),
                spoken: question(spoken, spoken.hasSuffix("s") ? "were" : "was"), .open, .moveToTrash, .cancel)
        case .mayBeRecording:
            self.init(
                "This recording changed less than a minute ago, so it may still be in progress. Open it again in a minute.",
                .ok)
        case .beingWritten where isRecording:
            self.init("Syml is still recording this. Press Stop to open it.", .ok)
        case .beingWritten:
            self.init(
                "Syml may still be writing this recording. Quit Syml, then open the recording again.", .ok)
        case .empty:
            self.init(
                "This recording ended before any of it was saved, so there is nothing to open.", .ok, .moveToTrash)
        case .notWritten:
            self.init(
                "Syml could not write to \(folder). Check its free space and permissions, then open the recording again.",
                .ok, .showInFinder)
        case .notTrashed:
            self.init("Could not move the recording to the Trash.", .ok, .showInFinder)
        }
        error = ReportedError(state)
    }
}

/// Shows the editor's alerts, one after another. They are not modal: a recording under way goes
/// on, and its Stop can be pressed, while a question is open.
@MainActor final class EditorAlerts {
    /// Tests keep windows off screen.
    private let showsWindows: Bool
    /// The recording whose alert is on screen, or is next.
    private var turn: String?
    private var waiting: [(path: String, start: CheckedContinuation<Bool, Never>)] = []
    /// Alerts that come by themselves, waiting for a time when none is on screen.
    private var waitingForNone: [CheckedContinuation<Void, Never>] = []
    /// Returns once there is no countdown and no recording.
    var recordingIsOver: @MainActor () async -> Void = {}
    /// Called before one comes to the front, where a full-screen preview would be over it.
    var willShow: @MainActor () -> Void = {}
    private var shown: Panel?
    /// Called with the error that an alert is about, as it is shown.
    var onError: @MainActor (ReportedError) -> Void = { _ in }

    init(showsWindows: Bool = true) {
        self.showsWindows = showsWindows
        // An alert asks the system for the app's icon as it is made, on the main thread. On a CI Mac
        // that has just started, the first answer took 81 seconds, and other tests waited for it.
        if !showsWindows { _ = Self.plainIcon.setName(NSImage.applicationIconName) }
    }

    private static let plainIcon = NSImage(size: NSSize(width: 64, height: 64))

    /// The alert on screen, and whether one waits for its turn, for tests.
    var alert: NSAlert? { shown?.alert }
    func isWaiting(_ path: String) -> Bool { waiting.contains { $0.path == path } }

    /// Shows `alert` about the recording at `path`, which it names, once those of other recordings are gone, and
    /// returns the button pressed. After Open it stays, with its buttons off, until `end`.
    /// Returns `nil` if the recording was opened again and is to be looked at again.
    func ask(_ alert: EditorAlert, about path: String) async -> EditorAlert.Button? {
        await ask(alert, about: path, turn: path)
    }

    private func ask(_ alert: EditorAlert, about path: String, turn next: String) async -> EditorAlert.Button? {
        if turn == nil {
            turn = next
        } else if turn != next {
            showAgain()
            guard await withCheckedContinuation({ waiting.append((next, $0)) }) else { return nil }
        }
        shown?.close()
        let panel = Panel(alert, name: EditorAlert.name(ofPackageAt: path))
        shown = panel
        if let error = alert.error { onError(error) }
        show(panel)
        let answer = await panel.answer()
        if answer != .open { panel.close() }
        return answer
    }

    /// Shows an alert that comes by itself, naming the recording at `path`, once no other alert is
    /// up and nothing is being recorded. Returns once it is dismissed, or without showing it if
    /// `isOver` by then. Opening the recording again leaves it up: it is not about that.
    func say(_ alert: EditorAlert, about path: String, unless isOver: @MainActor () -> Bool = { false }) async {
        while true {
            await recordingIsOver()
            if isOver() { return }
            if turn == nil { break }
            await withCheckedContinuation { waitingForNone.append($0) }
        }
        // No path is like it, so `openedAgain` and `end` for the recording don't find it.
        let own = "said \(UUID().uuidString)"
        _ = await ask(alert, about: path, turn: own)
        end(own)
    }

    /// Nothing more is asked about the recording at `path`: its alert goes, and the next comes.
    func end(_ path: String) {
        guard turn == path else { return }
        shown?.close()
        shown = nil
        turn = nil
        guard !waiting.isEmpty else {
            for wait in waitingForNone { wait.resume() }
            waitingForNone = []
            return
        }
        let next = waiting.removeFirst()
        turn = next.path
        next.start.resume(returning: true)
    }

    /// The recording at `path` was opened again. A question about it comes to the front, unless
    /// it `isOver` because the recording has a project now. An alert that only says something
    /// may be out of date, and many say to open the recording again: it goes.
    func openedAgain(_ path: String, isOver: Bool) {
        if isOver, let index = waiting.firstIndex(where: { $0.path == path }) {
            waiting.remove(at: index).start.resume(returning: false)
        } else if turn == path, let shown, isOver || !shown.content.isQuestion {
            shown.answered(nil)
        } else {
            showAgain()
        }
    }

    /// An editor window has opened, and is over an alert that nobody was waiting for.
    func editorOpened() {
        if shown?.content.comesByItself == true { showAgain() }
    }

    /// The alert on screen can be behind other windows, and the next one waits for it.
    private func showAgain() {
        if let shown { show(shown) }
    }

    private func show(_ panel: Panel) {
        willShow()
        if showsWindows { panel.show() }
    }

    /// One alert, as a window that isn't modal.
    @MainActor private final class Panel: NSObject {
        let alert = NSAlert()
        let content: EditorAlert
        private var waiting: CheckedContinuation<EditorAlert.Button?, Never>?
        private var isClosed = false
        private var shownAt: ContinuousClock.Instant?

        init(_ content: EditorAlert, name: String) {
            self.content = content
            super.init()
            alert.alertStyle = .informational
            alert.messageText = content.text
            alert.informativeText = name
            for button in content.buttons {
                let view = alert.addButton(withTitle: button.rawValue)
                view.target = self
                view.action = #selector(press)
            }
            // A modal alert is laid out as it starts. This one is only shown.
            alert.layout()
            alert.window.hidesOnDeactivate = false
            alert.window.isReleasedWhenClosed = false
            for case let field as NSTextField in Self.views(in: alert.window.contentView)
            where field.stringValue == content.text {
                // Its cell is what VoiceOver reads. A value set on the field itself is ignored.
                field.cell?.setAccessibilityValue(content.spoken)
            }
        }

        func show() {
            guard !isClosed else { return }
            let isNew = !alert.window.isVisible
            if isNew {
                NotificationCenter.default.post(name: OwnWindowSharing.windowWasMade, object: alert.window)
                alert.window.center()
                shownAt = .now
            }
            let isAnotherKey = NSApp.keyWindow.map { $0 != alert.window } ?? false
            if content.takesKeyboard(isActive: NSApp.isActive, isAnotherKey: isAnotherKey) {
                return alert.window.makeKeyAndOrderFront(nil)
            }
            // Over the windows of the app in front too, which stays active.
            alert.window.orderFrontRegardless()
            guard isNew else { return }
            // VoiceOver reads an alert by itself only when it has the keyboard. As a string of its
            // own, so that nothing in a name is read as Markdown.
            let said = "\(content.spoken) \(alert.informativeText)"
            AccessibilityNotification.Announcement(said).post()
        }

        func answer() async -> EditorAlert.Button? {
            await withCheckedContinuation { waiting = $0 }
        }

        func answered(_ button: EditorAlert.Button?) {
            waiting?.resume(returning: button)
            waiting = nil
        }

        /// The buttons turn off at once. Opening a long recording can take over a second, and
        /// then a second line says so.
        func showOpening() {
            for button in alert.buttons { button.isEnabled = false }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !isClosed else { return }
                alert.informativeText += "\nOpening…"
                alert.layout()
                // VoiceOver does not read a line that appears.
                if alert.window.isVisible { AccessibilityNotification.Announcement("Opening…").post() }
            }
        }

        func close() {
            isClosed = true
            alert.window.orderOut(nil)
        }

        @objc private func press(_ sender: NSButton) {
            guard let index = alert.buttons.firstIndex(of: sender) else { return }
            // The second click of a double click on the alert before, which was in the same place.
            if let shownAt, shownAt.duration(to: .now) < .milliseconds(500) { return }
            let button = content.buttons[index]
            if button == .open { showOpening() }
            answered(button)
        }

        private static func views(in view: NSView?) -> [NSView] {
            guard let view else { return [] }
            return [view] + view.subviews.flatMap { views(in: $0) }
        }
    }
}

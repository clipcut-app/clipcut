import AppKit
import ScreenCaptureKit
import SwiftUI
import SymlDesign

/// A borderless panel that floats over every app, full-screen ones included, without
/// taking focus from the app in front.
final class RecorderToolbarPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// ⌘., which reaches the panel as cancelOperation. Esc is caught in keyDown first.
    var onCommandPeriod: (() -> Void)?
    /// Returns true when the toolbar handled the key.
    var onKey: ((NSEvent) -> Bool)?
    var onMouseDown: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(origin: .zero, size: ToolbarPlacement.barSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        // A click makes the panel key, so 1, 2, 3 and Esc reach it. It is non-activating,
        // so the app in front stays active.
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        // The window server's shadow follows the bar's own outline, so the transparent area
        // around it never catches clicks meant for the window below.
        hasShadow = true
        // Screenshots and screen sharing leave the bar out. Capture excludes all of Syml's
        // windows with its content filter as well.
        sharingType = .none
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 53 {  // Esc
            onEscape?()
        } else if modifiers.isEmpty, onKey?(event) == true {
            return
        } else {
            super.keyDown(with: event)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?() }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCommandPeriod { onCommandPeriod() } else { onEscape?() }
    }
}

/// What records: the toolbar's controller asks it to start, stop and discard, and waits for
/// each to finish.
@MainActor
protocol RecordingEngine: AnyObject, Sendable {
    /// Record was pressed, or the toolbar came up: the folder the next recording goes to can
    /// be looked for, which can take a disk that is asleep a moment.
    func prepare()
    /// Starts capture of what was chosen. False when it could not start.
    func start(_ target: RecordingTarget) async -> Bool
    /// Stops and writes the recording: saved when the editor can open it, unsaved when the
    /// movie was filmed but could not be finished. Nil when there was nothing to stop.
    func stop() async -> CaptureEnding?
    /// Stops and removes the recording. Returns it when it could not be deleted.
    @discardableResult func discard() async -> URL?
    /// Called when a recording that started ends without a stop or discard: its source
    /// failed or it reached the longest a project allows. True when what was filmed was saved.
    var onEnded: (@MainActor (CaptureEnding) -> Void)? { get set }
    /// The package being recorded, then the last one saved.
    var package: URL? { get }
    /// Where the last recording went.
    var folder: URL { get }
    /// The chosen folder, when that recording could not go there.
    var skippedFolder: URL? { get }
    /// Bytes free where recordings go, and bytes written so far; nil when not recording.
    func diskSpace() async -> (free: Int64, written: Int64)?
}

/// Shows, hides and places the recording toolbar, and keeps its spot on each display.
@MainActor
final class RecorderToolbarController: NSObject, NSWindowDelegate {
    let model: RecorderToolbarModel
    /// Nil until capture is wired in; Record does nothing without one.
    var engine: RecordingEngine? {
        didSet {
            // A capture that stops by itself: the strip says why, and the editor opens.
            engine?.onEnded = { [weak self] ending in
                guard let self, let id = self.flow.capture else { return }
                self.nameUnsaved(ending, of: id)
                self.apply { $0.captureStopped(id, ending) }
                self.updateSlip()
            }
        }
    }
    /// Opens the editor on the recording just saved. False when the recording stopped by
    /// itself: nobody pressed anything, so the app in use keeps the keyboard. `wasCutShort`
    /// when its last seconds are missing and nothing has said so yet.
    var onOpenEditor: (_ wasPressed: Bool, _ wasCutShort: Bool) -> Void = { _, _ in }
    /// Called when a recording is asked for, and again right before it counts down or starts.
    var onWillRecord: () -> Void = {}
    /// The cog was pressed.
    var onShowSettings: () -> Void = {}
    /// Report… was pressed, beside a start that failed.
    var onReport: (ReportedError) -> Void = { _ in }
    /// Called as the countdown starts and ends, to hold Esc as a hot key while it runs.
    var onCountdown: (Bool) -> Void = { _ in }
    private let positions: ToolbarPositions
    let panel = RecorderToolbarPanel()
    private let picker: AreaPickerController
    private let windowPicker = WindowPickerController()
    let displayPicker = DisplayPickerController()
    /// The display picker was opened by key or with VoiceOver, so the bar takes the keyboard
    /// back when it closes.
    private var displayPickerTookKeys = false
    /// A picker covers the screen: the area picker on the bar's display, the window and
    /// display pickers on every display.
    var isPicking: Bool { picker.isOpen || windowPicker.isOpen || displayPicker.isOpen }
    /// The connected displays, the main one first. Tests replace it.
    var displays: @MainActor () -> [BarDisplay] = { NSScreen.screens.compactMap { BarDisplay($0) } }
    /// The same, with a number where two share a name.
    private var namedDisplays: [BarDisplay] { DisplayPick.numbered(displays()) }
    let countdown = CountdownPanel()
    private let slip = StatusSlipPanel()
    /// The dark around the area or the window being recorded.
    let surround = SurroundController()
    /// Where that window is, from Record until the recording stops.
    let follower = WindowFollower()
    /// The picker's dark stays up between a confirmed area and the countdown, while the screen
    /// is read.
    private var keepsPickerDark = false
    /// How long it stays without an answer. macOS may be asking about the screen by then, and
    /// its question must not be in the dark. Tests change it.
    var pickerDarkLasts = Duration.milliseconds(400)
    private var slipShown: StatusMessage?
    private var flow = RecordingFlow()
    /// The display the recording is on, from Record until the toolbar comes back.
    private var recordingScreen: NSScreen?
    /// The size of that display at Record. At another one the area is no longer where it was.
    private var recordingScreenSize: CGSize?
    /// Ends the splice flash on its display's frames.
    private var frameWaiter: FrameWaiter?
    /// Checks free space while recording.
    private var diskWatch: Task<Void, Never>?
    private var wantsVisible = false
    /// The UUID of the display the bar is on, or was as the recording began, kept to notice
    /// when that display goes away.
    var barDisplay: String?
    /// Takes the sentence about a display that went away off again.
    private var displayGoneTimer: Task<Void, Never>?
    /// How long that sentence shows; tests shorten it.
    var displayGoneLasts = StatusMessage.displayGoneLasts
    /// The SOURCE readout's frame in the bar, top-left origin, where its list opens.
    private var sourceFrame = CGRect.zero

    /// `notifications` is where macOS says that the displays changed. Tests that say so pass
    /// their own, so nothing else in the process hears it.
    init(
        model: RecorderToolbarModel, defaults: UserDefaults = .standard, notifications: NotificationCenter = .default
    ) {
        self.model = model
        positions = ToolbarPositions(defaults: defaults)
        access = ScreenRecordingAccess(defaults: defaults)
        picker = AreaPickerController(defaults: defaults)
        super.init()
        model.onPickDisplay = { [weak self] byKeyboard in self?.openDisplayPicker(byKeyboard: byKeyboard) }
        model.onPickArea = { [weak self] in self?.openPicker() }
        model.onPickWindow = { [weak self] in self?.openWindowPicker() }
        model.onListSource = { [weak self] in self?.showSourceList() }
        // Leaving Area mode closes the picker, so Record never confirms an area for another mode.
        model.onModeChanged = { [weak self] in self?.modeChanged() }
        // The readout and Record follow the area as it is drawn.
        picker.onAreaChange = { [weak self] area in
            self?.model.area = area
            self?.fitBarToPicker()
        }
        picker.onConfirm = { [weak self] in
            self?.keepsPickerDark = true
            self?.updateSurround(fades: false)
        }
        surround.onGone = { [weak self] in self?.setBarLevel() }
        follower.onChange = { [weak self] in self?.updateSurround() }
        picker.onClose = { [weak self] confirmed in self?.pickerClosed(confirmed: confirmed) }
        windowPicker.onChoose = { [weak self] choice in
            self?.model.window = choice
            self?.pickerClosed(confirmed: false)
        }
        windowPicker.onCancel = { [weak self] in self?.pickerClosed(confirmed: false) }
        displayPicker.onClose = { [weak self] display, fromPicker in
            self?.displayPickerClosed(choosing: display, fromPicker: fromPicker)
        }
        displayPicker.announce = { [weak self] name in self?.announce(name) }
        var view = RecordingToolbarView(
            model: model, onClose: { [weak self] in self?.hide() }, onRecord: { [weak self] in self?.onRecord() },
            onMoved: { [weak self] in self?.saveSpot() })
        view.onSettings = { [weak self] in self?.onShowSettings() }
        view.stripActions = StripActions(
            stop: { [weak self] in self?.apply { $0.stop() } },
            discard: { [weak self] in self?.apply { $0.askToDiscard() } },
            hide: { [weak self] in self?.hide() },
            keep: { [weak self] in self?.apply { $0.keep() } },
            confirmDiscard: { [weak self] in self?.apply { $0.confirmDiscard() } },
            showInFinder: { [weak self] in self?.showRecordingInFinder() })
        view.onSourceFrame = { [weak self] frame in self?.sourceFrame = frame }
        let host = FirstClickHostingView(rootView: view)
        // The controller sets the panel's size: the toolbar's, or the strip's as it folds.
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
        // Esc steps back one: from the picker to the bar, from the bar to hidden. While
        // recording it only closes the confirm row; it never hides the strip.
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if flow.phase != .idle {
                apply { $0.escape() }
            } else if isPicking {
                cancelPickers()
            } else {
                hide()
            }
        }
        // While recording ⌘. is Discard, which asks first; otherwise it steps back as Esc does.
        panel.onCommandPeriod = { [weak self] in
            guard let self else { return }
            if flow.phase == .recording {
                apply { $0.askToDiscard() }
            } else {
                panel.onEscape?()
            }
        }
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        // A click hides the focus box, as on any Mac control.
        panel.onMouseDown = { [weak self] in
            self?.model.keyFocus = nil
            self?.clearDisplayGone()
        }
        notifications.addObserver(
            self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private func modeChanged() {
        model.status.clearAfterPress()
        model.status.clearDisplayGone()
        dropScreenAsk()
        updateSlip()
        if model.mode != .area { picker.cancel() }
        if model.mode != .window { windowPicker.cancel() }
        if model.mode != .display { displayPicker.cancel() }
    }

    func cancelPickers() {
        picker.cancel()
        windowPicker.cancel()
        displayPicker.cancel()
    }

    /// Whether the toolbar or the strip shows. Not while the strip is put away.
    var isVisible: Bool { wantsVisible && !model.stripIsHidden }

    /// Where the toolbar or the strip is on screen.
    var barFrame: CGRect { panel.frame }

    /// What the toolbar and the slip with it cover, or nil while the toolbar is hidden.
    var coveredFrame: CGRect? {
        guard isVisible else { return nil }
        return slipShown == nil ? panel.frame : panel.frame.union(slip.frame)
    }

    /// Gives the bar keyboard focus where it is, for when it is already showing. Focus
    /// starts on the chosen mode, so Space or Return straight after never hides the bar.
    func focus() {
        // From Record on, the bar or strip stays where it is; it only takes focus.
        guard flow.phase == .idle else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        // The picker belongs to the bar's display; bringing the bar back ends it.
        cancelPickers()
        model.keyFocus = .modes
        panel.makeKeyAndOrderFront(nil)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let result = model.handleKey(
            code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
            shift: event.modifierFlags.contains(.shift), isRepeat: event.isARepeat)
        switch result {
        case .ignored: return false
        case .handled: return true
        case .press(.close): hide()
        case .press(.settings): onShowSettings()
        case .press(.record): onRecord()
        case .press(.modes): break
        case .press(.source): showSourceList()
        case .press(.stop): apply { $0.stop() }
        case .press(.discard): apply { $0.askToDiscard() }
        case .press(.hide): hide()
        case .press(.keep): apply { $0.keep() }
        case .press(.confirmDiscard): apply { $0.confirmDiscard() }
        case .press(.statusButton): pressStatusButton()
        case .press(.noticeButton): showRecordingInFinder()
        }
        return true
    }

    /// While the picker is open, Record confirms the area, and recording starts once it
    /// closes. Otherwise Record starts the countdown.
    private func onRecord() {
        model.status.clearAfterPress()
        model.status.clearDisplayGone()
        updateSlip()
        if picker.isOpen {
            if model.mode == .area { picker.confirm() }
            return
        }
        // Record keeps the window or the display already chosen, and films it.
        windowPicker.cancel()
        displayPicker.cancel()
        startRecording()
    }

    /// The screen is read before the countdown, so if macOS asks about it, it asks before
    /// anything is counted or filmed. Once allowed, recording starts without another press.
    /// Returns whether it began to read the screen.
    @discardableResult private func startRecording() -> Bool {
        dropClosedWindow()
        guard engine != nil, model.canRecord, flow.phase == .idle, screenRead == nil || readIsOverdue else {
            return false
        }
        // ⇧⌘2 and the area picker start here too, not only the Record button.
        model.status.clearAfterPress()
        model.status.clearDisplayGone()
        onWillRecord()
        engine?.prepare()
        guard model.mayReadScreen() else {
            updateSlip()
            return false
        }
        read { [weak self] answer in
            switch answer {
            case .allowed: self?.countDown()
            case .refused: self?.screenRefused()
            case .failed:
                self?.model.status.set(.startFailed)
                self?.checkScreenAccess()
            }
        }
        return true
    }

    private func screenRefused() {
        if access.isOn() {
            // Access is on but macOS's prompt was turned down: Record stays on to ask again.
            model.status.set(.screenRefused)
        } else {
            setScreenAccess(false)
        }
    }

    private func countDown() {
        // Looked at again: the person may have waited a while before answering macOS.
        dropClosedWindow()
        guard model.canRecord, flow.phase == .idle, !isPicking, let screen = panel.screen else { return }
        recordingScreen = screen
        recordingScreenSize = screen.frame.size
        keepsPickerDark = false
        // macOS's question can have been open for a while.
        onWillRecord()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let refresh = Duration.seconds(screen.minimumRefreshInterval)
        apply { $0.record(countdown: model.countdownSeconds, reduceMotion: reduceMotion, refresh: refresh) }
    }

    /// ⇧⌘2: starts on the bar's display when nothing runs, and stops while recording. While
    /// an area or a window is being chosen it does what Record does. A hidden bar comes back
    /// on the display under the pointer first.
    func toggleRecording() {
        // While the strip says why capture stopped, ⇧⌘2 ends that at once and records again.
        apply { $0.endStopNotice() }
        if flow.isRecording {
            apply { $0.stop() }
        } else if flow.phase == .idle, isPicking {
            // One that has closed leaves nothing to film, so the picker stays open.
            dropClosedWindow()
            if model.canRecord { onRecord() }
        } else if flow.phase == .idle {
            if !wantsVisible { show(takingFocus: false) }
            startRecording()
        }
    }

    /// Stop in the menu bar menu.
    func stopRecording() {
        apply { $0.stop() }
    }

    // MARK: Recording

    /// Changes the flow and carries out what the change asks for.
    private func apply(_ change: (inout RecordingFlow) -> [RecordingFlow.Effect]) {
        let before = flow.phase
        let effects = change(&flow)
        sync(wasConfirming: before == .confirmingDiscard)
        for effect in effects { run(effect) }
        // The bar is back. Its display may have gone since Record was pressed.
        if before != .idle, flow.phase == .idle { leaveMissingDisplay() }
    }

    private func run(_ effect: RecordingFlow.Effect) {
        switch effect {
        case .wait(_, .flashEnded, let step):
            // The flash lasts one refresh of its display: it ends on that display's next
            // frame, not on a timer.
            guard let screen = recordingScreen else {
                apply { $0.handle(.flashEnded, step: step) }
                return
            }
            frameWaiter = FrameWaiter(screen: screen, frames: 1) { [weak self] in
                self?.frameWaiter = nil
                self?.apply { $0.handle(.flashEnded, step: step) }
            }
        case .wait(let delay, let event, let step):
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                self?.apply { $0.handle(event, step: step) }
            }
        case .startCapture(let id):
            guard let engine, let screen = recordingScreen, let display = screen.displayNumber else {
                apply { $0.captureEnded(id, saved: false) }
                return
            }
            let target: RecordingTarget? =
                switch model.mode {
                case .display: .display(display)
                case .area:
                    screen.displayIdentifier.flatMap { picker.savedFrame(on: screen, displayID: $0) }
                        .map { .area($0, on: display) }
                case .window: model.window.map { .window(.init(id: $0.id, processID: $0.processID)) }
                }
            guard let target else {
                apply { $0.captureEnded(id, saved: false) }
                return
            }
            Task { [weak self] in
                let started = await engine.start(target)
                self?.apply { started ? $0.captureStarted(id) : $0.captureEnded(id, saved: false) }
            }
        case .stopCapture(let id):
            guard let engine else { return }
            Task { [weak self] in
                let ending = await engine.stop()
                guard let self else { return }
                if let ending { self.nameUnsaved(ending, of: id) }
                self.apply { flow in
                    if let ending { flow.stopFinished(id, ending) } else { flow.captureEnded(id, saved: false) }
                }
                self.updateSlip()
            }
        case .discardCapture(let id):
            guard let engine else { return }
            Task { [weak self] in
                let left = await engine.discard()
                guard let self else { return }
                // Shown under the toolbar once it is back. The folder is read now: a discard
                // pressed as the recording started comes before there is one.
                if let left { self.model.status.set(.discardLeft(left, recordedIn: engine.folder)) }
                self.apply { $0.captureEnded(id, saved: false) }
                self.updateSlip()
            }
        case .fold:
            fold()
        case .unfold:
            unfold()
        case .startFailed:
            model.status.set(.startFailed)
            // Access turned off since the last check fails the start too: the access sentence
            // then shows first.
            checkScreenAccess()
        case .openEditor(let wasCutShort):
            wantsVisible = false
            fadeOutStrip()
            onOpenEditor(true, wasCutShort)
        case .showStopNotice(let reason, let length):
            showStopNotice(reason, length: length)
        case .openEditorBehindStrip:
            // The strip says it.
            onOpenEditor(false, false)
        case .hideStrip:
            wantsVisible = false
            fadeOutStrip()
        case .announce(let text):
            announce(text)
        }
    }

    /// Filmed but not finished: said under the toolbar once it is back, with the package to
    /// find, or the folder when the package moved.
    private func nameUnsaved(_ ending: CaptureEnding, of id: Int) {
        guard case .unsaved(let reason) = ending, let engine, flow.capture == id else { return }
        model.status.set(.saveFailed(engine.package ?? engine.folder, diskFull: reason == .diskFull))
    }

    private func announce(_ text: String, priority: NSAccessibilityPriorityLevel = .high) {
        postAnnouncement(text, priority)
    }

    /// Has VoiceOver read a sentence. Tests replace it.
    var postAnnouncement: @MainActor (String, NSAccessibilityPriorityLevel) -> Void = { text, priority in
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    /// Brings the model, the countdown and the strip in step with the flow.
    private func sync(wasConfirming: Bool) {
        let phase = flow.phase
        let counting = Self.isCounting(phase)
        if counting != Self.isCounting(model.phase) { onCountdown(counting) }
        switch phase {
        case .countdown(let shown):
            if let screen = recordingScreen { countdown.show(shown, on: screen) }
        case .flash:
            if let screen = recordingScreen { countdown.show(nil, on: screen) }
        default:
            countdown.orderOut(nil)
        }
        switch phase {
        case .recording, .confirmingDiscard:
            if model.recordingStartedAt == nil { model.recordingStartedAt = .now }
            if diskWatch == nil { watchDisk() }
        case .stopping where model.recordingStoppedAt == nil, .stopNotice where model.recordingStoppedAt == nil:
            // RECORDING goes and the time stops at once; the strip stays until saving ends.
            model.recordingStoppedAt = .now
            model.saysRecording = false
        case .idle:
            model.recordingStartedAt = nil
            model.recordingStoppedAt = nil
            model.diskWarning = nil
            endFolderNotice()
            widestWarningStrip = 0
            recordingScreen = nil
            recordingScreenSize = nil
            frameWaiter?.cancel()
            frameWaiter = nil
        default:
            break
        }
        if phase != .recording, phase != .confirmingDiscard {
            // A stop keeps the warning on the frozen time until the strip goes.
            diskWatch?.cancel()
            diskWatch = nil
        }
        model.phase = phase
        updateSurround()
        if model.showsStrip, wasConfirming != (phase == .confirmingDiscard) {
            // The confirm row is wider or narrower than the strip; it cross-fades in place.
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            setBarWidth(stripWidth(), duration: animate ? Motion.clamp : 0, timing: .clamp)
        }
        // A slow save is said on the strip, also when it was put away.
        if phase == .stopping(showsSaving: true) { bringStripBack() }
    }

    /// Keeps what is outside a recorded area or window dark from Record until the recording
    /// stops. The brackets are red while it films.
    private func updateSurround(fades: Bool = true) {
        let color: DesignColor? =
            switch flow.phase {
            case .countdown, .flash, .starting: Palette.marker
            case .recording, .confirmingDiscard: Palette.splice
            case .idle: keepsPickerDark && model.mode == .area ? Palette.marker : nil
            case .stopping, .discarding, .stopNotice: nil
            }
        if color != nil, model.mode == .window, let window = model.window {
            follower.follow(window)
        } else {
            follower.stop()
        }
        guard let color, let panes = surroundPanes() else { return surround.hide() }
        surround.show(panes, color: color, fades: fades)
        setBarLevel()
    }

    /// The dark around what is recorded, or nothing when there is none to show.
    private func surroundPanes() -> [SurroundPane]? {
        switch model.mode {
        case .display: return nil
        case .area:
            guard let screen = recordingScreen ?? panel.screen,
                let id = screen.displayIdentifier, let display = displays().first(where: { $0.id == id }),
                display.frame.size == recordingScreenSize ?? screen.frame.size,
                let area = picker.savedFrame(on: screen, displayID: id)
            else { return nil }
            return AreaSurround(display: display.frame, area: area).panes
        case .window:
            let displays = self.displays()
            guard let place = follower.place, let main = displays.first else { return nil }
            let panes = WindowSurround.all(
                around: place, displays: displays, mainDisplayHeight: main.frame.height,
                spansDisplays: !NSScreen.screensHaveSeparateSpaces
            ).map(\.pane)
            return panes.isEmpty ? nil : panes
        }
    }

    /// The dark around a window stays on the Space it was made on. A window that is on every
    /// Space gets a new one on the Space now in front.
    @objc private func spaceChanged() {
        guard follower.isFollowing else { return }
        if surround.panels.contains(where: { !$0.isOnActiveSpace }) { surround.remove() }
        follower.look(quietly: true)
        updateSurround(fades: false)
    }

    /// The bar and its slip are above a picker, and above the dark around what is recorded.
    private func setBarLevel() {
        let isRaised = isPicking || surround.isOnScreen
        let level = isRaised ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
        // Asked on every frame of a drag.
        guard panel.level != level || slip.level != level else { return }
        panel.level = level
        slip.level = level
    }

    private static func isCounting(_ phase: RecordingFlow.Phase) -> Bool {
        switch phase {
        case .countdown, .flash: true
        default: false
        }
    }

    /// Esc, held as a hot key during the countdown: cancels it.
    func escapeCountdown() {
        apply { $0.escape() }
    }

    /// Once capture runs, the toolbar folds into the strip from the right, then the word
    /// RECORDING appears. With Reduce Motion it is a cut.
    private func fold() {
        model.saysRecording = false
        model.stopNotice = nil
        model.diskWarning = nil
        model.folderNotice = engine?.skippedFolder.map { skipped in
            RecordingStripView.folderNotice(
                skipped, savingTo: SaveFolderName(engine?.folder ?? CaptureEngine.moviesFolder))
        }
        widestWarningStrip = 0
        model.stripIsHidden = false
        model.showsStrip = true
        updateSlip()  // The slip goes with a cut; notices stay on the strip while recording.
        let width = stripWidth()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setBarWidth(width)
            model.saysRecording = true
            holdFolderNotice()
            return
        }
        setBarWidth(width, duration: Motion.fold, timing: .clamp) { [weak self] in
            // Not on a strip that unfolded again during the fold.
            guard let self, model.showsStrip, flow.isRecording else { return }
            model.saysRecording = true
            holdFolderNotice()
        }
    }

    /// The strip is up: what it says about the folder is read out, and goes after a while.
    private func holdFolderNotice() {
        guard let notice = model.folderNotice else { return }
        folderNoticeTimer = Task { [weak self, folderNoticeLasts] in
            self?.announce(notice.sentence)
            // The low disk line takes its place, if the disk that stands in is nearly full.
            await self?.checkDisk()
            try? await Task.sleep(for: folderNoticeLasts)
            guard !Task.isCancelled, let self else { return }
            endFolderNotice()
            // The low disk line needs less room than the notice did.
            widestWarningStrip = 0
            // Not after Stop, when there is nothing left to do about it.
            if flow.isRecording, let warning = model.diskWarning { announce(warning.sentence) }
            if flow.phase == .recording, model.showsStrip { fitStrip() }
            if flow.isRecording, model.diskWarning != nil { bringStripBack() }
        }
    }

    private func endFolderNotice() {
        folderNoticeTimer?.cancel()
        folderNoticeTimer = nil
        model.folderNotice = nil
    }

    private var folderNoticeTimer: Task<Void, Never>?
    /// How long the strip says so. Shorter in tests.
    var folderNoticeLasts = Duration.seconds(6)

    /// After a discard, or a recording that saved nothing: the strip opens back out into the
    /// toolbar, with the same mode and area, kept inside the display.
    private func unfold() {
        model.stopNotice = nil
        model.saysRecording = false
        model.showsStrip = false
        var target = panel.frame
        target.size = ToolbarPlacement.barSize
        // A strip dragged near the right edge unfolds only as far as the display allows.
        if let screen = barScreen {
            target = ToolbarPlacement.frame(
                display: screen.frame, visible: screen.visibleFrame,
                savedOffset: ToolbarPlacement.offset(of: target, on: screen.frame))
        }
        if model.stripIsHidden {
            // One that was put away comes back as the toolbar, at its full width.
            panel.setFrame(target, display: false)
            return bringStripBack()
        }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.fold : 0
            context.timingFunction = .clamp
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            // A notice that arrived while recording shows once the bar is back.
            MainActor.assumeIsolated { self?.updateSlip() }
        }
    }

    /// After a save the strip fades out as the toolbar does when hidden, then goes back to
    /// being the toolbar, ready for the next show.
    private func fadeOutStrip() {
        model.stripIsHidden = false
        fadeOutBar { [weak self] in
            // A recording started again from the editor keeps its strip.
            guard let self, flow.phase == .idle, !wantsVisible else { return }
            panel.orderOut(nil)
            model.showsStrip = false
            model.saysRecording = false
            model.stopNotice = nil
            setBarWidth(ToolbarPlacement.barSize.width)
        }
    }

    /// Capture stopped by itself: the strip says why in place of its time and buttons,
    /// without the word RECORDING, and resizes to fit the sentence.
    private func showStopNotice(_ reason: StopNotice.Reason, length: Duration) {
        let notice = StopNotice(
            reason: reason, savedUpTo: length,
            folder: SaveFolderName(engine?.folder ?? CaptureEngine.moviesFolder))
        model.saysRecording = false
        model.stopNotice = notice
        announce(notice.sentence)
        // Wider than the strip.
        fitStrip()
        bringStripBack()
    }

    /// Hide on the strip, or ⇧⌘1: it fades out as the toolbar does and recording carries on.
    private func hideStrip() {
        // The Discard question goes with it, and the recording is kept.
        apply { $0.keep() }
        guard !model.stripIsHidden else { return }
        model.stripIsHidden = true
        model.keyFocus = nil
        fadeOutBar { [weak self] in
            guard let self, model.stripIsHidden else { return }
            panel.orderOut(nil)
        }
    }

    /// Brings a strip that was put away back where it was. Without `takingFocus` when it comes
    /// back by itself, because it has something to say: the app in use keeps the keyboard.
    private func bringStripBack(takingFocus: Bool = false) {
        guard model.stripIsHidden else { return }
        // It may have gone before it was done resizing, as from the Discard question.
        if model.showsStrip { fitStrip() }
        model.stripIsHidden = false
        panel.orderFrontRegardless()
        if takingFocus { takeKeyboard() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.clamp
            context.timingFunction = .clamp
            panel.animator().alphaValue = 1
        }
    }

    /// Shows a strip that was put away. Nothing to show once the recording is stopping.
    func showStrip(takingFocus: Bool) {
        if flow.isRecording { bringStripBack(takingFocus: takingFocus) }
    }

    /// Whether the person moves between controls with the keyboard. Tests replace it.
    var movesByKeyboard: @MainActor () -> Bool = {
        NSWorkspace.shared.isVoiceOverEnabled || NSApp.isFullKeyboardAccessEnabled
    }

    /// Has the strip take the keyboard from the app in front. Tests replace it.
    lazy var takeKeyboard: @MainActor () -> Void = { [weak self] in self?.panel.makeKey() }

    /// macOS moves the windows on screen when a display goes or gets smaller, but may leave a
    /// strip that was put away where it was. One that came back by itself, because its display
    /// went, may have done so before macOS says that the displays changed.
    private func keepStripOnADisplay() {
        let displays = displays()
        let under = DisplayPick.display(under: panel.frame, in: displays)
        guard model.stripIsHidden || (model.showsStrip && under == nil), let display = under ?? displays.first
        else { return }
        var frame = panel.frame
        if under == nil { frame.origin = spot(on: display).origin }
        frame.origin.x = max(display.visible.minX, min(frame.minX, display.visible.maxX - frame.width))
        frame.origin.y = max(display.visible.minY, min(frame.minY, display.visible.maxY - frame.height))
        panel.setFrameOrigin(frame.origin)
    }

    private func fadeOutBar(then done: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.hide
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { done() }
        }
    }

    /// The display most of the bar is on, also while it is off screen, where AppKit may give none.
    private var barScreen: NSScreen? {
        if let screen = panel.screen { return screen }
        let display = DisplayPick.display(under: panel.frame, in: displays())
        return NSScreen.screens.first { $0.displayIdentifier == display?.id }
    }

    /// Sizes the strip to what it shows now, left edge fixed but kept inside the display, as
    /// an unfold is. On the clamp curve; a cut with Reduce Motion.
    private func fitStrip() {
        var target = panel.frame
        target.size.width = stripWidth()
        guard target.width != panel.frame.width else { return }
        if let visible = barScreen?.visibleFrame {
            target.origin.x = max(visible.minX, min(target.minX, visible.maxX - target.width))
        }
        // One that was put away has the right width before it comes back. The animator would set
        // it a moment later, even with no duration.
        if model.stripIsHidden { return panel.setFrame(target, display: false) }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            panel.animator().setFrame(target, display: true)
        }
    }

    /// While recording, free space is checked every 10 s. Under 2 GB the strip's time turns
    /// marker with a line under it; it goes at the first check that finds 2 GB again.
    private func watchDisk() {
        diskWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.diskCheckInterval else { return }
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await checkDisk()
            }
        }
    }

    /// Shorter in tests.
    var diskCheckInterval = DiskWarning.interval

    private func checkDisk() async {
        guard let space = await engine?.diskSpace(), diskWatch?.isCancelled == false,
            let start = model.recordingStartedAt
        else { return }
        let recorded = Duration.milliseconds(Int64(max(0, Date.now.timeIntervalSince(start)) * 1000))
        let warning = DiskWarning(freeBytes: space.free, writtenBytes: space.written, recordedFor: recorded)
        guard warning != model.diskWarning else { return }
        let appeared = model.diskWarning == nil
        model.diskWarning = warning
        if warning == nil { widestWarningStrip = 0 }
        if appeared, model.folderNotice == nil, let warning { announce(warning.sentence) }
        // The confirm row stands in for the time and the line, so its width does not change.
        if flow.phase == .recording, model.showsStrip { fitStrip() }
        // Once for each warning. Put away again, it stays away.
        if appeared, model.folderNotice == nil { bringStripBack() }
    }

    /// Show in Finder after a write failure: the recording if it is there, else its folder.
    private func showRecordingInFinder() {
        guard let engine else { return }
        let (package, folder) = (engine.package, engine.folder)
        // The disk may be the one that failed, so it can't hold up the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = package.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            // Reveals the folder; `open` would launch an app put in its place.
            Task { @MainActor in NSWorkspace.shared.activateFileViewerSelecting([kept ?? folder]) }
        }
    }

    /// The width the strip, or its confirm row, needs now.
    private func stripWidth() -> CGFloat {
        let measure = NSHostingView(rootView: RecordingStripView(model: model, actions: StripActions(), onMoved: {}))
        let width = ceil(measure.fittingSize.width)
        // While the low disk line shows, the strip only grows, so the buttons stay put
        // as its numbers change; the view keeps them at the right edge.
        guard model.diskWarning != nil, model.phase == .recording, model.stopNotice == nil else { return width }
        widestWarningStrip = max(widestWarningStrip, width)
        return widestWarningStrip
    }

    /// The widest the strip has been while the low disk line shows; zero without it.
    private var widestWarningStrip: CGFloat = 0

    /// Changes only the bar's width, keeping its left edge where it is.
    private func setBarWidth(
        _ width: CGFloat, duration: TimeInterval = 0, timing: CAMediaTimingFunction? = nil,
        completion: (@MainActor () -> Void)? = nil
    ) {
        var frame = panel.frame
        frame.size.width = width
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = timing
            panel.animator().setFrame(frame, display: true)
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    /// Area mode hands the display the bar is on to the picker. The bar stays where it is,
    /// above the picker, so Record can confirm: dimmed to 40% until there is an area.
    private func openPicker() {
        guard flow.phase == .idle, let screen = panel.screen ?? NSScreen.main else { return }
        picker.open(on: screen, displayID: screen.displayIdentifier)
        raiseBarOverPicker()
    }

    /// The bar and its StatusSlip go above the picker. The slip stays at full strength, so
    /// the reason Record is off can always be read.
    private func raiseBarOverPicker() {
        setBarLevel()
        panel.orderFrontRegardless()
        updateSlip()
        fitBarToPicker()
    }

    /// 40% while the picker has nothing for Record to film, full strength once it has.
    private func fitBarToPicker() {
        guard isPicking else { return }
        let alpha = model.dimsBarWhilePicking ? Self.dimmedAlpha : 1
        guard panel.alphaValue != alpha else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.clamp
            context.timingFunction = .clamp
            panel.animator().alphaValue = alpha
        }
    }

    /// Window mode covers every display with the window picker. The bar stays above it,
    /// dimmed to 40%: choosing a window closes the picker.
    private func openWindowPicker() {
        // Chosen from a list that was open as the countdown began.
        guard flow.phase == .idle else { return }
        windowPicker.open()
        raiseBarOverPicker()
    }

    /// Pressing Display with two or more displays covers them with the display picker. The bar
    /// stays above it at full strength: Record films the display in the readout throughout.
    private func openDisplayPicker(byKeyboard: Bool) {
        let displays = namedDisplays
        guard flow.phase == .idle, displays.count > 1 else { return }
        // It names a display that may not be the one chosen now.
        clearDisplayGone()
        displayPicker.open(displays, toolbarOn: barDisplay)
        displayPickerTookKeys = byKeyboard
        raiseBarOverPicker()
        clearPlates()
    }

    /// The bar goes to the display that was chosen, unless it is there already.
    private func displayPickerClosed(choosing display: BarDisplay?, fromPicker: Bool) {
        pickerClosed(confirmed: false)
        guard fromPicker, wantsVisible, flow.phase == .idle else { return }
        if let display, display.id != barDisplay {
            appear(on: display, takingFocus: displayPickerTookKeys)
        } else if displayPickerTookKeys {
            focus()
        }
    }

    /// A chosen window that has closed is no longer chosen: the readout says no window is
    /// chosen and Record is off.
    private func dropClosedWindow() {
        if let window = model.window, !WindowPickerController.exists(window) { model.window = nil }
    }

    /// The list under the SOURCE readout, read again each time it opens.
    private func showSourceList() {
        guard model.sourceIsMenu, flow.phase == .idle, let host = panel.contentView else { return }
        let menu = model.mode == .display ? displayMenu(byKeyboard: model.keyFocus != nil) : windowMenu()
        // Under the readout with the left edges aligned; macOS moves it if it would not fit.
        let below = CGPoint(x: sourceFrame.minX, y: sourceFrame.maxY)
        let location = host.isFlipped ? below : CGPoint(x: below.x, y: host.bounds.height - below.y)
        menu.popUp(positioning: nil, at: location, in: host)
    }

    /// Display mode's list, in the order the picker's arrow keys go. Choosing one moves the bar
    /// there, as a click in the picker does.
    func displayMenu(byKeyboard: Bool) -> NSMenu {
        displayPickerTookKeys = byKeyboard
        let menu = NSMenu()
        menu.autoenablesItems = false
        for display in DisplayPick.inOrder(namedDisplays) {
            let item = NSMenuItem(title: display.name, action: #selector(chooseListedDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = display.id
            item.state = display.id == barDisplay ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let point = NSMenuItem(title: DisplayList.pointAt, action: #selector(pointAtDisplay), keyEquivalent: "")
        point.target = self
        menu.addItem(point)
        return menu
    }

    @objc private func chooseListedDisplay(_ item: NSMenuItem) {
        // It may have gone while the menu was open.
        let display = namedDisplays.first { $0.id == item.representedObject as? String }
        let takesKeys = displayPickerTookKeys
        displayPicker.cancel()
        guard let display, display.id != barDisplay, wantsVisible, flow.phase == .idle else { return }
        // It names the display chosen before.
        clearDisplayGone()
        appear(on: display, takingFocus: takesKeys)
    }

    @objc private func pointAtDisplay() {
        openDisplayPicker(byKeyboard: displayPickerTookKeys)
    }

    /// Window mode's list: the windows the picker could film, grouped by app.
    private func windowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sections = WindowList.sections(
            WindowPickerController.screenWindows(), ownProcess: ProcessInfo.processInfo.processIdentifier)
        if sections.isEmpty {
            let empty = NSMenuItem(title: WindowList.empty, action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for section in sections {
                menu.addItem(.sectionHeader(title: section.app))
                for window in section.windows {
                    let choice = WindowPick.choice(for: window)
                    let item = NSMenuItem(
                        title: WindowList.itemTitle(for: window), action: #selector(chooseListedWindow(_:)),
                        keyEquivalent: "")
                    item.target = self
                    item.representedObject = choice
                    item.state =
                        model.window?.id == choice.id && model.window?.processID == choice.processID ? .on : .off
                    menu.addItem(item)
                }
            }
            menu.addItem(.separator())
            let point = NSMenuItem(title: WindowList.pointAt, action: #selector(pointAtWindow), keyEquivalent: "")
            point.target = self
            menu.addItem(point)
        }
        return menu
    }

    @objc func chooseListedWindow(_ item: NSMenuItem) {
        // The list may have been open since before the countdown.
        guard flow.phase == .idle, let choice = item.representedObject as? WindowChoice else { return }
        model.window = choice
        // A choice from the list ends the window picker, if it was open.
        windowPicker.cancel()
    }

    @objc private func pointAtWindow() {
        openWindowPicker()
    }

    private func pickerClosed(confirmed: Bool) {
        setBarLevel()
        // Through the animator, so a dim or brighten still running from the picker ends here
        // instead of finishing after it and leaving the bar at 40%.
        if wantsVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 1
            }
        }
        updateArea()
        updateSlip()
        guard confirmed else { return }
        // Only while this press reads the screen, and not when macOS is about to ask.
        guard startRecording(), !model.status.all.contains(.screenAsking) else { return dropPickerDark() }
        Task { [weak self, pickerDarkLasts] in
            try? await Task.sleep(for: pickerDarkLasts)
            self?.dropPickerDark()
        }
    }

    private func dropPickerDark() {
        keepsPickerDark = false
        updateSurround()
    }

    /// Area mode reads the last area confirmed on the bar's display, so Record is ready
    /// after a relaunch. On a display with no saved area, or one it no longer fits, there is none.
    private func updateArea() {
        guard let screen = panel.screen, let id = screen.displayIdentifier else {
            model.area = nil
            return
        }
        model.area = picker.savedArea(on: screen, displayID: id)
    }

    private static let dimmedAlpha: CGFloat = 0.4

    func windowDidResignKey(_ notification: Notification) {
        model.keyFocus = nil
    }

    /// Shows the bar on the display under the pointer, at its saved spot there. It takes
    /// keyboard focus only when asked, so opening it never pulls focus from the app in front.
    func show(takingFocus: Bool) {
        // During a recording the bar is the strip, already showing unless it was put away.
        // Without the keyboard, unless it is needed there: the app being filmed would lose its
        // text cursor, and the next keys typed would go to the strip.
        guard flow.phase == .idle else { return showStrip(takingFocus: takingFocus && movesByKeyboard()) }
        dropClosedWindow()
        let pointer = NSEvent.mouseLocation
        // NSMouseInRect counts a display's top and right edges, where the pointer can rest.
        let displays = namedDisplays
        guard let display = displays.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? displays.first
        else { return }
        cancelPickers()
        wantsVisible = true
        engine?.prepare()
        // Shown again during the fade after a save: it comes back as the toolbar.
        model.showsStrip = false
        model.saysRecording = false
        model.stopNotice = nil
        checkScreenAccess()
        appear(on: display, takingFocus: takingFocus)
        readDisplays()
    }

    /// Brings the bar up on a display, at its saved spot there.
    private func appear(on display: BarDisplay, takingFocus: Bool) {
        model.displayName = display.name
        barDisplay = display.id
        let target = spot(on: display)

        // Fades in and drops 4 pt into place; with Reduce Motion it appears in place.
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(animate ? target.offsetBy(dx: 0, dy: 4) : target, display: false)
        updateArea()
        panel.alphaValue = animate ? 0 : 1
        if takingFocus {
            focus()
        } else {
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
        updateSlip()
    }

    /// The bar's saved spot on a display, or centred above its bottom.
    private func spot(on display: BarDisplay) -> CGRect {
        ToolbarPlacement.frame(
            display: display.frame, visible: display.visible, savedOffset: positions.offset(forDisplay: display.id))
    }

    /// Fades the toolbar out, or the strip while recording. Otherwise, from Record until the
    /// editor opens, the bar stays.
    func hide() {
        if flow.isRecording { return hideStrip() }
        guard flow.phase == .idle else { return }
        wantsVisible = false
        cancelPickers()
        model.status.clearAfterPress()
        model.status.clearDisplayGone()
        dropScreenAsk(hiding: true)
        updateSlip()
        fadeOutBar { [weak self] in
            guard let self, !wantsVisible else { return }
            panel.orderOut(nil)
        }
    }

    /// Keeps the spot the person dragged the bar to. Moves made by the app or by macOS, such
    /// as when a display is unplugged, are not saved.
    private func saveSpot() {
        guard let screen = panel.screen, let id = screen.displayIdentifier else { return }
        positions.save(ToolbarPlacement.offset(of: panel.frame, on: screen.frame), forDisplay: id)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !model.hasScreenAccess { checkScreenAccess() }
    }

    func windowDidMove(_ notification: Notification) {
        placeSlip()
        clearPlates()
    }

    /// The display picker's words keep clear of the bar and the slip under it.
    private func clearPlates() {
        displayPicker.toolbar = slipShown == nil ? panel.frame : panel.frame.union(slip.frame)
    }

    // MARK: StatusSlip

    /// Whether macOS lets Syml record the screen; checked when the bar shows and when
    /// Syml becomes active again, so access granted in System Settings needs no relaunch.
    func checkScreenAccess() {
        // macOS is being asked already; its answer settles this, however long it takes.
        // Answering its prompt can bring Syml back here, and a new read could bring the
        // prompt straight back.
        guard screenRead == nil else { return }
        // `isOn` can stay false in a running app after access is turned on. What a read found
        // holds until the person is in System Settings again, the only place to turn it off.
        let granted = access.isOn() || (wasLetIn && !mayHaveChanged)
        // Once the person has asked for access and been to System Settings, ScreenCaptureKit is
        // asked too. Not before: while macOS doesn't know this build, every read brings up its
        // prompt, also right after the person turned it down.
        guard !granted, askedForAccess, mayHaveChanged else {
            setScreenAccess(granted)
            return
        }
        if model.screenAskSeen {
            setScreenAccess(false)
            readForAccess()
        } else {
            model.hasScreenAccess = false
            model.status.set(.screenAsk)
            updateSlip()
        }
    }

    private var askedForAccess = false
    /// Whether System Settings has been in front since macOS was asked, or since the last read
    /// that checked access.
    private var beenToSettings = false
    /// Whether macOS let the last read through.
    private var wasLetIn = false
    /// Whether a read can find access that an earlier one didn't. The toolbar can be clicked
    /// without leaving System Settings, before and after access is turned on there.
    private var mayHaveChanged: Bool { beenToSettings || access.settingsInFront() }

    @objc private func frontAppChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        cameToFront(app?.bundleIdentifier)
    }

    func cameToFront(_ app: String?) {
        if app == ScreenRecordingAccess.systemSettings { beenToSettings = true }
    }

    /// When Continue last asked macOS for access.
    private var askedAt: ContinuousClock.Instant?
    /// Asks macOS for access and opens its list. Tests replace it.
    var access: ScreenRecordingAccess
    /// Says that access is off, with the button that helps now.
    private var accessNeeded: StatusMessage { access.hasAsked ? .permissionNeeded : .accessAsk }

    private func readForAccess() {
        // A visit that isn't over can still change the answer.
        beenToSettings = access.settingsInFront()
        read(checkingAccess: true) { [weak self] answer in
            guard let self else { return }
            // A failed read says nothing about the visit, so access that was on is checked again.
            if answer == .failed, wasLetIn { beenToSettings = true }
            setScreenAccess(answer == .allowed)
        }
    }

    /// What came of reading the screen, which can bring up macOS's prompt.
    enum ScreenAnswer { case allowed, refused, failed }

    /// Reads what is on screen and returns once macOS has let it, or not. Tests replace it.
    var readScreen: @MainActor () async -> ScreenAnswer = {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return .allowed
        } catch let error as SCStreamError where error.code == .userDeclined {
            return .refused
        } catch {
            return .failed
        }
    }
    /// The read under way, if any.
    private var screenRead: Task<Void, Never>?
    /// Whether that read is for the access check alone, not for a recording.
    private var onlyChecksAccess = false
    /// How long macOS has to answer before the slip says Syml is waiting and a press on
    /// Record reads again. The read itself has no limit: someone may be reading the prompt.
    var answerWait = Duration.seconds(5)
    private var readIsOverdue = false
    private var overdueTimer: Task<Void, Never>?

    private func read(checkingAccess: Bool = false, then answered: @escaping @MainActor (ScreenAnswer) -> Void) {
        endRead()
        updateSlip()
        onlyChecksAccess = checkingAccess
        overdueTimer = Task { [weak self, answerWait] in
            try? await Task.sleep(for: answerWait)
            guard !Task.isCancelled else { return }
            self?.answerIsOverdue()
        }
        screenRead = Task { [weak self] in
            guard let answer = await self?.readScreen(), !Task.isCancelled, let self else { return }
            endRead()
            if answer != .failed { wasLetIn = answer == .allowed }
            // macOS's prompt was the last thing on screen, so any error counts as a no.
            let wasAsking = model.status.all.contains(.screenAsking)
            model.status.dropScreenAsk()
            answered(wasAsking && answer == .failed ? .refused : answer)
            // Gone unless a recording began.
            dropPickerDark()
            updateSlip()
        }
    }

    /// Forgets the read under way, if any; its answer then starts nothing.
    private func endRead() {
        screenRead?.cancel()
        screenRead = nil
        overdueTimer?.cancel()
        overdueTimer = nil
        readIsOverdue = false
    }

    /// Only a recording is waiting for something the person can see. An access check keeps
    /// its own sentence, with the button that opens System Settings.
    private func answerIsOverdue() {
        readIsOverdue = true
        guard !onlyChecksAccess, !model.status.all.contains(.screenAsking) else { return }
        model.status.set(.screenWaiting)
        updateSlip()
    }

    /// A mode change, or hiding the bar, ends the sentence and the recording its answer would
    /// start. A read that only checks access starts nothing, so a mode change lets it finish.
    private func dropScreenAsk(hiding: Bool = false) {
        // Hidden before macOS answered: the check is made again when the bar comes back.
        if hiding, onlyChecksAccess, screenRead != nil { beenToSettings = true }
        if hiding || !onlyChecksAccess { endRead() }
        model.status.dropScreenAsk()
        if !model.hasScreenAccess { model.status.set(accessNeeded) }
        dropPickerDark()
    }

    /// Goes on to what the sentence was shown for: a recording, or, with access still off,
    /// only the check for it. For a recording it does what Record does, so an open picker
    /// closes first.
    private func continueAfterScreenAsk() {
        if model.hasScreenAccess {
            onRecord()
        } else if model.mayReadScreen() {
            readForAccess()
        }
    }

    private func setScreenAccess(_ granted: Bool) {
        // The sentence was there to explain a check that is no longer needed.
        if granted, !model.hasScreenAccess { model.status.dropScreenAsk() }
        model.hasScreenAccess = granted
        if granted {
            access.noteAsked()
            model.status.clear { $0 == .permissionNeeded || $0 == .accessAsk }
        } else {
            model.status.set(accessNeeded)
        }
        updateSlip()
    }

    /// Does what the button in the slip says.
    func pressStatusButton() {
        switch model.status.shown {
        case .permissionNeeded:
            // Takes Continue's place at once: a double click there must not open the list
            // behind macOS's prompt.
            if let askedAt, .now - askedAt < .seconds(NSEvent.doubleClickInterval) { return }
            openScreenRecordingSettings()
        case .accessAsk: askForAccess()
        case .screenRefused:
            openScreenRecordingSettings()
            model.status.clear { $0 == .screenRefused }
            updateSlip()
        case .screenAsk: continueAfterScreenAsk()
        case .discardFailed(let package, _), .saveFailed(let package, _):
            NSWorkspace.shared.activateFileViewerSelecting([package])
            let shown = model.status.shown
            model.status.clear { $0 == shown }
            updateSlip()
        case .startFailed:
            model.status.clear { $0 == .startFailed }
            updateSlip()
            onReport(.startFailed)
        case .screenAsking, .screenWaiting, .displayGone, nil: break
        }
    }

    /// Leaves the person with macOS's prompt. The button then opens System Settings, for
    /// when the prompt was turned down or macOS had its answer already and showed none.
    private func askForAccess() {
        askedForAccess = true
        if onlyChecksAccess { endRead() }
        // A visit from before says nothing about the answer to this.
        beenToSettings = false
        access.ask()
        askedAt = .now
        model.status.set(.permissionNeeded)
        updateSlip()
    }

    private func openScreenRecordingSettings() {
        askedForAccess = true
        // A check macOS has not answered gives way to the one on coming back.
        if onlyChecksAccess { endRead() }
        access.openList()
        // It may have been in front already, and then nothing says that it came.
        beenToSettings = true
    }

    /// Shows, changes or hides the slip under the bar. Never two at once: a new message
    /// replaces the old with a cut. It hides with the bar and with a cut when the bar folds
    /// into the strip. It stays while a picker is open, above it with the bar.
    private func updateSlip() {
        let message = wantsVisible && !model.showsStrip ? model.status.shown : nil
        guard message != slipShown else { return }
        let was = slipShown
        slipShown = message
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard let message else {
            if model.showsStrip || !animate {
                // Not left as a child: the bar would bring it back, empty, when it shows.
                panel.removeChildWindow(slip)
                slip.orderOut(nil)
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.hide
                context.timingFunction = CAMediaTimingFunction(name: .linear)
                slip.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.slipShown == nil else { return }
                    self.panel.removeChildWindow(self.slip)
                    self.slip.orderOut(nil)
                }
            }
            return
        }
        let view = StatusSlipView(
            model: model, message: message,
            onButton: { [weak self] in self?.pressStatusButton() })
        slip.contentView = FirstClickHostingView(rootView: view)
        placeSlip()
        if slip.parent == nil { panel.addChildWindow(slip, ordered: .above) }
        if was == nil, animate {
            slip.alphaValue = 0
            slip.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.clamp
                context.timingFunction = CAMediaTimingFunction(name: .linear)
                slip.animator().alphaValue = 1
            }
        } else {
            slip.alphaValue = 1
            slip.orderFrontRegardless()
        }
        if message.sentence != was?.sentence {
            // VoiceOver may still be reading macOS's prompt when Syml says it is waiting.
            announce(message.sentence, priority: message == .screenWaiting ? .low : .high)
        }
    }

    private func placeSlip() {
        guard slipShown != nil, let host = slip.contentView, let screen = panel.screen else { return }
        let frame = ToolbarPlacement.slipFrame(
            width: ceil(host.fittingSize.width), bar: panel.frame, visible: screen.visibleFrame)
        slip.setFrame(frame, display: true)
    }

    /// Display mode films the display the bar is on.
    func windowDidChangeScreen(_ notification: Notification) {
        // The area picker covers the display the bar was on, and the display picker outlines
        // it; a bar dragged to another display ends them.
        picker.cancel()
        displayPicker.cancel()
        // macOS moves the bar off a display that was unplugged, before or after it says that
        // the displays changed.
        if leaveMissingDisplay() { return }
        if let display = DisplayPick.display(under: panel.frame, in: namedDisplays) { model.displayName = display.name }
        updateArea()
    }

    // MARK: Displays

    @objc func displaysChanged() {
        keepStripOnADisplay()
        updateSurround()
        leaveMissingDisplay()
        readDisplays()
    }

    /// The readout opens the list of displays while there is more than one, and a name gains or
    /// loses its number as a display of the same name comes or goes.
    private func readDisplays() {
        let displays = namedDisplays
        model.hasOtherDisplays = displays.count > 1
        if let display = displays.first(where: { $0.id == barDisplay }) { model.displayName = display.name }
    }

    /// When the display the bar was on is no longer connected, puts the bar on the main one
    /// and says so. Returns whether it did. Once capture starts it notices by itself, and the
    /// strip says so; if nothing came of it, this looks again as the bar comes back.
    @discardableResult private func leaveMissingDisplay() -> Bool {
        let displays = namedDisplays
        // With no display at all, as while they sleep, the bar waits for one to come back.
        guard let main = displays.first else { return false }
        let counting = Self.isCounting(flow.phase)
        guard flow.phase == .idle || counting else { return false }
        guard wantsVisible, let barDisplay, !displays.contains(where: { $0.id == barDisplay }) else {
            if let display = DisplayPick.display(under: panel.frame, in: displays) {
                self.barDisplay = display.id
                // Displays that share a name can have other numbers now.
                model.displayName = display.name
            }
            return false
        }
        self.barDisplay = main.id
        displayPicker.cancel()
        if counting { apply { $0.escape() } }
        // A recording that could not be deleted or saved still needs the person to act.
        let leftBehind = model.status.all.filter {
            switch $0 {
            case .discardFailed, .saveFailed: true
            default: false
            }
        }
        // A window is still there to film. An area or a display is not, and a recording
        // waiting for macOS to answer would film a display nobody chose.
        if model.mode == .window {
            windowPicker.cancel()
        } else if model.mode == .display {
            modeChanged()
        } else {
            model.mode = .display
        }
        let frame = spot(on: main)
        NSAnimationContext.runAnimationGroup { context in
            // Ends a move still running from the bar's opening.
            context.duration = 0
            panel.animator().setFrame(frame, display: true)
        }
        model.displayName = main.name
        updateArea()
        // This says why a start failed.
        model.status.clear { $0 == .startFailed }
        for message in leftBehind { model.status.set(message) }
        sayDisplayGone(switchedTo: main.name)
        return true
    }

    private func sayDisplayGone(switchedTo name: String) {
        model.status.set(.displayGone(switchedTo: name))
        updateSlip()
        displayGoneTimer?.cancel()
        displayGoneTimer = Task { [weak self, displayGoneLasts] in
            try? await Task.sleep(for: displayGoneLasts)
            if !Task.isCancelled { self?.clearDisplayGone() }
        }
    }

    private func clearDisplayGone() {
        model.status.clearDisplayGone()
        updateSlip()
    }
}

extension BarDisplay {
    /// Nil for a screen without a display number, which macOS never lists.
    @MainActor init?(_ screen: NSScreen) {
        guard let id = screen.displayIdentifier else { return nil }
        self.init(
            id: id, name: screen.localizedName, frame: screen.frame, visible: screen.visibleFrame,
            notch: screen.safeAreaInsets.top)
    }
}

extension NSScreen {
    /// The display's number for Core Graphics and ScreenCaptureKit.
    var displayNumber: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The display's UUID, which stays the same across restarts and rearrangement. A display
    /// without one, such as some virtual displays, is keyed by its display number, which
    /// macOS may later give another display; saved spots and areas are checked against the
    /// display before use, so a stale one is dropped.
    var displayIdentifier: String? {
        guard let number = displayNumber else { return nil }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
            let string = CFUUIDCreateString(nil, uuid)
        else { return "display-\(number)" }
        return string as String
    }
}

/// Calls back after a display has started `frames` new frames, then stops.
@MainActor
private final class FrameWaiter: NSObject {
    private var link: CADisplayLink?
    private var framesLeft: Int
    private let done: () -> Void

    init(screen: NSScreen, frames: Int, done: @escaping () -> Void) {
        framesLeft = frames
        self.done = done
        super.init()
        let link = screen.displayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        framesLeft -= 1
        guard framesLeft <= 0 else { return }
        cancel()
        done()
    }

    /// The display link holds the waiter until it is invalidated here.
    func cancel() {
        link?.invalidate()
        link = nil
    }
}

/// The bar usually is not the key window when the person clicks it, so the first click
/// goes straight to the control under it instead of only making the panel key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

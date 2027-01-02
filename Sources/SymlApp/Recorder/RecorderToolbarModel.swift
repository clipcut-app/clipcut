import Foundation
import Observation

/// What a recording takes in.
enum RecordingMode: String, CaseIterable, Sendable {
    case display, window, area

    var title: String {
        switch self {
        case .display: "Display"
        case .window: "Window"
        case .area: "Area"
        }
    }

    /// The key that picks this mode while the toolbar has focus.
    var key: Character {
        switch self {
        case .display: "1"
        case .window: "2"
        case .area: "3"
        }
    }
}

struct WindowChoice: Equatable, Sendable {
    /// The window server's number for the window, to film it and follow it.
    var id: UInt32
    /// The process that owns it. A closed window's number can go to another app's window,
    /// so the choice holds only while both match.
    var processID: Int32
    var app: String
    var title: String
}

/// An area's size in points.
struct AreaSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// The parts Tab moves between, in the order they sit on the bar. The modes are one stop,
/// as a radio group is: the arrows and 1, 2, 3 change the choice. While recording the bar
/// is the strip, with Stop, Discard and Hide, or its confirm row, with Keep and Discard.
enum ToolbarPart: CaseIterable, Sendable {
    /// `source` is the SOURCE readout, a stop only while it opens the window list.
    case close, settings, modes, source, record
    case stop, discard, hide
    case keep, confirmDiscard
    /// The StatusSlip's button, after Record.
    case statusButton
    /// Show in Finder on the strip, when writing failed.
    case noticeButton
}

/// What a key press on the toolbar comes to.
enum ToolbarKeyResult: Equatable, Sendable {
    case handled, ignored
    /// Press Close, the cog or Record, which the controller carries out.
    case press(ToolbarPart)
}

/// Key codes the toolbar handles itself, so Tab, the arrows, Space and Return work whether
/// or not Keyboard navigation is on in System Settings.
enum ToolbarKeyCode {
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let left: UInt16 = 123
    static let right: UInt16 = 124
}

/// State behind the recording toolbar: the chosen mode, what it will record, and the
/// countdown setting. The mode and countdown are kept across launches.
@MainActor @Observable
final class RecorderToolbarModel {
    static let modeKey = "recorder.mode"
    static let countdownKey = "recorder.countdownOn"
    static let hidesDesktopIconsKey = "recorder.hidesDesktopIcons"
    static let screenAskSeenKey = "recorder.screenAskSeen"
    /// The spec offers one countdown length: Off or 3 s.
    static let countdownLength = 3

    var mode: RecordingMode {
        didSet {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
            if mode != oldValue { onModeChanged() }
            dropFocusOffTheBar()
        }
    }
    /// The name of the display the toolbar records in Display mode.
    var displayName = ""
    /// Whether there is another display to choose. The controller keeps it in step as displays
    /// come and go.
    var hasOtherDisplays = false {
        didSet { if keyFocus == .source, !sourceIsMenu { keyFocus = nil } }
    }
    var window: WindowChoice?
    var area: AreaSize?
    /// The part with keyboard focus, which draws the focus box. Nil until Tab is pressed or
    /// the bar is opened with ⇧⌘1 or the menu; a click clears it.
    var keyFocus: ToolbarPart?
    /// Where the recording is, from Record to the editor. The controller keeps it in step
    /// with its `RecordingFlow`.
    var phase = RecordingFlow.Phase.idle {
        didSet { if !tabParts.contains(where: { $0 == keyFocus }) { keyFocus = defaultFocus } }
    }
    /// Returns once there is no countdown and no recording.
    func becomesIdle() async {
        while phase != .idle {
            await withCheckedContinuation { changed in
                withObservationTracking {
                    _ = phase
                } onChange: {
                    changed.resume()
                }
            }
        }
    }

    /// When capture started, for the strip's time.
    var recordingStartedAt: Date?
    /// When Stop was pressed: the strip's time stops there while the last fragment is written.
    var recordingStoppedAt: Date?
    /// Why capture stopped by itself, shown on the strip in place of its time and buttons.
    var stopNotice: StopNotice? {
        didSet {
            if !tabParts.contains(where: { $0 == keyFocus }) { keyFocus = defaultFocus }
            if stopNotice != oldValue, let error = stopNotice.flatMap({ ReportedError($0.reason) }) { onError(error) }
        }
    }
    /// Set while the disk recordings go to has less than 2 GB free: the strip's time turns
    /// marker and this sentence shows under it.
    var diskWarning: DiskWarning?
    /// Says for a moment under the strip's time that the chosen folder is not available.
    var folderNotice: FolderNotice? {
        didSet { if folderNotice != nil, oldValue == nil { onError(.folderMissing) } }
    }
    /// Hide waits while that shows, so there is room for the folder's name. ⇧⌘1 works all along.
    var offersHide: Bool { folderNotice == nil }
    /// The word RECORDING shows on the strip once the toolbar has folded into it, until Stop.
    var saysRecording = false
    /// The strip was put away with Hide, and recording carries on without it.
    var stripIsHidden = false
    /// Whether Record starts a countdown first. On by default.
    var countdownOn: Bool {
        didSet { defaults.set(countdownOn, forKey: Self.countdownKey) }
    }
    /// Whether recordings leave out the icons on the desktop. Off by default. A recording
    /// that has started keeps to what it was then.
    var hidesDesktopIcons: Bool {
        didSet { defaults.set(hidesDesktopIcons, forKey: Self.hidesDesktopIconsKey) }
    }

    /// Whether Continue was pressed on the sentence that says macOS is about to ask about
    /// the screen. Kept, so the sentence shows once per Mac.
    private(set) var screenAskSeen: Bool {
        didSet { defaults.set(screenAskSeen, forKey: Self.screenAskSeenKey) }
    }

    /// Called before anything that can bring up macOS's prompt about reading the screen.
    /// True when Syml may read it now. The first time it is false and the sentence shows;
    /// the next press, on Continue or Record, goes ahead, and the sentence stays without its
    /// button until macOS has its answer.
    func mayReadScreen() -> Bool {
        if screenAskSeen { return true }
        guard status.all.contains(.screenAsk) else {
            status.set(.screenAsk)
            return false
        }
        screenAskSeen = true
        status.set(.screenAsking)
        return true
    }

    /// Seconds of countdown before recording, or nil when the countdown is off.
    var countdownSeconds: Int? { countdownOn ? Self.countdownLength : nil }

    /// Opens the display picker, when there is more than one display. Set by the toolbar's
    /// controller.
    @ObservationIgnored var onPickDisplay: (_ byKeyboard: Bool) -> Void = { _ in }
    /// Opens the area picker. Set by the toolbar's controller.
    @ObservationIgnored var onPickArea: () -> Void = {}
    /// Opens the window picker. Set by the toolbar's controller.
    @ObservationIgnored var onPickWindow: () -> Void = {}
    /// Opens the list of windows or displays under the SOURCE readout. Set by the toolbar's
    /// controller.
    @ObservationIgnored var onListSource: () -> Void = {}
    /// Runs after the mode changes, by any route. Set by the toolbar's controller.
    @ObservationIgnored var onModeChanged: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Self.modeKey).flatMap(RecordingMode.init(rawValue:)) ?? .display
        screenAskSeen = defaults.bool(forKey: Self.screenAskSeenKey)
        hidesDesktopIcons = defaults.bool(forKey: Self.hidesDesktopIconsKey)
        countdownOn = defaults.object(forKey: Self.countdownKey) == nil || defaults.bool(forKey: Self.countdownKey)
    }

    /// Picks a mode for the keys 1, 2 and 3. Returns false for any other key.
    func handleKey(_ characters: String) -> Bool {
        guard characters.count == 1, let mode = RecordingMode.allCases.first(where: { $0.key == characters.first })
        else { return false }
        choose(mode, byKeyboard: true)
        return true
    }

    /// A press on a mode, by click, key or Space. Pressing Display opens the display picker and
    /// Area the area picker, also when it is already chosen. Window opens the window picker from a click, and the
    /// window list from a key, since the keyboard can't point. The arrows only change the
    /// choice.
    func choose(_ mode: RecordingMode, byKeyboard: Bool = false) {
        self.mode = mode
        if mode == .display { onPickDisplay(byKeyboard) }
        if mode == .area { onPickArea() }
        if mode == .window {
            if byKeyboard && sourceIsMenu { onListSource() } else { onPickWindow() }
        }
    }

    /// The SOURCE readout opens a list of what else to film: the windows, or the displays when
    /// there are two or more. The windows need Screen Recording access: the slip says why, and
    /// their list would have no titles.
    var sourceIsMenu: Bool {
        switch mode {
        case .display: hasOtherDisplays
        case .window: hasScreenAccess
        case .area: false
        }
    }

    /// Moves the choice to the next or previous mode, wrapping at the ends, as arrow keys do
    /// in a radio group.
    func stepMode(by offset: Int) {
        let all = RecordingMode.allCases
        let index = all.firstIndex(of: mode) ?? 0
        mode = all[((index + offset) % all.count + all.count) % all.count]
    }

    /// Whether the bar is the strip. The toolbar stays in place, its parts inert, through the
    /// countdown and the start, and the controller folds it into the strip once capture runs.
    var showsStrip = false

    /// The parts Tab visits on what the bar shows now.
    var tabParts: [ToolbarPart] {
        switch phase {
        case .recording: [.stop, .discard] + (offersHide ? [.hide] : [])
        case .confirmingDiscard: [.keep, .confirmDiscard]
        case .stopNotice: stopNotice?.buttonTitle != nil ? [.noticeButton] : []
        case .starting, .stopping, .discarding, .countdown, .flash: []
        case .idle:
            [.close, .settings, .modes] + (sourceIsMenu ? [.source] : []) + (canRecord ? [.record] : [])
                + (status.shown?.buttonTitle != nil ? [.statusButton] : [])
        }
    }

    /// The confirm row opens with Keep focused, as its default button.
    private var defaultFocus: ToolbarPart? {
        phase == .confirmingDiscard ? .keep : nil
    }

    /// Tab and Shift-Tab move through `tabParts`, wrapping at the ends. On the toolbar that
    /// is Close, the cog, the modes and Record, which is skipped while it is off.
    func moveFocus(forward: Bool) {
        let parts = tabParts
        guard !parts.isEmpty else { return }
        guard let current = keyFocus, let index = parts.firstIndex(of: current) else {
            keyFocus = forward ? parts.first : parts.last
            return
        }
        keyFocus = parts[(index + (forward ? 1 : -1) + parts.count) % parts.count]
    }

    /// Handles a key press on the toolbar. Command, Option and Control are left to the caller.
    func handleKey(code: UInt16, characters: String, shift: Bool, isRepeat: Bool) -> ToolbarKeyResult {
        switch code {
        case ToolbarKeyCode.tab:
            moveFocus(forward: !shift)
            return .handled
        case _ where shift:
            return .ignored
        case ToolbarKeyCode.left, ToolbarKeyCode.right:
            // The arrows change the mode, unless Close, the cog or Record has focus.
            guard phase == .idle, keyFocus == nil || keyFocus == .modes else { return .ignored }
            stepMode(by: code == ToolbarKeyCode.left ? -1 : 1)
            return .handled
        case ToolbarKeyCode.space, ToolbarKeyCode.returnKey, ToolbarKeyCode.enter:
            guard let keyFocus, tabParts.contains(keyFocus) else { return .ignored }
            // Holding the key down presses once; Record must not start and stop on repeat.
            if isRepeat { return .handled }
            if keyFocus == .modes {
                choose(mode, byKeyboard: true)
                return .handled
            }
            return .press(keyFocus)
        default:
            guard phase == .idle else { return .ignored }
            return handleKey(characters) ? .handled : .ignored
        }
    }

    /// Notices for the StatusSlip under the toolbar.
    var status = StatusMessages() {
        didSet {
            if !tabParts.contains(where: { $0 == keyFocus }) { keyFocus = nil }
            for message in status.all where !isPuttingBack && !oldValue.all.contains(message) {
                if let error = ReportedError(message) { onError(error) }
            }
        }
    }
    /// Shows `messages` again that were only taken down on the way: they are no new errors.
    func putBack(_ messages: [StatusMessage]) {
        isPuttingBack = true
        defer { isPuttingBack = false }
        for message in messages { status.set(message) }
    }
    @ObservationIgnored private var isPuttingBack = false
    /// Called with each error the toolbar or the strip shows.
    @ObservationIgnored var onError: @MainActor (ReportedError) -> Void = { _ in }
    /// Whether macOS lets Syml record the screen. Record is off without it.
    var hasScreenAccess = true {
        didSet { dropFocusOffTheBar() }
    }

    /// A part that leaves the bar takes the focus box with it.
    private func dropFocusOffTheBar() {
        if let keyFocus, !tabParts.contains(keyFocus) { self.keyFocus = nil }
    }

    /// Exactly what Record will film.
    var sourceReadout: String {
        switch mode {
        case .display:
            return displayName
        case .window:
            guard let window else { return "No window chosen" }
            return window.title.isEmpty ? window.app : "\(window.app), \(window.title)"
        case .area:
            guard let area else { return "No area chosen" }
            return "\(area.width) × \(area.height)"
        }
    }

    /// While a picker is open the bar sits at 40% above it. The area picker brings it back to
    /// full strength once there is an area, so Record reads as ready; the window picker closes
    /// as a window is chosen, so the bar stays dimmed there. In Display mode a display is
    /// always chosen, so the bar is never dimmed.
    var dimsBarWhilePicking: Bool {
        switch mode {
        case .display: false
        case .window: true
        case .area: area == nil
        }
    }

    /// Record is off until there is something to film.
    var canRecord: Bool {
        guard hasScreenAccess else { return false }
        return switch mode {
        case .display: !displayName.isEmpty
        case .window: window != nil
        case .area: area != nil
        }
    }

    var recordAccessibilityLabel: String {
        guard let seconds = countdownSeconds else { return "Record" }
        return "Record, starts a \(seconds) second countdown"
    }
}

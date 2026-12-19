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
    var app: String
    var title: String
}

/// An area's size in points.
struct AreaSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// The parts Tab moves between, in the order they sit on the bar. The modes are one stop,
/// as a radio group is: the arrows and 1, 2, 3 change the choice.
enum ToolbarPart: CaseIterable, Sendable {
    case close, modes, record
}

/// What a key press on the toolbar comes to.
enum ToolbarKeyResult: Equatable, Sendable {
    case handled, ignored
    /// Press Close or Record, which the controller carries out.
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
    /// The spec offers one countdown length: Off or 3 s.
    static let countdownLength = 3

    var mode: RecordingMode {
        didSet {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
            if mode != oldValue { onModeChanged() }
        }
    }
    /// The name of the display the toolbar records in Display mode.
    var displayName = ""
    var window: WindowChoice?
    var area: AreaSize?
    /// The part with keyboard focus, which draws the focus box. Nil until Tab is pressed or
    /// the bar is opened with ⇧⌘1 or the menu; a click clears it.
    var keyFocus: ToolbarPart?
    /// Whether Record starts a countdown first. On by default.
    var countdownOn: Bool {
        didSet { defaults.set(countdownOn, forKey: Self.countdownKey) }
    }

    /// Seconds of countdown before recording, or nil when the countdown is off.
    var countdownSeconds: Int? { countdownOn ? Self.countdownLength : nil }

    /// Opens the area picker. Set by the toolbar's controller.
    @ObservationIgnored var onPickArea: () -> Void = {}
    /// Runs after the mode changes, by any route. Set by the toolbar's controller.
    @ObservationIgnored var onModeChanged: () -> Void = {}
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = defaults.string(forKey: Self.modeKey).flatMap(RecordingMode.init(rawValue:)) ?? .display
        countdownOn = defaults.object(forKey: Self.countdownKey) == nil || defaults.bool(forKey: Self.countdownKey)
    }

    /// Picks a mode for the keys 1, 2 and 3. Returns false for any other key.
    func handleKey(_ characters: String) -> Bool {
        guard characters.count == 1, let mode = RecordingMode.allCases.first(where: { $0.key == characters.first })
        else { return false }
        choose(mode)
        return true
    }

    /// A press on a mode, by click, key or Space. Pressing Area opens the area picker, also
    /// when Area is already chosen. The arrows only change the choice.
    func choose(_ mode: RecordingMode) {
        self.mode = mode
        if mode == .area { onPickArea() }
    }

    /// Moves the choice to the next or previous mode, wrapping at the ends, as arrow keys do
    /// in a radio group.
    func stepMode(by offset: Int) {
        let all = RecordingMode.allCases
        let index = all.firstIndex(of: mode) ?? 0
        mode = all[((index + offset) % all.count + all.count) % all.count]
    }

    /// Tab and Shift-Tab: Close, the modes, Record, wrapping at the ends. Record is skipped
    /// while it is off.
    func moveFocus(forward: Bool) {
        let parts = ToolbarPart.allCases.filter { $0 != .record || canRecord }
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
            // The arrows change the mode, unless Close or Record has focus.
            guard keyFocus == nil || keyFocus == .modes else { return .ignored }
            stepMode(by: code == ToolbarKeyCode.left ? -1 : 1)
            return .handled
        case ToolbarKeyCode.space, ToolbarKeyCode.returnKey, ToolbarKeyCode.enter:
            guard let keyFocus else { return .ignored }
            // Holding the key down presses once; Record must not start and stop on repeat.
            if isRepeat || (keyFocus == .record && !canRecord) { return .handled }
            if keyFocus == .modes {
                choose(mode)
                return .handled
            }
            return .press(keyFocus)
        default:
            return handleKey(characters) ? .handled : .ignored
        }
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

    /// Record is off until there is something to film.
    var canRecord: Bool {
        switch mode {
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

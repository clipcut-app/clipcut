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

/// State behind the recording toolbar: the chosen mode, what it will record, and the
/// countdown setting. The mode and countdown are kept across launches.
@MainActor @Observable
final class RecorderToolbarModel {
    static let modeKey = "recorder.mode"
    static let countdownKey = "recorder.countdownOn"
    /// The spec offers one countdown length: Off or 3 s.
    static let countdownLength = 3

    var mode: RecordingMode {
        didSet { defaults.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// The name of the display the toolbar records in Display mode.
    var displayName = ""
    var window: WindowChoice?
    var area: AreaSize?
    /// Whether Record starts a countdown first. On by default.
    var countdownOn: Bool {
        didSet { defaults.set(countdownOn, forKey: Self.countdownKey) }
    }

    /// Seconds of countdown before recording, or nil when the countdown is off.
    var countdownSeconds: Int? { countdownOn ? Self.countdownLength : nil }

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
        self.mode = mode
        return true
    }

    /// Moves the choice to the next or previous mode, wrapping at the ends, as arrow keys do
    /// in a radio group.
    func stepMode(by offset: Int) {
        let all = RecordingMode.allCases
        let index = all.firstIndex(of: mode) ?? 0
        mode = all[((index + offset) % all.count + all.count) % all.count]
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

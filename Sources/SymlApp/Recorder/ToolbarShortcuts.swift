import Foundation

/// Global shortcuts. They hold Shift and Command with a number key, and leave ⇧⌘3 to ⇧⌘5
/// to the macOS screenshot keys.
enum ToolbarShortcut: UInt32, CaseIterable, Sendable {
    /// Shows or hides the recording toolbar, or the strip while recording.
    case toggleToolbar = 1
    /// Starts recording, or stops it.
    case toggleRecording = 2

    /// The number key, together with Shift and Command.
    var number: Character {
        switch self {
        case .toggleToolbar: "1"
        case .toggleRecording: "2"
        }
    }

    var label: String { "⇧⌘\(number)" }

    /// macOS uses these for screenshots and screen recording.
    static let reservedNumbers: Set<Character> = ["3", "4", "5"]
}

/// ⇧⌘2, which starts and stops recording from anywhere, as the strip shows it.
enum RecordingShortcut {
    static let label = ToolbarShortcut.toggleRecording.label
}

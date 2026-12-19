import Foundation

/// Global shortcuts. They hold Shift and Command with a number key, and leave ⇧⌘3 to ⇧⌘5
/// to the macOS screenshot keys.
enum ToolbarShortcut: UInt32, CaseIterable, Sendable {
    /// Shows or hides the recording toolbar.
    case toggleToolbar = 1

    /// The number key, together with Shift and Command.
    var number: Character {
        switch self {
        case .toggleToolbar: "1"
        }
    }

    var label: String { "⇧⌘\(number)" }

    /// macOS uses these for screenshots and screen recording.
    static let reservedNumbers: Set<Character> = ["3", "4", "5"]
}

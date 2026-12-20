import Foundation

/// The one sentence the StatusSlip under the toolbar can show. Never under the strip:
/// while recording, notices stay on the strip.
enum StatusMessage: Equatable, Sendable {
    /// Screen Recording is not allowed for ClipCut. Lasts until access is granted.
    case permissionNeeded
    /// Capture could not start. Lasts until the next Record press, a mode change or the
    /// bar hides.
    case startFailed
    /// Discard could not delete the recording at this package. Lasts until its button is
    /// pressed, the next Record press, a mode change or the bar hides.
    case discardFailed(URL)
    /// Stop was pressed, and the movie at this package was filmed but could not be
    /// finished; `diskFull` when the disk ran out of room. Lasts as `discardFailed` does,
    /// and stands as high: the file left needs the person to act.
    case saveFailed(URL, diskFull: Bool)
    /// The display the toolbar was on went away, so it moved. Lasts 6 s or until a press
    /// on the bar.
    case displayGone(switchedTo: String)

    var sentence: String {
        switch self {
        case .permissionNeeded: "ClipCut needs Screen Recording access."
        case .startFailed: RecordingFlow.startFailedSentence
        case .discardFailed: "Could not delete the recording. It is still in ~/Movies/ClipCut."
        case .saveFailed(_, diskFull: true): "Disk full. Could not finish saving the recording."
        case .saveFailed(_, diskFull: false): "Could not finish saving the recording. It is in ~/Movies/ClipCut."
        case .displayGone(let name): "That display is gone. Switched to \(name)."
        }
    }

    var buttonTitle: String? {
        switch self {
        case .permissionNeeded: "Open System Settings"
        case .discardFailed, .saveFailed: "Show in Finder"
        case .startFailed, .displayGone: nil
        }
    }

    /// When two are true at once, the slip shows the higher one.
    var priority: Int {
        switch self {
        case .permissionNeeded: 4
        case .discardFailed, .saveFailed: 3
        case .startFailed: 2
        case .displayGone: 1
        }
    }

    static let displayGoneLasts = Duration.seconds(6)
}

/// The messages that are true now; the slip shows the one that matters most.
struct StatusMessages: Equatable, Sendable {
    private(set) var all: [StatusMessage] = []

    var shown: StatusMessage? { all.max { $0.priority < $1.priority } }

    mutating func set(_ message: StatusMessage) {
        all.removeAll { $0.priority == message.priority }
        all.append(message)
    }

    mutating func clear(_ matches: (StatusMessage) -> Bool) {
        all.removeAll(where: matches)
    }

    /// Record pressed, the mode changed, or the bar hid: a failed start, discard or save is
    /// old news.
    mutating func clearAfterPress() {
        clear {
            switch $0 {
            case .startFailed, .discardFailed, .saveFailed: true
            case .permissionNeeded, .displayGone: false
            }
        }
    }

    /// Any press on the bar ends the display notice.
    mutating func clearDisplayGone() {
        clear {
            if case .displayGone = $0 { true } else { false }
        }
    }
}

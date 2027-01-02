import Foundation
import SymlCore

/// The one sentence the StatusSlip under the toolbar can show. Never under the strip:
/// while recording, notices stay on the strip.
enum StatusMessage: Equatable, Sendable {
    /// Screen Recording is not allowed for Syml. Lasts until access is granted.
    case permissionNeeded
    /// The same while macOS has not asked about this copy of Syml yet: the button brings
    /// up macOS's prompt, which has its own way to System Settings. Lasts until it is pressed.
    case accessAsk
    /// Said once per Mac before Syml first reads the screen, because macOS then asks in
    /// words of its own. Lasts until Continue or Record is pressed, a mode change or the
    /// bar hides.
    case screenAsk
    /// The same sentence without its button, beside macOS's prompt until that is answered.
    case screenAsking
    /// macOS has not answered the screen read for a while. Lasts until it does, a mode change
    /// or the bar hides.
    case screenWaiting
    /// The person turned macOS's prompt down. Reads as `permissionNeeded`, but Record stays
    /// on so a press can bring the prompt back. Lasts as `startFailed` does.
    case screenRefused
    /// Capture could not start. Lasts until its button or Record is pressed, a mode change or
    /// the bar hides.
    case startFailed
    /// Discard could not delete the recording at this package, or left it alone because it
    /// was `moved` out of the folder it was recorded in. Lasts until its button is pressed,
    /// the next Record press, a mode change or the bar hides.
    case discardFailed(URL, moved: Bool)
    /// Stop was pressed, and the movie at this package was filmed but could not be
    /// finished; `diskFull` when the disk ran out of room. Lasts as `discardFailed` does,
    /// and stands as high: the file left needs the person to act.
    case saveFailed(URL, diskFull: Bool)
    /// The display the toolbar was on went away, so it moved. Lasts 6 s or until a press
    /// on the bar.
    case displayGone(switchedTo: String)

    /// As VoiceOver reads it.
    var sentence: String { sentence(naming: \.full) }

    /// `name` writes the folder, for a sentence that has one.
    func sentence(naming name: (SaveFolderName) -> String) -> String {
        switch self {
        case .permissionNeeded, .accessAsk, .screenRefused: "Syml needs Screen Recording access."
        case .screenAsk, .screenAsking:
            "macOS will ask about your screen and audio. Syml records the screen only, never sound."
        case .screenWaiting: "Waiting for macOS to answer."
        case .startFailed: RecordingFlow.startFailedSentence
        case .discardFailed(_, moved: true): "Could not delete the recording. It was moved to another folder."
        case .discardFailed(let left, moved: false):
            "Could not delete the recording. It is still in \(name(Self.folder(of: left)))."
        case .saveFailed(_, diskFull: true): "Disk full. Could not finish saving the recording."
        case .saveFailed(let left, diskFull: false):
            "Could not finish saving the recording. It is in \(name(Self.folder(of: left)))."
        case .displayGone(let name): "That display is gone. Switched to \(name)."
        }
    }

    /// The folder a recording is in. What is left of one that was moved is its folder.
    private static func folder(of left: URL) -> SaveFolderName {
        let isPackage = ProjectFile.readableExtensions.contains(left.pathExtension)
        return SaveFolderName(isPackage ? left.deletingLastPathComponent() : left)
    }

    var buttonTitle: String? {
        switch self {
        case .permissionNeeded, .screenRefused: "Open System Settings"
        case .accessAsk, .screenAsk: "Continue"
        case .discardFailed, .saveFailed: "Show in Finder"
        case .startFailed: "Report…"
        case .screenAsking, .screenWaiting, .displayGone: nil
        }
    }

    /// When two are true at once, the slip shows the higher one.
    var priority: Int {
        switch self {
        case .permissionNeeded, .accessAsk, .screenAsk, .screenAsking, .screenWaiting, .screenRefused: 4
        case .discardFailed, .saveFailed: 3
        case .startFailed: 2
        case .displayGone: 1
        }
    }

    /// After a discard that left the recording at `package`, when `folder` is where it was made.
    static func discardLeft(_ package: URL, recordedIn folder: URL) -> StatusMessage {
        let now = package.deletingLastPathComponent().resolvingSymlinksInPath().path(percentEncoded: false)
        let made = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        func trimmed(_ path: String) -> Substring { path.hasSuffix("/") ? path.dropLast() : path[...] }
        return .discardFailed(package, moved: trimmed(now) != trimmed(made))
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
            case .startFailed, .discardFailed, .saveFailed, .screenRefused: true
            // Record goes on from the sentence before macOS asks instead of ending it, and
            // asks macOS again while it has not answered.
            case .permissionNeeded, .accessAsk, .screenAsk, .screenAsking, .screenWaiting, .displayGone: false
            }
        }
    }

    /// macOS answered, the mode changed or the bar hid: the sentences about its question go.
    mutating func dropScreenAsk() {
        clear { $0 == .screenAsk || $0 == .screenAsking || $0 == .screenWaiting }
    }

    /// Any press on the bar ends the display notice.
    mutating func clearDisplayGone() {
        clear {
            if case .displayGone = $0 { true } else { false }
        }
    }
}

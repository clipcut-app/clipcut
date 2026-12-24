import Foundation

/// How a capture that stopped by itself ended, as the engine reports it.
enum CaptureEnding: Equatable, Sendable {
    /// The recording was saved and the editor can open it. `length` is how long it is.
    case saved(StopNotice.Reason, length: Duration)
    /// Something was filmed, but the project could not be saved.
    case unsaved(StopNotice.Reason)
    /// Nothing was filmed: it counts as a failed start.
    case nothingFilmed

    var isSaved: Bool {
        if case .saved = self { true } else { false }
    }

    /// Whether writing failed before the end, so that what was saved is not all that was filmed.
    var isCutShort: Bool {
        switch self {
        case .saved(.diskFull, _), .saved(.writeFailed, _): true
        case .saved, .unsaved, .nothingFilmed: false
        }
    }
}

/// The sentence the strip shows when capture stops by itself, in place of the time, Stop
/// and Discard, with the lamp out. It stays while the editor opens what was saved.
struct StopNotice: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        /// Screen Recording access was turned off.
        case accessTurnedOff
        /// The recorded display was disconnected.
        case displayGone
        /// The recorded window closed.
        case windowClosed
        case diskFull
        /// Any other write failure.
        case writeFailed
        /// macOS interrupted capture, pointer events fell behind, the encoder ran out of
        /// resources, or the recording reached the longest a project allows.
        case other
    }

    var reason: Reason
    /// How much was recorded when capture stopped.
    var savedUpTo: Duration
    /// Where the recording is.
    var folder: SaveFolderName

    /// As VoiceOver reads it.
    var sentence: String { sentence(naming: \.full) }

    func sentence(naming name: (SaveFolderName) -> String) -> String {
        let time = Timecode.message(savedUpTo)
        return switch reason {
        case .accessTurnedOff: "Recording stopped. Screen Recording access was turned off."
        case .displayGone: "Display disconnected at \(time). Recording stopped."
        case .windowClosed: "The window closed at \(time). Recording stopped."
        case .diskFull: "Disk full. Saved up to \(time)."
        case .writeFailed: "Could not write to \(name(folder)). Saved up to \(time)."
        case .other: "Recording stopped. Saved up to \(time)."
        }
    }

    /// Only a write failure has a button.
    var buttonTitle: String? {
        reason == .writeFailed ? "Show in Finder" : nil
    }

    /// How long the strip shows the sentence before it goes.
    static let lasts = Duration.seconds(6)
}

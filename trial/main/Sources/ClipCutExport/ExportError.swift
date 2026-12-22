import AVFoundation
import ClipCutCore
import Foundation

public enum ExportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The project has problems that `Project.validate()` reports. Nothing is exported from it.
    case invalidProject([ProjectIssue])
    /// The file's name is empty, hidden, too long, or has a path separator or control character.
    case invalidFileName
    /// The destination folder could not be opened.
    case destinationUnavailable(String)
    /// The file being written is no longer in the destination folder, or is not a file:
    /// the folder was replaced while the export ran, or something else took the file's place.
    case destinationChanged
    /// The file's name and every numbered name after it are taken.
    case namesTaken
    case diskFull
    case writeFailed(String)
    /// The recording's movie is missing, outside the project, or cannot be decoded.
    case unreadableRecording(String)
    /// The GPU could not draw a frame, or a resource for drawing could not be made.
    case renderFailed(String)
    /// The video encoder could not start or stopped.
    case encodeFailed(String)
    /// The export completed no frame for too long, because this Mac's video decoder or
    /// encoder stopped answering. No file was saved.
    case stalled
    /// The task running the export was cancelled. No file was saved.
    case cancelled

    public var description: String {
        switch self {
        case .invalidProject(let issues):
            "the project cannot be exported:\n" + issues.map { "  \($0)" }.joined(separator: "\n")
        case .invalidFileName: "the video's name is not a usable file name"
        case .destinationUnavailable(let detail): "could not open the destination folder: \(detail)"
        case .destinationChanged: "the destination folder was moved or replaced while the video was being written"
        case .namesTaken: "every name for the video is already taken in the destination folder"
        case .diskFull: "the disk is full"
        case .writeFailed(let detail): "could not write the video: \(detail)"
        case .unreadableRecording(let detail): "could not read the recording: \(detail)"
        case .renderFailed(let detail): "could not draw the video: \(detail)"
        case .encodeFailed(let detail): "could not encode the video: \(detail)"
        case .stalled: "the export stopped making progress, so it was ended"
        case .cancelled: "the export was stopped"
        }
    }

    /// The error for a failed write, from its error number. A full disk, or a full quota,
    /// gets its own case so the app can say how much space is needed.
    static func writing(_ code: Int32) -> ExportError {
        code == ENOSPC || code == EDQUOT ? .diskFull : .writeFailed(String(cString: strerror(code)))
    }

    /// The error for an encoder that failed. A full disk is found by its own code, or by
    /// the system error underneath, and gets its own case like a failed write does.
    static func encoding(_ error: (any Error)?) -> ExportError {
        guard let error else { return .encodeFailed("the encoder stopped") }
        var next: NSError? = error as NSError
        for _ in 0..<4 {
            guard let current = next else { break }
            let isFull =
                switch (current.domain, current.code) {
                case (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue): true
                case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)): true
                case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError): true
                default: false
                }
            if isFull { return .diskFull }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .encodeFailed(brief(error))
    }

    /// An error's domain and code. Its description can hold a file path, which must not
    /// reach logs or the screen.
    static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) error \(error.code)"
    }
}

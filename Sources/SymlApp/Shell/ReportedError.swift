/// An error Syml showed, as a report names it: one of these sentences and no other. A case
/// holds nothing, so the name of a folder, a file or a display that was in the sentence on
/// screen can't come along, and neither can what macOS said.
enum ReportedError: String, CaseIterable, Sendable {
    case startFailed = "Could not start filming."
    case notDeleted = "Could not delete the recording. It is still in the save folder."
    case movedBeforeDeleting = "Could not delete the recording. It was moved to another folder."
    case notFinished = "Could not finish saving the recording. It is in the save folder."
    case notFinishedDiskFull = "Disk full. Could not finish saving the recording."

    case stoppedAccessOff = "Recording stopped. Screen Recording access was turned off."
    case stoppedDisplayGone = "Display disconnected. Recording stopped."
    case stoppedDiskFull = "Disk full. The recording stopped."
    case stoppedWriting = "Could not write to the save folder. The recording stopped."
    case stopped = "Recording stopped by itself."
    case cutShort = "This recording was cut short."
    case neverFinished = "This recording was never finished."
    case nothingSaved = "This recording ended before any of it was saved."
    case folderMissing = "The save folder is not available."

    case editsNotKept = "Could not save your edits to the save folder."
    case noSpace = "Not enough space to save."
    case saveDiskFull = "Save stopped: the disk is full."
    case cantWrite = "Could not write to the save folder. Nothing was saved."
    case cantWriteElsewhere = "The save folder is not available. Could not write to ~/Movies/Syml."
    case notMoved = "Could not write to the save folder. The MP4 was not saved."
    case encoderFailed = "Save stopped: the video could not be encoded."
    case recordingUnreadable = "Save stopped: the recording in this project can't be read."
    case stalled = "Save stopped: no progress for a minute."

    case cantRename = "Syml can't rename this recording."
    case keptMP4Name = "The recording is renamed, but its MP4 is not."
    case movieMissing = "The recording file is missing from this project."
    case cantPlay = "Syml can't play the recording in this project."
    case newerVersion = "This recording was made with a newer Syml."
    case projectUnreadable = "Syml can't read this project."
    case projectNotWritten = "Syml could not write to the save folder."
    case notTrashed = "Could not move the recording to the Trash."
    case folderNotKept = "Could not switch to another save folder."

    var sentence: String { rawValue }
}

// Each is nil for a message that isn't about an error, or asks for something.

extension ReportedError {
    init?(_ message: StatusMessage) {
        switch message {
        case .startFailed: self = .startFailed
        case .discardFailed(_, let moved): self = moved ? .movedBeforeDeleting : .notDeleted
        case .saveFailed(_, let diskFull): self = diskFull ? .notFinishedDiskFull : .notFinished
        case .permissionNeeded, .accessAsk, .screenAsk, .screenAsking, .screenWaiting, .screenRefused, .displayGone:
            return nil
        }
    }

    init?(_ reason: StopNotice.Reason) {
        switch reason {
        case .accessTurnedOff: self = .stoppedAccessOff
        case .displayGone: self = .stoppedDisplayGone
        case .diskFull: self = .stoppedDiskFull
        case .writeFailed: self = .stoppedWriting
        case .other: self = .stopped
        // The person closed it.
        case .windowClosed: return nil
        }
    }

    init?(_ status: EditorStatus) {
        switch status {
        case .editsNotKept: self = .editsNotKept
        case .savedElsewhere: self = .folderMissing
        case .noSpace, .notSavedElsewhere(_, _, .noSpace): self = .noSpace
        case .diskFull, .notSavedElsewhere(_, _, .diskFull): self = .saveDiskFull
        case .cantWrite: self = .cantWrite
        case .notSavedElsewhere(_, _, .cantWrite): self = .cantWriteElsewhere
        case .encoderFailed: self = .encoderFailed
        case .recordingUnreadable: self = .recordingUnreadable
        case .stalled: self = .stalled
        case .cantRename: self = .cantRename
        case .keptMP4Name: self = .keptMP4Name
        case .cutShort: self = .cutShort
        case .saving, .waiting, .saved, .stopped, .tooLittleLeft: return nil
        }
    }

    init(_ failure: EditorOpenFailure) {
        switch failure {
        case .newerVersion: self = .newerVersion
        case .unreadable: self = .projectUnreadable
        }
    }

    init?(_ state: CutShortRecording.State) {
        switch state {
        case .recoverable: self = .neverFinished
        case .empty: self = .nothingSaved
        case .notWritten: self = .projectNotWritten
        case .notTrashed: self = .notTrashed
        case .mayBeRecording, .beingWritten: return nil
        }
    }
}

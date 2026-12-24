import ClipCutCore
import ClipCutExport
import Foundation
import Observation

/// Save MP4: one press, no dialog. Names the file, checks for room, runs the export and
/// says how it went. The export itself is handed in, so this runs without an encoder in
/// tests.
@MainActor @Observable
final class MP4Saver {
    enum State: Equatable {
        case idle
        /// Frames are being written. `fraction` is the share done, from 0 to 1.
        case saving(file: String, fraction: Double)
        /// Every frame is written and the file is being moved into place. This can't be stopped.
        case finishing(file: String)
    }

    /// A saved MP4.
    struct Saved: Equatable, Sendable {
        var url: URL
        var width: Int
        var height: Int
        var duration: MediaTime
        var bytes: Int

        var fileName: String { url.lastPathComponent }
    }

    /// The parts of saving that need the encoder and the disk.
    struct Exporting {
        /// About how many bytes the file will take.
        var estimate: (Project) async throws(ExportError) -> Int
        /// Bytes free for the file in a folder, or nil if the disk doesn't say. A disk that
        /// gives no answer in a few seconds counts as unavailable.
        var freeSpace: (URL) async throws(ExportError) -> Int64?
        /// Removes what saves that crashed left in a folder, hidden and perhaps large. It
        /// takes a few seconds at most.
        var clearLeftovers: (URL) async -> Void = { _ in }
        /// Saves `project` into the folder under the name, or the name with a number added.
        /// Throws `ExportError.cancelled` once its task is cancelled.
        var export:
            (Project, URL, String, @escaping @Sendable (ExportProgress) -> Void) async throws(ExportError) -> Saved
        /// Whether a saved file is still where it was put.
        var isInPlace: @Sendable (Saved) -> Bool = { file in
            // A file of another size under the same name is not the one that was saved.
            let found = try? FileManager.default.attributesOfItem(atPath: file.url.path)
            return found?[.type] as? FileAttributeType == .typeRegular
                && (found?[.size] as? NSNumber)?.intValue == file.bytes
        }
    }

    /// Where a save goes: the folder in Settings, or ~/Movies/ClipCut when it is not there.
    struct Destination {
        /// The folder in Settings, whether or not it is there now.
        var name: SaveFolderName
        /// ~/Movies/ClipCut.
        var standard: URL
        /// Looks for the folder. It takes a few seconds at most.
        var find: @MainActor () async -> SaveFolder.Place
    }

    private(set) var state = State.idle
    /// What the status line says about saving, until the next save or edit clears it.
    private(set) var status: EditorStatus?
    /// The last file saved from this window, for the file chip. Nil once it has been moved
    /// or deleted.
    private(set) var lastSaved: Saved?
    /// The folder the last save went to, or tried to.
    @ObservationIgnored private(set) var folder: URL?
    @ObservationIgnored private var isLooking = false
    /// The project as it was in that file.
    @ObservationIgnored private(set) var savedProject: Project?
    /// Shows a saved file in Finder.
    @ObservationIgnored var onShowInFinder: ((URL) -> Void)?
    /// Closing the window or quitting while saving asks first, in place of the save row:
    /// Stop saving and close?
    private(set) var isAskingToClose = false
    /// Called once a save that was asked to stop and close has ended, saved or not.
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var closesWhenEnded = false
    /// How long Stop and close waits for the save to end before closing anyway, so a disk
    /// that stops answering can't hold up closing, quitting or logging out. The same as
    /// the wait for edits to be written when ClipCut quits.
    @ObservationIgnored var closeLimit = Duration.seconds(5)

    @ObservationIgnored private let exporting: Exporting
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts saves, so a progress report from an earlier one is ignored, and the timeline
    /// can tell what was marked before the last one started. Not observed: it goes up only
    /// as a save starts, when `state` changes too.
    @ObservationIgnored private(set) var saveNumber = 0

    init(exporting: Exporting, calendar: Calendar = .current) {
        self.exporting = exporting
        self.calendar = calendar
    }

    var isSaving: Bool { state != .idle }

    /// Stop is offered until every frame is written.
    var canStop: Bool {
        if case .saving = state { true } else { false }
    }

    /// Starts saving `project`. The file is named after `recordingName`, the recording's name
    /// as the header shows it. Does nothing while a save is running.
    func save(_ project: Project, named recordingName: String, to destination: Destination) {
        guard !isSaving else { return }
        saveNumber += 1
        let number = saveNumber
        let name = Self.fileName(recordingName: recordingName, recordedAt: project.createdAt, calendar: calendar)
        let file = name + ".mp4"
        state = .saving(file: file, fraction: 0)
        status = .saving(file: file, folder: destination.name)
        task = Task {
            let found = await destination.find()
            var skipped = found.skipped.map { SaveFolderName($0) }
            // A folder that was renamed or moved is found under its new name.
            let folder = found.url == destination.standard ? destination.name : SaveFolderName(found.url)
            var ended: EditorStatus?
            if skipped == nil {
                status = .saving(file: file, folder: folder)
                ended = await write(project, as: name, to: found.url, called: folder)
                // It looked fine a moment ago.
                if ended == nil, found.url != destination.standard { skipped = folder }
            }
            let standard = SaveFolderName(destination.standard)
            if let skipped {
                status = .saving(file: file, folder: standard)
                ended = await write(project, as: name, to: destination.standard, called: standard)
                if case .saved = ended { ended = .savedElsewhere(skipped: skipped, folder: standard) }
            }
            // Without a skipped folder it was the standard one all along.
            self.ended(number, status: ended ?? .cantWrite(folder: skipped == nil ? folder : standard))
        }
    }

    /// Writes the file, and returns what to say about it. Nil when there is no such folder,
    /// or it takes no files; nothing has been written then.
    private func write(
        _ project: Project, as name: String, to folder: URL, called folderName: SaveFolderName
    ) async -> EditorStatus? {
        self.folder = folder
        let number = saveNumber
        var estimate = 0
        do throws(ExportError) {
            // Stop pressed while the folder was looked for.
            guard !Task.isCancelled else { throw .cancelled }
            estimate = try await exporting.estimate(project)
            // Or while the movie was being read for the estimate.
            guard !Task.isCancelled else { throw .cancelled }
            var free = try await exporting.freeSpace(folder)
            if !Self.hasRoom(estimate: estimate, free: free) {
                await exporting.clearLeftovers(folder)
                guard !Task.isCancelled else { throw .cancelled }
                free = try await exporting.freeSpace(folder)
            }
            guard Self.hasRoom(estimate: estimate, free: free) else {
                return .noSpace(needed: Self.size(Self.needed(estimate: estimate)), free: Self.size(free ?? 0))
            }
            let saved = try await exporting.export(project, folder, name) { [weak self] progress in
                Task { @MainActor in self?.progressed(progress, save: number, file: name + ".mp4") }
            }
            savedProject = project
            lastSaved = saved
            return .saved(
                length: EditorModel.length(saved.duration), width: saved.width, height: saved.height,
                size: Self.size(Int64(saved.bytes)))
        } catch .destinationUnavailable {
            return nil
        } catch {
            return Self.status(for: error, folderName: folderName, needed: Self.needed(estimate: estimate))
        }
    }

    /// Stops the save, unless every frame is written and the file is being moved into place.
    func stop() {
        guard canStop else { return }
        task?.cancel()
    }

    /// Asks whether to stop saving and close, while a save runs. Returns whether anything is
    /// being saved, so the window knows to stay open.
    func askToClose() -> Bool {
        guard isSaving else { return false }
        isAskingToClose = true
        return true
    }

    /// Keep saving: the save row comes back.
    func keepSaving() {
        isAskingToClose = false
    }

    /// Stop and close: stops the save, or lets the file finish moving into place, then
    /// calls `onClose` once it has ended, or after `closeLimit`, whichever comes first.
    func stopAndClose() {
        guard isAskingToClose else { return }
        isAskingToClose = false
        closesWhenEnded = true
        stop()
        let number = saveNumber
        Task { [weak self, closeLimit] in
            try? await Task.sleep(for: closeLimit)
            guard let self, number == saveNumber else { return }
            close()
        }
    }

    private func close() {
        guard closesWhenEnded else { return }
        closesWhenEnded = false
        onClose?()
    }

    /// Shows the last saved file in Finder.
    func showLastSaved() {
        guard let lastSaved else { return }
        onShowInFinder?(lastSaved.url)
    }

    /// Lets go of the last saved file if it has been moved or deleted. Looks for it off the
    /// main thread, since the disk may be slow to answer, and once at a time, so a disk that
    /// has stopped answering holds one thread and no more.
    func checkLastSaved() async {
        guard let file = lastSaved, !isLooking else { return }
        isLooking = true
        let isInPlace = await Task.detached { [look = exporting.isInPlace] in look(file) }.value
        isLooking = false
        // Another save may have ended in the meantime.
        if !isInPlace, lastSaved == file { lastSaved = nil }
    }

    /// An edit makes the last line about saving out of date. One with Show in Finder stays
    /// until the next save: pressing that button may be what applies a value being typed,
    /// and the button must not go from under the press.
    func clearStatus() {
        guard !isSaving, status?.showsInFinder != true else { return }
        status = nil
    }

    private func progressed(_ progress: ExportProgress, save number: Int, file: String) {
        guard number == saveNumber, isSaving, state != .finishing(file: file) else { return }
        state =
            progress.framesDone >= progress.frameCount
            ? .finishing(file: file) : .saving(file: file, fraction: progress.fraction)
    }

    private func ended(_ number: Int, status: EditorStatus) {
        guard number == saveNumber else { return }
        task = nil
        state = .idle
        self.status = status
        // A save that ends while the question is up has nothing left to stop, so the close
        // or quit that was asked for goes ahead.
        if isAskingToClose {
            isAskingToClose = false
            closesWhenEnded = true
        }
        close()
    }

    /// The recording's name in lower case with hyphens: `Signup bug` saves as `signup-bug`.
    /// Letters and digits are kept; every run of anything else, such as spaces, dots,
    /// slashes, symbols, and control or format characters, becomes one hyphen, with none at
    /// either end. Cut to `maxNameBytes`. A name with no letters or digits saves under
    /// when the recording was made.
    static func fileName(recordingName: String, recordedAt date: Date, calendar: Calendar) -> String {
        var name = ""
        var pendingHyphen = false
        var afterLetter = false
        for scalar in recordingName.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars {
            let kept: Bool
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                kept = true
                afterLetter = true
            case .decimalNumber:
                kept = true
                afterLetter = false
            // An accent stays only on the letter it belongs to.
            case .nonspacingMark, .spacingMark: kept = afterLetter
            default:
                kept = false
                afterLetter = false
            }
            guard kept else {
                pendingHyphen = !name.isEmpty
                continue
            }
            let next = (pendingHyphen ? "-" : "") + String(scalar)
            guard name.utf8.count + next.utf8.count <= maxNameBytes else { break }
            name += next
            pendingHyphen = false
        }
        return name.isEmpty ? fileName(recordedAt: date, calendar: calendar) : name
    }

    /// The longest name, in UTF-8 bytes, leaving room for `-99.mp4` and the exporter's
    /// hidden temporary name inside a file name's limit.
    static let maxNameBytes = 100

    /// `recording-2026-12-19-14-12`, from when the recording was made.
    static func fileName(recordedAt date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        return
            "recording-\(String(format: "%04d", c.year ?? 0))-\(two(c.month))-\(two(c.day))-\(two(c.hour))-\(two(c.minute))"
    }

    /// Bytes as Finder counts them, in thousands: `820 KB`, `9.8 MB`, `14 MB`, `1.2 GB`.
    /// One decimal under 10, none from 10 up.
    nonisolated static func size(_ bytes: Int64) -> String {
        var value = Double(max(bytes, 0)) / 1_000
        for unit in ["KB", "MB", "GB"] {
            let shown = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
            if shown < 1_000 || unit == "GB" {
                let text = shown < 10 && shown != shown.rounded() ? String(format: "%.1f", shown) : "\(Int(shown))"
                return "\(text) \(unit)"
            }
            value /= 1_000
        }
        return ""
    }

    /// The free space a save needs: the estimate and a tenth more, since a busy recording
    /// can come out larger than estimated.
    static func needed(estimate: Int) -> Int64 {
        Int64(estimate) + Int64(estimate) / 10
    }

    /// Whether `free` bytes are enough. A folder whose free space can't be told is tried.
    static func hasRoom(estimate: Int, free: Int64?) -> Bool {
        guard let free else { return true }
        return free >= needed(estimate: estimate)
    }

    /// What the status line says after a save that did not finish.
    static func status(for error: ExportError, folderName: SaveFolderName, needed: Int64) -> EditorStatus {
        switch error {
        case .cancelled: .stopped
        case .diskFull: .diskFull(needed: size(needed))
        case .encodeFailed, .renderFailed, .invalidProject: .encoderFailed
        case .destinationUnavailable, .destinationChanged, .writeFailed, .namesTaken, .invalidFileName:
            .cantWrite(folder: folderName)
        case .unreadableRecording: .recordingUnreadable
        case .stalled: .stalled
        }
    }
}

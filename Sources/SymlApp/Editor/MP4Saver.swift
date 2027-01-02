import Foundation
import Observation
import SymlCore
import SymlExport

/// Save MP4: one press, no dialog. Names the file, checks for room, runs the export and
/// says how it went. The export itself is handed in, so this runs without an encoder in
/// tests.
@MainActor @Observable
final class MP4Saver {
    enum State: Equatable {
        case idle
        /// Frames are being written. `fraction` is the share done, from 0 to 1.
        case saving(file: String, fraction: Double)
        /// The video is complete and the file is being moved into place. This can't be stopped.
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
        /// Renames a saved file. Nil when it is no longer where it was put.
        var rename: @Sendable (Saved, String) throws(FileRename.Failure) -> Saved? = {
            (file, name) throws(FileRename.Failure) in try file.renamed(to: name)
        }
    }

    /// Where a save goes: the folder in Settings, or ~/Movies/Syml when it is not there.
    struct Destination {
        /// The folder in Settings, whether or not it is there now.
        var name: SaveFolderName
        /// ~/Movies/Syml.
        var standard: URL
        /// Looks for the folder. It takes a few seconds at most.
        var find: @MainActor () async -> SaveFolder.Place
    }

    /// What closing the window or quitting while saving asks first, in place of the save row.
    enum CloseQuestion: Equatable {
        /// Stop saving and close?
        case stopSaving
        /// Close before the MP4 is saved? Asked once the save can't be stopped any more, and
        /// goes on without the window.
        case closeBeforeSaved
        /// Quit before the MP4 is saved? Then the file can be lost.
        case quitBeforeSaved

        var text: String {
            switch self {
            case .stopSaving: "Stop saving and close?"
            case .closeBeforeSaved: "Close before the MP4 is saved?"
            case .quitBeforeSaved: "Quit before the MP4 is saved?"
            }
        }

        /// The button that closes, or quits.
        var close: String {
            switch self {
            case .stopSaving: "Stop and close"
            case .closeBeforeSaved: "Close"
            case .quitBeforeSaved: "Quit"
            }
        }

        /// The button that doesn't, which is the default.
        var keep: String {
            switch self {
            case .stopSaving: "Keep saving"
            case .closeBeforeSaved, .quitBeforeSaved: "Keep waiting"
            }
        }
    }

    private(set) var state = State.idle
    /// What the status line says about saving, until the next save or edit clears it.
    private(set) var status: EditorStatus? {
        didSet {
            if status != oldValue, let error = status.flatMap(ReportedError.init) { onError?(error) }
        }
    }
    /// Called with each error that a save ends with.
    @ObservationIgnored var onError: (@MainActor (ReportedError) -> Void)?
    /// The last file saved from this window, for the file chip. Nil once it has been moved
    /// or deleted.
    private(set) var lastSaved: Saved?
    /// The folder the last save went to, or tried to.
    @ObservationIgnored private(set) var folder: URL?
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var isRenaming = false
    /// The project as it was in that file.
    @ObservationIgnored private(set) var savedProject: Project?
    /// Shows a saved file in Finder.
    @ObservationIgnored var onShowInFinder: ((URL) -> Void)?
    /// The question that is up. Stop saving and close? keeps its words when the file starts
    /// to move into place meanwhile.
    private(set) var closeQuestion: CloseQuestion?
    var isAskingToClose: Bool { closeQuestion != nil }
    /// Called once a save that is closed on has ended, saved or not, or takes too long to.
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var closesWhenEnded = false
    /// Closes a window whose save doesn't end.
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// How long Stop and close waits for the save to end before closing anyway, so a disk
    /// that stops answering can't hold up closing, quitting or logging out. The same as
    /// the wait for edits to be written when Syml quits.
    @ObservationIgnored var closeLimit = Duration.seconds(5)
    /// How long the file may take to move into place before the status line says what the
    /// save waits for, and Close stops waiting for it.
    @ObservationIgnored var moveLimit = Duration.seconds(5)
    /// The question that was last answered with yes, also once the window has closed.
    @ObservationIgnored private var closedOn: CloseQuestion?
    /// Where a finished file could not be put, when there is no window left to say so.
    @ObservationIgnored private var lostTo: SaveFolderName?
    /// When the file started to move into place.
    @ObservationIgnored private var moveStart: ContinuousClock.Instant?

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

    /// Stop is offered until the file starts to move into place.
    var canStop: Bool {
        if case .saving = state { true } else { false }
    }

    /// Starts saving `project`. The file is named after `recordingName`, the recording's name
    /// as the header shows it. While that is still being changed, `renamed` waits for it and
    /// says what it came to. Does nothing while a save is running.
    func save(
        _ project: Project, named recordingName: String, once renamed: (@MainActor () async -> String)? = nil,
        to destination: Destination
    ) {
        guard !isSaving else { return }
        saveNumber += 1
        let number = saveNumber
        let name = RecordingName.forMP4(of: recordingName, recordedAt: project.createdAt, calendar: calendar)
        let file = name + ".mp4"
        state = .saving(file: file, fraction: 0)
        status = .saving(file: file, folder: destination.name)
        task = Task {
            var (name, file) = (name, file)
            if let renamed {
                name = RecordingName.forMP4(of: await renamed(), recordedAt: project.createdAt, calendar: calendar)
                file = name + ".mp4"
                state = .saving(file: file, fraction: 0)
                status = .saving(file: file, folder: destination.name)
            }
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
            if let skipped {
                let standard = SaveFolderName(destination.standard)
                status = .saving(file: file, folder: standard)
                ended = await write(project, as: name, to: destination.standard, called: standard)
                ended = (ended ?? .cantWrite(folder: standard)).instead(of: skipped, in: standard)
            }
            // Without a skipped folder it was the standard one all along.
            self.ended(number, status: ended ?? .cantWrite(folder: folder))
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

    /// Stops the save, unless the file is already being moved into place.
    func stop() {
        guard canStop else { return }
        task?.cancel()
    }

    /// Asks before closing or quitting, while a save runs. Returns whether anything is being
    /// saved, so the window knows to stay open.
    func askToClose(quitting: Bool = false) -> Bool {
        guard isSaving else { return false }
        takeBackClose()
        if canStop {
            closeQuestion = .stopSaving
        } else if closeQuestion != .stopSaving {
            closeQuestion = quitting ? .quitBeforeSaved : .closeBeforeSaved
        }
        return true
    }

    /// Keep saving, or Keep waiting: the save row comes back. Once the question has been
    /// answered this changes nothing.
    func keepSaving() {
        guard isAskingToClose else { return }
        takeBackClose()
        closeQuestion = nil
    }

    /// The answer to a question before this one no longer counts: that one may have been about
    /// closing, and this one is about quitting.
    private func takeBackClose() {
        closing?.cancel()
        closesWhenEnded = false
        closedOn = nil
    }

    /// Stop and close, Close or Quit: stops the save, or lets the file finish moving into
    /// place, then calls `onClose` once it has ended. A save that doesn't end closes too: after
    /// `closeLimit` for Stop and close, and `moveLimit` after the move began for the others,
    /// so at once when it is known to be slow. The move goes on without the window.
    func confirmClose() {
        guard let question = closeQuestion else { return }
        closeQuestion = nil
        closesWhenEnded = true
        closedOn = question
        stop()
        let now = ContinuousClock.now
        let deadline = question == .stopSaving ? now + closeLimit : (moveStart ?? now) + moveLimit
        let number = saveNumber
        closing = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled, number == saveNumber else { return }
            close()
        }
    }

    /// For a window that has closed: waits until a file that is being moved into place is
    /// there. Returns the folder if it could not be put there, also if the window closed as
    /// that happened. Returns `nil` when no file was being moved, and after Stop and close,
    /// which asked for no file.
    func finishMove() async -> SaveFolderName? {
        if case .finishing = state { await task?.value }
        return lostTo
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
    /// has stopped answering holds one thread and no more. A file that is being renamed is not
    /// at its old place, which doesn't count: the rename says itself when it is gone.
    func checkLastSaved() async {
        guard let file = lastSaved, !isLooking, !isRenaming else { return }
        isLooking = true
        let isInPlace = await Task.detached { [look = exporting.isInPlace] in look(file) }.value
        isLooking = false
        // Another save may have ended in the meantime.
        if !isInPlace, !isRenaming, lastSaved == file { lastSaved = nil }
    }

    /// What became of the last saved file when its recording was renamed.
    enum RenamedFile: Equatable, Sendable {
        /// There is none, or it has been moved since.
        case none
        case renamed
        /// It could not be renamed.
        case kept
    }

    /// Gives the last saved file the name a save would use now that the recording is called
    /// `recordingName`.
    func renameLastSaved(to recordingName: String, recordedAt date: Date) async -> RenamedFile {
        guard let file = lastSaved else { return .none }
        let name = RecordingName.forMP4(of: recordingName, recordedAt: date, calendar: calendar)
        isRenaming = true
        defer { isRenaming = false }
        do {
            // For as long as it takes: a slow disk may still do it.
            let moved = try await Exporting.askDisk(limit: nil) { [rename = exporting.rename] in
                Result { () throws(FileRename.Failure) in try rename(file, name) }
            }.get()
            if lastSaved == file { lastSaved = moved }
            return moved == nil ? .none : .renamed
        } catch {
            return .kept
        }
    }

    /// An edit makes the last line about saving out of date. One with Show in Finder or Report…
    /// stays until the next save: pressing that button may be what applies a value being typed,
    /// and the button must not go from under the press.
    func clearStatus() {
        guard !isSaving, status?.showsInFinder != true, status?.offersReport != true else { return }
        status = nil
    }

    private func progressed(_ progress: ExportProgress, save number: Int, file: String) {
        guard number == saveNumber, canStop else { return }
        guard progress.isMovingIntoPlace else {
            state = .saving(file: file, fraction: progress.fraction)
            return
        }
        state = .finishing(file: file)
        let start = ContinuousClock.now
        moveStart = start
        Task { [weak self, moveLimit] in
            try? await Task.sleep(until: start + moveLimit, clock: .continuous)
            guard let self, number == saveNumber, state == .finishing(file: file),
                case .saving(_, let folder) = status
            else { return }
            status = .waiting(folder: folder)
        }
    }

    private func ended(_ number: Int, status: EditorStatus) {
        guard number == saveNumber else { return }
        if case .finishing = state, closedOn == .closeBeforeSaved || closedOn == .quitBeforeSaved {
            switch (self.status, status) {
            case (_, .saved), (_, .savedElsewhere): break
            case (.saving(_, let folder), _), (.waiting(let folder), _): lostTo = folder
            default: break
            }
        }
        task = nil
        state = .idle
        self.status = status
        // A save that ends while the question is up has nothing left to stop, so the close
        // or quit that was asked for goes ahead. The window stays if it has to say why there
        // is no file, or that it is in another folder.
        if isAskingToClose {
            closeQuestion = nil
            switch status {
            case .saved, .stopped: closesWhenEnded = true
            default: break
            }
        }
        close()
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

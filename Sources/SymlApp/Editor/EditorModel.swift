import Foundation
import Observation
import SymlCore
import SymlExport

/// A message in the status line under the preview. One shows at a time, but a save has a
/// line of its own while edits can't be kept.
enum EditorStatus: Equatable {
    /// Writing the project failed. Shown with Try again until a write succeeds.
    case editsNotKept(folder: SaveFolderName)
    case saving(file: String, folder: SaveFolderName)
    /// The finished file has been on its way into `folder` for a while.
    case waiting(folder: SaveFolderName)
    case saved(length: String, width: Int, height: Int, size: String)
    /// The folder in Settings was not there, so the file went to `folder`.
    case savedElsewhere(skipped: SaveFolderName, folder: SaveFolderName)
    /// It was not there, and `folder` could not take the file either.
    case notSavedElsewhere(skipped: SaveFolderName, folder: SaveFolderName, Fallback)
    case stopped
    case noSpace(needed: String, free: String)
    case diskFull(needed: String)
    case cantWrite(folder: SaveFolderName)
    case encoderFailed
    case recordingUnreadable
    case stalled
    /// A span is marked on the timeline, and cutting it would leave too little film.
    case tooLittleLeft
    /// The recording is in a folder where its name can't be changed.
    case cantRename
    /// The recording has its new name, but its last MP4 could not be given it.
    case keptMP4Name(file: String)
    /// The recording was cut short, and its missing project has just been made.
    case cutShort(length: String, spoken: String)

    /// Why the other folder could not take the file.
    enum Fallback: Equatable {
        case noSpace(needed: String, free: String)
        case diskFull(needed: String)
        case cantWrite
    }

    /// With every folder in full, as VoiceOver reads it.
    var text: String { sentence(naming: \.full) }

    /// `name` writes a folder, for a sentence that has one.
    func sentence(naming name: (SaveFolderName) -> String) -> String {
        switch self {
        case .editsNotKept(let folder):
            "Could not save your edits to \(name(folder)). They stay in this window until it closes."
        case .saving(let file, let folder): "Saving \(RecordingName.short(file)) to \(name(folder))"
        case .waiting(let folder):
            "Waiting for \(name(folder)) to store the MP4. This can't be stopped, but you can close the window."
        case .saved(let length, let width, let height, let size): "Saved. \(length), \(width) × \(height), \(size)."
        // Only the skipped folder gives way when the line is too long.
        case .savedElsewhere(let skipped, let folder):
            "\(name(skipped)) is not available. Saved to \(folder.full) instead."
        case .notSavedElsewhere(let skipped, let folder, .noSpace(let needed, let free)):
            "\(name(skipped)) is not available. Not enough space in \(folder.full): needs about \(needed), \(free) free."
        case .notSavedElsewhere(let skipped, let folder, .diskFull(let needed)):
            "\(name(skipped)) is not available. Saving to \(folder.full) stopped: the disk is full. Free about \(needed) and try again."
        case .notSavedElsewhere(let skipped, let folder, .cantWrite):
            "\(name(skipped)) is not available. Could not write to \(folder.full). Nothing was saved."
        case .stopped: "Stopped. No file was saved."
        case .noSpace(let needed, let free): "Not enough space to save. Needs about \(needed), \(free) free."
        case .diskFull(let needed): "Save stopped: the disk is full. Free about \(needed) and try again."
        case .cantWrite(let folder): "Could not write to \(name(folder)). Nothing was saved."
        case .encoderFailed: "Save stopped: the video could not be encoded. Try again."
        case .recordingUnreadable: "Save stopped: the recording in this project can't be read."
        // The stuck export keeps the encoder until Syml quits, so a retry alone may stall too.
        case .stalled: "Save stopped: no progress for a minute. Quit and reopen Syml, then try again."
        case .tooLittleLeft: "At least 0.5 s has to stay."
        case .cantRename: "Syml can't rename this recording here. Rename it in Finder instead."
        case .keptMP4Name(let file):
            "The recording is renamed, but its MP4 is still called \(RecordingName.short(file, longest: 24))."
        case .cutShort(let length, _): Self.cutShortText(length)
        }
    }

    /// The same for VoiceOver, with a length in words.
    var spoken: String {
        if case .cutShort(_, let length) = self { Self.cutShortText(length) } else { text }
    }

    private static func cutShortText(_ length: String) -> String {
        "This recording was cut short. Everything up to \(length) is here."
    }

    /// The MP4 is there.
    var isSaved: Bool {
        switch self {
        case .saved, .savedElsewhere: true
        default: false
        }
    }

    /// The line comes with Show in Finder.
    var showsInFinder: Bool {
        switch self {
        case .cantWrite, .notSavedElsewhere(_, _, .cantWrite), .cantRename, .keptMP4Name: true
        default: false
        }
    }

    /// The line comes with Report…: Syml failed, and there is nothing the person can put right.
    var offersReport: Bool {
        switch self {
        case .encoderFailed, .recordingUnreadable, .stalled: true
        default: false
        }
    }

    /// How a save into `folder` ended, when it went there because `skipped` was not available.
    /// The line names both folders where the ending has to do with them.
    func instead(of skipped: SaveFolderName, in folder: SaveFolderName) -> EditorStatus {
        switch self {
        case .saved: .savedElsewhere(skipped: skipped, folder: folder)
        case .noSpace(let needed, let free):
            .notSavedElsewhere(skipped: skipped, folder: folder, .noSpace(needed: needed, free: free))
        case .diskFull(let needed): .notSavedElsewhere(skipped: skipped, folder: folder, .diskFull(needed: needed))
        case .cantWrite: .notSavedElsewhere(skipped: skipped, folder: folder, .cantWrite)
        default: self
        }
    }
}

/// State behind one editor window: the project being edited and what the header and
/// status line show about it.
@MainActor @Observable
final class EditorModel {
    let package: EditorPackage
    /// The project with every edit so far. Undo and redo step through `history`.
    private(set) var project: Project
    /// The recording's movie is gone. The preview says so, and nothing can be edited.
    let isMediaMissing: Bool
    /// The movie is there but can't be opened: not a movie, refused, or unreadable. The
    /// preview says so, and nothing can be edited, as with a missing one.
    private(set) var isMovieUnreadable = false
    /// The preview can't play or draw a movie that isn't unreadable. It says so until Play is
    /// pressed or the film's length changes, and is then given another try. Editing and saving
    /// go on, since a cut can take out what failed.
    private(set) var hasPreviewFailed = false
    /// Counts those failures. A preview that gave up is not used again: the next one is new.
    private(set) var previewFailures = 0
    @ObservationIgnored private var previewRetry: Task<Void, Never>?
    @ObservationIgnored private var hasOpenedMovie = false
    /// The recording has pointer events, so there is a cursor to size and follow. The
    /// project says so until the preview has read them.
    private(set) var hasPointerData: Bool
    /// The recording has clicks to zoom in on. A project that holds zooms made from them does.
    /// For one that holds none it is nil until the preview has read them, since every zoom may
    /// have been removed.
    private(set) var hasClicks: Bool?
    /// Where the pointer was, once the preview has read it: what zooms that follow it look at.
    @ObservationIgnored private var pointer: PointerTrack?
    private(set) var status: EditorStatus?
    /// Counts each change to the trim, the cuts or the splits, by an edit, Undo or Redo. A selection
    /// made on the timeline holds only for the count it was made at. An edit to the look
    /// leaves the count, and so the selection, alone.
    private(set) var timelineChanges = 0
    /// The same for the zooms: one added, changed or removed, or the click zooms turned on or off.
    private(set) var zoomChanges = 0
    /// Called at each of those changes, once the project has it.
    @ObservationIgnored var onZoomsChange: (() -> Void)?
    /// Counts every change to the project, by an edit, Undo or Redo.
    @ObservationIgnored private(set) var edits = 0
    /// Save MP4, and what the status line says about it.
    let saver: MP4Saver
    /// Counts each time the status line has news to read out, including the same
    /// message again after Try again fails.
    private(set) var statusNews = 0
    /// The last news is what a press of Try again came to.
    @ObservationIgnored private(set) var isNewsOfRetry = false
    /// Says that the recording was cut short, in the window that opens on it once it has
    /// been recovered. It gives way to any other line, and is gone once a save starts.
    private(set) var cutShort: EditorStatus?

    /// The preview's playhead and what saving would write. Nil only if the project could
    /// not be planned, which validation rules out.
    let playback: PreviewPlayback?
    /// The recording's own frame rate, once the movie has been read. Until then saving is
    /// planned at the highest rate allowed.
    private(set) var recordingFramesPerSecond = 0.0

    /// The recording's name, which is its package's.
    private(set) var name: String {
        didSet { if name != oldValue { onNameChange?() } }
    }
    /// The window has the name too.
    @ObservationIgnored var onNameChange: (() -> Void)?
    /// What the status line says about the last rename, until the next one, a save, or a rename
    /// in Finder that settles it.
    var renameStatus: EditorStatus? {
        if case .keptMP4Name(let file) = renameFailure, file != saver.lastSaved?.fileName { return nil }
        return renameFailure
    }
    private var renameFailure: EditorStatus? {
        didSet { if let error = renameFailure.flatMap(ReportedError.init) { onError?(error) } }
    }
    /// Called with each error this window shows, from the one it opens with.
    @ObservationIgnored var onError: (@MainActor (ReportedError) -> Void)? {
        didSet {
            saver.onError = onError
            if isMediaMissing { onError?(.movieMissing) }
            if cutShort != nil { onError?(.cutShort) }
        }
    }
    /// What VoiceOver reads about it.
    private(set) var renameNews: RenameNews?
    /// The newest rename, until it has ended.
    @ObservationIgnored private var renaming: Task<RenameEnding, Never>?
    /// Its first part, the recording's own. The MP4 can be on another disk, which may answer
    /// much later.
    @ObservationIgnored private var renamingRecording: Task<RenameEnding, Never>?
    @ObservationIgnored private var renames = 0
    /// How long a save waits for the rename before it, and closing for the MP4's part of one,
    /// so a disk that has stopped answering can't hold them up. The same as for other questions
    /// to the disk.
    @ObservationIgnored var renameLimit = Duration.seconds(3)

    @ObservationIgnored private let autosave: ProjectAutosave
    /// Kept in memory only: closing the window ends it.
    private var history: EditHistory
    /// Tests name the folder; otherwise it is where the package is when saving fails.
    @ObservationIgnored private let folderName: SaveFolderName?
    /// Where Save MP4 writes, asked at each save: the setting can change in between.
    @ObservationIgnored private let savesTo: @MainActor () -> MP4Saver.Destination

    init(
        _ opened: EditorPackage.Opened, autosave: ProjectAutosave? = nil, folderName: SaveFolderName? = nil,
        exporting: MP4Saver.Exporting? = nil,
        savesTo: @escaping @MainActor () -> MP4Saver.Destination = { .standard }, wasCutShort: Bool = false
    ) {
        package = opened.package
        name = opened.package.name
        project = opened.project
        history = EditHistory(project: opened.project)
        playback = (try? ExportPlan(project: opened.project, recordingFramesPerSecond: 0)).map {
            PreviewPlayback(plan: $0, isRateKnown: false)
        }
        isMediaMissing = opened.isMediaMissing
        let length = opened.project.timeline.sourceDuration
        cutShort =
            wasCutShort ? .cutShort(length: Self.savedLength(length), spoken: PreviewPlayback.spoken(length)) : nil
        hasPointerData = opened.project.recording.events != nil
        hasClicks = opened.project.zoom.regions.allSatisfy(\.isAdded) ? nil : true
        self.autosave = autosave ?? ProjectAutosave(write: { [package = opened.package] in try package.write($0) })
        self.folderName = folderName
        saver = MP4Saver(
            exporting: exporting ?? .exporter(package: { [package = opened.package] in package.currentURL }))
        self.savesTo = savesTo
        self.autosave.onFailingChange = { [weak self] failing in self?.savingFailed(failing) }
    }

    /// What a rename came to.
    enum RenameEnding: Equatable {
        /// It has that name already.
        case unchanged
        /// It is called `name` now, which can have a number that wasn't typed.
        case renamed(name: String, savedFile: MP4Saver.RenamedFile)
        /// The recording keeps the name it had.
        case failed
    }

    /// A new one each time, so the same words are read again.
    struct RenameNews: Equatable {
        var number: Int
        var text: String
    }

    /// The MP4 being saved has the recording's name, and the movie is read by its path.
    var canRename: Bool { !saver.isSaving }

    /// Renames the recording to what was typed, and the MP4 saved last with it. An emptied
    /// name goes back to the one from when it was recorded. Not a step for Undo, which is for
    /// the video. Recordings are renamed one at a time, and so are MP4s. A save or a close waits
    /// for them.
    @discardableResult
    func rename(to typed: String) -> Task<RenameEnding, Never> {
        guard canRename else { return Task { .unchanged } }
        let (earlier, earlierFile) = (renamingRecording, renaming)
        renameFailure = nil
        renames += 1
        let number = renames
        let recording = Task { () -> RenameEnding in
            _ = await earlier?.value
            let ending = await renameRecording(to: typed)
            if number == renames { renamingRecording = nil }
            return ending
        }
        renamingRecording = recording
        let task = Task { () -> RenameEnding in
            var ending = await recording.value
            _ = await earlierFile?.value
            if case .renamed(let name, _) = ending {
                let file = await saver.renameLastSaved(to: name, recordedAt: project.createdAt)
                ending = .renamed(name: name, savedFile: file)
            }
            // Another one is waiting: that one says how it ended.
            if number == renames {
                tell(ending, number)
                renaming = nil
            }
            return ending
        }
        renaming = task
        return task
    }

    private func renameRecording(to typed: String) async -> RenameEnding {
        // A name set in Finder can hold what can't be typed here. It stays until it is edited.
        guard typed != name, typed != RecordingName.typed(name) else { return .unchanged }
        let wanted = RecordingName.finished(typed) ?? RecordingName.dated(project.createdAt)
        let old = name
        do {
            // For as long as it takes: a slow disk may still do it, and then the name is the new one.
            name = try await MP4Saver.Exporting.askDisk(limit: nil) { [package] in
                Result { () throws(FileRename.Failure) in try package.rename(to: wanted) }
            }.get()
        } catch {
            return .failed
        }
        return name == old ? .unchanged : .renamed(name: name, savedFile: .none)
    }

    private func tell(_ ending: RenameEnding, _ number: Int) {
        let text: String
        switch ending {
        case .unchanged: return
        case .failed:
            renameFailure = .cantRename
            text = EditorStatus.cantRename.text
        case .renamed(_, .kept):
            let status = EditorStatus.keptMP4Name(file: saver.lastSaved?.fileName ?? "")
            renameFailure = status
            text = status.text
        case .renamed(let name, .renamed): text = "Renamed to \(name), and the saved MP4 too."
        case .renamed(let name, .none): text = "Renamed to \(name)."
        }
        renameNews = RenameNews(number: number, text: text)
    }

    /// Follows a rename made in Finder, for when the window comes forward.
    func checkName() async {
        let number = renames
        let found = await Task.detached { [package] in package.name }.value
        guard renamingRecording == nil, number == renames, found != name else { return }
        name = found
        if renameFailure == .cantRename { renameFailure = nil }
    }

    var canEdit: Bool { !isMediaMissing && !isMovieUnreadable }

    /// The preview could not open the recording's movie. One it had open before is no reason
    /// to stop editing.
    func movieCouldNotBeRead() {
        if hasOpenedMovie {
            previewFailed()
        } else {
            isMovieUnreadable = true
            onError?(.cantPlay)
            playback?.pause()
        }
    }

    /// The preview can't play or draw the movie it opened, or can't draw at all.
    func previewFailed() {
        hasPreviewFailed = true
        previewFailures += 1
        onError?(.cantPlay)
        playback?.pause()
    }

    /// Something is played: a preview that failed is given another try.
    func openPreviewAgain() {
        previewRetry?.cancel()
        previewRetry = nil
        hasPreviewFailed = false
    }

    /// The same once the film's length has stood still for half a second. Each try reads the
    /// movie and the pointer events again, too much for every step of a drag.
    private func openPreviewAgainSoon() {
        previewRetry?.cancel()
        previewRetry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.openPreviewAgain()
        }
    }

    /// The preview has read the recording's pointer events. `isEmpty` when it found none
    /// it can use.
    func pointerDataRead(isEmpty: Bool, hasClicks: Bool, track: PointerTrack? = nil) {
        pointer = track
        hasPointerData = !isEmpty
        if self.hasClicks == nil { self.hasClicks = hasClicks }
    }

    /// The part of the recording that the video shows at a time in it, as the preview draws it.
    func view(atOutput time: MediaTime) -> CameraView {
        guard let source = TimelineMap(project.timeline).sourceTime(atOutput: time) else { return .whole }
        let pointer = pointer ?? PointerTrack(events: [], recording: project.recording)
        return ZoomCamera(project: project, pointer: pointer).view(at: source)
    }

    /// Edits are held while an MP4 saves, so the file matches what was on screen when
    /// Save was pressed.
    var takesEdits: Bool { canEdit && !saver.isSaving }

    var canUndo: Bool { takesEdits && history.canUndo }
    var canRedo: Bool { takesEdits && history.canRedo }

    var canSave: Bool { canEdit && !saver.isSaving }

    /// Playback stops for a save, and stays stopped until it ends. Without the movie
    /// there is nothing to play.
    var canPlay: Bool { canEdit && !saver.isSaving }

    /// Applies a value still being typed in the inspector, so a save or a close has it.
    @ObservationIgnored var applyTyping: (() -> Void)?
    /// The same for the recording's name in the header.
    @ObservationIgnored var applyName: (() -> Void)?

    /// Save MP4: stops playback and saves the project as it is now.
    func saveMP4() {
        guard canSave else { return }
        applyTyping?()
        applyName?()
        playback?.pause()
        cutShort = nil
        renameFailure = nil
        var renamed: (@MainActor () async -> String)?
        if let renaming {
            renamed = { [self] in
                await Self.wait(for: renaming, atMost: renameLimit)
                return name
            }
        }
        saver.save(project, named: name, once: renamed, to: savesTo())
    }

    /// Waits for a rename to end, and no longer once what it holds up is stopped.
    private static func wait(for renaming: Task<RenameEnding, Never>, atMost limit: Duration) async {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        Task {
            _ = await renaming.value
            end.finish()
        }
        let waiting = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
        waiting.cancel()
    }

    /// The last MP4 saved, for the header. An edit marks it as out of date, and undoing
    /// that edit clears the mark: the file is what the window shows again. A split is no
    /// such edit, since the video is the same with it.
    var fileChip: FileChip? {
        saver.lastSaved.map {
            var saved = saver.savedProject
            saved?.timeline.splits = project.timeline.splits
            return FileChip(file: $0, isBeforeLastEdit: saved != project)
        }
    }

    /// Stops a save, unless the file is already being moved into place.
    func stopSaving() {
        saver.stop()
    }

    /// `0:42` for an untouched recording, `0:42 → 0:31` once anything is trimmed or cut.
    var lengthReadout: String {
        let recorded = Self.length(project.timeline.sourceDuration)
        return isUntouched ? recorded : "\(recorded) → \(Self.length(project.timeline.outputDuration))"
    }

    /// What VoiceOver reads for the length: "42 seconds", or "42 seconds, 31 seconds after
    /// edits", since the arrow would be read as "right arrow".
    var lengthAccessibilityLabel: String {
        let recorded = Self.spokenLength(project.timeline.sourceDuration)
        return isUntouched
            ? recorded : "\(recorded), \(Self.spokenLength(project.timeline.outputDuration)) after edits"
    }

    private var isUntouched: Bool {
        let timeline = project.timeline
        return timeline.cuts.isEmpty && timeline.trim == TimeRange(start: .zero, end: timeline.sourceDuration)
    }

    /// Applies an edit as one step for Undo and saves it shortly after. Throws, changing
    /// nothing, if the edit would make the project invalid.
    ///
    /// Pass `mergingWithLast: true` for each change after the first in one gesture, such
    /// as a slider drag, so the whole gesture is undone at once.
    func apply(_ command: EditCommand, mergingWithLast: Bool = false) throws(EditError) {
        guard takesEdits else { return }
        try history.apply(command, mergingWithLast: mergingWithLast)
        projectChanged()
    }

    /// Takes back the last edit, and saves the project as it was before it.
    func undo() {
        guard takesEdits, history.undo() != nil else { return }
        projectChanged()
    }

    /// Applies the last undone edit again.
    func redo() {
        guard takesEdits, history.redo() != nil else { return }
        projectChanged()
    }

    private func projectChanged() {
        guard history.project != project else { return }
        // A trim or a cut moves every later moment of the finished video. The playhead
        // stays on the moment of the recording it shows, also through Undo and Redo, and
        // playing stops: the film has moved under it. A split moves nothing, so the video
        // plays on.
        let timelineChanged = history.project.timeline != project.timeline
        let zoomsChanged = history.project.zoom != project.zoom
        var before = project.timeline
        before.splits = history.project.timeline.splits
        let filmMoved = history.project.timeline != before
        let shown = filmMoved ? playback?.sourceTime : nil
        project = history.project
        edits += 1
        if timelineChanged {
            timelineChanges += 1
            if filmMoved, hasPreviewFailed { openPreviewAgainSoon() }
        }
        if zoomsChanged { zoomChanges += 1 }
        saver.clearStatus()
        autosave.edited(project)
        replan()
        if let shown {
            let film = TimelineFilm(project.timeline)
            playback?.seek(nearest: film.outputTime(at: film.position(ofSource: shown)))
        }
        if zoomsChanged { onZoomsChange?() }
    }

    /// Records the movie's frame rate, read when the preview opens it.
    func setRecordingFramesPerSecond(_ rate: Double) {
        hasOpenedMovie = true
        guard rate != recordingFramesPerSecond else { return }
        recordingFramesPerSecond = rate
        replan()
    }

    private func replan() {
        if let plan = try? ExportPlan(project: project, recordingFramesPerSecond: recordingFramesPerSecond) {
            playback?.update(plan, isRateKnown: recordingFramesPerSecond > 0)
        }
    }

    /// Try again, after the project could not be written.
    func retrySaving() async {
        await autosave.saveNow()
        // Failing again leaves the same message, which still has to be read out.
        if autosave.isFailing {
            isNewsOfRetry = true
            statusNews += 1
        }
    }

    /// Saves anything not yet written, for when the window closes.
    func close() async {
        applyTyping?()
        applyName?()
        await autosave.saveNow()
        _ = await renamingRecording?.value
        if let renaming { await Self.wait(for: renaming, atMost: renameLimit) }
    }

    /// Waits until every pending save has finished.
    func settle() async {
        await autosave.settle()
    }

    private func savingFailed(_ failing: Bool) {
        if failing {
            status = .editsNotKept(folder: folderName ?? EditorPackage.folderName(of: package.currentURL))
            onError?(.editsNotKept)
            isNewsOfRetry = false
            statusNews += 1
        } else if case .editsNotKept = status {
            status = nil
        }
    }

    /// A length as VoiceOver reads it: "42 seconds", "1 minute 5 seconds", "2 minutes".
    static func spokenLength(_ time: MediaTime) -> String {
        let seconds = Int((max(time.seconds, 0)).rounded())
        let (minutes, rest) = (seconds / 60, seconds % 60)
        func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if minutes == 0 { return count(rest, "second") }
        return rest == 0 ? count(minutes, "minute") : "\(count(minutes, "minute")) \(count(rest, "second"))"
    }

    /// How much of a recording that was cut short is there: as the header shows it, and
    /// under a second as the timeline does, never `0:00`.
    static func savedLength(_ time: MediaTime) -> String {
        time.seconds < 1 ? TimelineText.length(time) : length(time)
    }

    /// A length as the header shows it: `0:42`, `12:05`. Rounded to the nearest second.
    static func length(_ time: MediaTime) -> String {
        let seconds = Int((max(time.seconds, 0)).rounded())
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }
}

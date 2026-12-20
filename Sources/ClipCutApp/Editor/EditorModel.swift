import ClipCutCore
import ClipCutExport
import Foundation
import Observation

/// A message in the status line under the preview. One shows at a time.
enum EditorStatus: Equatable {
    /// Writing the project failed. Shown with Try again until a write succeeds.
    case editsNotKept(folder: String)

    var text: String {
        switch self {
        case .editsNotKept(let folder):
            "Could not save your edits to \(folder). They stay in this window until it closes."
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
    /// The movie is there but the preview could not open it: not a movie, refused, or
    /// unreadable. The preview says so, and nothing can be edited, as with a missing one.
    private(set) var isMovieUnreadable = false
    private(set) var status: EditorStatus?
    /// Counts each time the status line has news to read out, including the same
    /// message again after Try again fails.
    private(set) var statusNews = 0

    /// The preview's playhead and what saving would write. Nil only if the project could
    /// not be planned, which validation rules out.
    let playback: PreviewPlayback?
    /// The recording's own frame rate, once the movie has been read. Until then saving is
    /// planned at the highest rate allowed.
    private(set) var recordingFramesPerSecond = 0.0

    @ObservationIgnored private let autosave: ProjectAutosave
    /// Kept in memory only: closing the window ends it.
    private var history: EditHistory
    /// Tests name the folder; otherwise it is where the package is when saving fails.
    @ObservationIgnored private let folderName: String?

    init(_ opened: EditorPackage.Opened, autosave: ProjectAutosave? = nil, folderName: String? = nil) {
        package = opened.package
        project = opened.project
        history = EditHistory(project: opened.project)
        playback = (try? ExportPlan(project: opened.project, recordingFramesPerSecond: 0)).map {
            PreviewPlayback(plan: $0, isRateKnown: false)
        }
        isMediaMissing = opened.isMediaMissing
        self.autosave = autosave ?? ProjectAutosave(write: { [package = opened.package] in try package.write($0) })
        self.folderName = folderName
        self.autosave.onFailingChange = { [weak self] failing in self?.savingFailed(failing) }
    }

    /// The recording's name, read-only in v1.
    var name: String { package.name }

    var canEdit: Bool { !isMediaMissing && !isMovieUnreadable }

    /// The preview could not open the recording's movie.
    func movieCouldNotBeRead() {
        isMovieUnreadable = true
    }

    var canUndo: Bool { canEdit && history.canUndo }
    var canRedo: Bool { canEdit && history.canRedo }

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
        guard canEdit else { return }
        try history.apply(command, mergingWithLast: mergingWithLast)
        projectChanged()
    }

    /// Takes back the last edit, and saves the project as it was before it.
    func undo() {
        guard canEdit, history.undo() != nil else { return }
        projectChanged()
    }

    /// Applies the last undone edit again.
    func redo() {
        guard canEdit, history.redo() != nil else { return }
        projectChanged()
    }

    private func projectChanged() {
        guard history.project != project else { return }
        project = history.project
        autosave.edited(project)
        replan()
    }

    /// Records the movie's frame rate, read when the preview opens it.
    func setRecordingFramesPerSecond(_ rate: Double) {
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
        if autosave.isFailing { statusNews += 1 }
    }

    /// Saves anything not yet written, for when the window closes.
    func close() async {
        await autosave.saveNow()
    }

    /// Waits until every pending save has finished.
    func settle() async {
        await autosave.settle()
    }

    private func savingFailed(_ failing: Bool) {
        if failing {
            status = .editsNotKept(folder: folderName ?? EditorPackage.folderName(of: package.currentURL))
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

    /// A length as the header shows it: `0:42`, `12:05`. Rounded to the nearest second.
    static func length(_ time: MediaTime) -> String {
        let seconds = Int((max(time.seconds, 0)).rounded())
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }
}

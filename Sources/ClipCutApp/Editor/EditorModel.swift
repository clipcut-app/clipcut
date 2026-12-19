import ClipCutCore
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
    private(set) var project: Project
    /// The recording's movie is gone. The preview says so, and nothing can be edited.
    let isMediaMissing: Bool
    private(set) var status: EditorStatus?

    @ObservationIgnored private let autosave: ProjectAutosave
    @ObservationIgnored private let folderName: String

    init(_ opened: EditorPackage.Opened, autosave: ProjectAutosave? = nil, folderName: String? = nil) {
        package = opened.package
        project = opened.project
        isMediaMissing = opened.isMediaMissing
        self.autosave = autosave ?? ProjectAutosave(write: { [package = opened.package] in try package.write($0) })
        self.folderName = folderName ?? EditorPackage.folderName(of: opened.package.url)
        self.autosave.onFailingChange = { [weak self] failing in self?.savingFailed(failing) }
    }

    /// The recording's name, read-only in v1.
    var name: String { package.name }

    var canEdit: Bool { !isMediaMissing }

    /// Undo needs the edit history (#22). Until then there is never anything to undo.
    var canUndo: Bool { false }

    /// `0:42` for an untouched recording, `0:42 → 0:31` once anything is trimmed or cut.
    var lengthReadout: String {
        let timeline = project.timeline
        let recorded = Self.length(timeline.sourceDuration)
        let untouched = timeline.cuts.isEmpty && timeline.trim == TimeRange(start: .zero, end: timeline.sourceDuration)
        return untouched ? recorded : "\(recorded) → \(Self.length(timeline.outputDuration))"
    }

    /// Applies an edit and saves it shortly after. Throws, changing nothing, if the edit
    /// would make the project invalid.
    func apply(_ command: EditCommand) throws(EditError) {
        guard canEdit else { return }
        project = try project.applying(command)
        autosave.edited(project)
    }

    /// Try again, after the project could not be written.
    func retrySaving() async {
        await autosave.saveNow()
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
            status = .editsNotKept(folder: folderName)
        } else if case .editsNotKept = status {
            status = nil
        }
    }

    /// A length as the header shows it: `0:42`, `12:05`. Rounded to the nearest second.
    static func length(_ time: MediaTime) -> String {
        let seconds = Int((max(time.seconds, 0)).rounded())
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }
}

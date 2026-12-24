import AppKit
import ClipCutDesign
import Observation

/// What the Settings window shows and changes.
@MainActor @Observable
final class SettingsModel {
    private(set) var folder: SaveFolderName
    /// A folder other than ~/Movies/ClipCut, so Reset has something to do.
    private(set) var isChosen: Bool
    /// The chosen folder can't be used now. It stays the choice.
    private(set) var isMissing = false
    @ObservationIgnored private let saveFolder: SaveFolder
    @ObservationIgnored private var looks = 0

    init(folder: SaveFolder) {
        saveFolder = folder
        self.folder = folder.name
        isChosen = folder.isChosen
    }

    /// Reads the setting again and looks whether the folder is there.
    func refresh() async {
        looks += 1
        let look = looks
        read()
        let isAvailable = await saveFolder.isAvailable { [weak self] isAvailable in
            guard let self, look == looks else { return }
            show(isAvailable: isAvailable, for: look)
            // It can come before the "no" it replaces.
            looks += 1
        }
        show(isAvailable: isAvailable, for: look)
    }

    private func show(isAvailable: Bool, for look: Int) {
        guard look == looks else { return }
        // It may have been renamed, and followed.
        read()
        isMissing = !isAvailable
    }

    /// Throws when macOS makes no bookmark for the folder. The setting is then as it was.
    func choose(_ picked: URL) async throws {
        try await saveFolder.choose(picked)
        // What was said of the earlier folder isn't said of this one.
        isMissing = false
        await refresh()
    }

    func reset() {
        looks += 1
        saveFolder.reset()
        read()
        isMissing = false
    }

    private func read() {
        folder = saveFolder.name
        isChosen = saveFolder.isChosen
    }

    /// Where recordings go now.
    var folderInUse: URL { isMissing ? saveFolder.standard : saveFolder.url }
    var standard: URL { saveFolder.standard }

    /// What the window says when macOS makes no bookmark for a folder, on one or two lines each.
    func refusal(of picked: URL) -> (message: String, detail: String) {
        let (picked, current) = (SaveFolderName(picked), SaveFolderName(folderInUse))
        let message = FittedSentence({ "Could not switch to \($0(picked))." }, in: 440, style: Typography.bodyStrong)
        let detail = FittedSentence({ "Recordings still go to \($0(current))." }, in: 440, style: Typography.label)
        return (message.text, detail.text)
    }

    var note: Note { Note(missing: isMissing ? folder : nil, standard: SaveFolderName(standard)) }

    /// The line under the folder.
    struct Note: Equatable {
        var missing: SaveFolderName?
        var standard: SaveFolderName

        /// `name` writes the missing folder. The other is never shortened.
        func sentence(naming name: (SaveFolderName) -> String) -> String {
            guard let missing else {
                return "Saved MP4s go here too. Recordings you already have stay where they are."
            }
            return "\(name(missing)) is not available. Recordings go to \(standard.full) until it is back."
        }
    }
}

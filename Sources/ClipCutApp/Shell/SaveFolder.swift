import Foundation

/// Where recordings are saved: the folder the person chose, or ~/Movies/ClipCut. The choice
/// is kept as a bookmark, since the sandbox forgets a folder from an open panel when ClipCut
/// quits.
@MainActor
final class SaveFolder {
    /// Where a recording goes now.
    struct Place: Equatable {
        let url: URL
        /// The chosen folder, where it was last found, when it could not be used and `url` is
        /// the standard one.
        let skipped: URL?
    }

    private struct Choice {
        var bookmark: Data
        /// Where the folder was last found, to name it once it is gone.
        var path: String

        var folder: URL { URL(filePath: path, directoryHint: .isDirectory) }
    }

    static let key = "saveFolder"

    private let standard: URL
    private let defaults: UserDefaults
    private let bookmarks: SaveFolderBookmarks
    /// Folders macOS has let ClipCut into, by path. Kept until it quits: an editor window
    /// goes on saving to its recording after another folder is chosen.
    private var open: [String: URL] = [:]

    init(
        standard: URL = CaptureEngine.moviesFolder, defaults: UserDefaults = .standard,
        bookmarks: SaveFolderBookmarks = .securityScoped
    ) {
        self.standard = standard
        self.defaults = defaults
        self.bookmarks = bookmarks
    }

    /// The folder in the setting, as a sentence writes it, whether or not it is there now.
    var name: String {
        CaptureEngine.displayPath(choice?.folder ?? standard)
    }

    var isChosen: Bool { choice != nil }

    /// Keeps a folder from an open panel. Nothing changes if macOS makes no bookmark for it.
    func choose(_ folder: URL) throws {
        guard folder.standardizedFileURL.path != standard.standardizedFileURL.path else { return reset() }
        choice = Choice(bookmark: try bookmarks.make(folder), path: folder.path)
    }

    /// Back to ~/Movies/ClipCut.
    func reset() {
        choice = nil
    }

    /// The folder for a recording that starts now. One that is gone or can't be written to
    /// stays in the setting, so the next recording tries it again.
    func place() -> Place {
        guard let choice else { return Place(url: standard, skipped: nil) }
        guard let folder = find(choice) else { return Place(url: standard, skipped: choice.folder) }
        return Place(url: folder, skipped: nil)
    }

    private func find(_ choice: Choice) -> URL? {
        guard let (folder, isStale) = try? bookmarks.resolve(choice.bookmark) else { return nil }
        if bookmarks.startAccess(folder) {
            // The new access starts before the old one for the same folder ends.
            let old = open.updateValue(folder, forKey: folder.path)
            if let old { bookmarks.stopAccess(old) }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
            !Self.isInTrash(folder), FileManager.default.isWritableFile(atPath: folder.path)
        else { return nil }
        // The bookmark follows a folder that was renamed or moved.
        if isStale || folder.path != choice.path {
            self.choice = Choice(bookmark: (try? bookmarks.make(folder)) ?? choice.bookmark, path: folder.path)
        }
        return folder
    }

    /// A bookmark also follows a folder into the Trash. Told by name, on this disk
    /// (~/.Trash) and on others (.Trashes).
    static func isInTrash(_ folder: URL) -> Bool {
        folder.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    private var choice: Choice? {
        get {
            guard let saved = defaults.dictionary(forKey: Self.key), let bookmark = saved["bookmark"] as? Data,
                let path = saved["path"] as? String, !path.isEmpty
            else { return nil }
            return Choice(bookmark: bookmark, path: path)
        }
        set {
            guard let newValue else { return defaults.removeObject(forKey: Self.key) }
            defaults.set(["bookmark": newValue.bookmark, "path": newValue.path], forKey: Self.key)
        }
    }
}

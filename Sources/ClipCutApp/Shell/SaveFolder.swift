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

    /// ~/Movies/ClipCut.
    let standard: URL
    private let defaults: UserDefaults
    private let bookmarks: SaveFolderBookmarks
    /// Folders macOS has let ClipCut into, by path. Kept until it quits: an editor window
    /// goes on saving to its recording after another folder is chosen.
    private var open: [String: URL] = [:]
    /// How long a recording waits to hear where the folder is.
    private let patience: Duration
    /// The look for the folder that is still going, which can outlast `patience`.
    private var lookup: (bookmark: Data, task: Task<URL?, Never>)?

    init(
        standard: URL = CaptureEngine.moviesFolder, defaults: UserDefaults = .standard,
        bookmarks: SaveFolderBookmarks = .securityScoped, patience: Duration = .seconds(3)
    ) {
        self.standard = standard
        self.defaults = defaults
        self.bookmarks = bookmarks
        self.patience = patience
    }

    /// The folder in the setting, as a sentence writes it, whether or not it is there now.
    var name: String {
        CaptureEngine.displayPath(choice?.folder ?? standard)
    }

    var isChosen: Bool { choice != nil }

    /// Keeps a folder from an open panel. Nothing changes if macOS makes no bookmark for it.
    func choose(_ picked: URL) throws {
        // A link in the folder's place counts as missing later, so what it leads to is kept.
        let isLink = SaveFolderBookmarks.kind(of: picked) == .typeSymbolicLink
        let folder = isLink ? picked.resolvingSymlinksInPath() : picked
        guard folder.standardizedFileURL.path != standard.standardizedFileURL.path else { return reset() }
        choice = Choice(bookmark: try bookmarks.make(folder), path: folder.path)
    }

    /// Back to ~/Movies/ClipCut.
    func reset() {
        choice = nil
    }

    /// The folder for a recording that starts now. One that is gone, can't be written to or
    /// takes too long to answer stays in the setting, so the next recording tries it again.
    func place() async -> Place {
        guard let choice else { return Place(url: standard, skipped: nil) }
        guard let folder = await find(choice) else { return Place(url: standard, skipped: choice.folder) }
        return Place(url: folder, skipped: nil)
    }

    /// Nil also when `patience` runs out or the recording is called off first.
    private func find(_ choice: Choice) async -> URL? {
        // One that is still going is asked again, so a disk that never answers holds up one
        // thread and not one for each recording.
        let task = lookup.flatMap { $0.bookmark == choice.bookmark ? $0.task : nil } ?? look(for: choice)
        let (answers, answer) = AsyncStream.makeStream(of: URL?.self)
        Task { answer.yield(await task.value) }
        let limit = Task { [patience] in
            try? await Task.sleep(for: patience)
            answer.yield(nil)
        }
        defer { limit.cancel() }
        for await first in answers { return first }
        return nil
    }

    /// Looks on a thread of its own: a disk that is asleep, or a server that is gone, can
    /// hold it for as long as it likes.
    private func look(for choice: Choice) -> Task<URL?, Never> {
        let bookmarks = bookmarks
        let task = Task {
            let found: SaveFolderBookmarks.Found? = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: bookmarks.find(choice.bookmark, lastAt: choice.path))
                }
            }
            if lookup?.bookmark == choice.bookmark { lookup = nil }
            return found.map { keep($0, for: choice) }
        }
        lookup = (choice.bookmark, task)
        return task
    }

    private func keep(_ found: SaveFolderBookmarks.Found, for choice: Choice) -> URL {
        if found.hasAccess {
            // The new access started before the old one for the same folder ends.
            let old = open.updateValue(found.folder, forKey: found.folder.path)
            if let old { bookmarks.stopAccess(old) }
        }
        // Another folder may have been chosen meanwhile.
        if self.choice?.bookmark == choice.bookmark,
            found.bookmark != choice.bookmark || found.folder.path != choice.path
        {
            self.choice = Choice(bookmark: found.bookmark, path: found.folder.path)
        }
        return found.folder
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

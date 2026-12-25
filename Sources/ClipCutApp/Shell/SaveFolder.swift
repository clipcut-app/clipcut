import Foundation
import Synchronization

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

    private struct Choice: Sendable {
        var bookmark: Data
        /// Where the folder was last found, to name it once it is gone.
        var path: String

        var folder: URL { URL(filePath: path, directoryHint: .isDirectory) }
    }

    /// One look for the folder.
    private struct Lookup {
        let bookmark: Data
        let isAnswered: Flag
        let task: Task<URL?, Never>
    }

    /// Set from the thread that looks.
    private final class Flag: Sendable {
        private let flag = Atomic(false)
        var isSet: Bool { flag.load(ordering: .acquiring) }
        func set() { flag.store(true, ordering: .releasing) }
    }

    static let key = "saveFolder"

    /// ~/Movies/ClipCut.
    let standard: URL
    private let defaults: UserDefaults
    private let bookmarks: SaveFolderBookmarks
    /// Folders macOS has let ClipCut into, by path.
    private var open: [String: URL] = [:]
    /// Those that something was to be saved to. They stay open until ClipCut quits: an editor
    /// window goes on saving to its recording after another folder is chosen.
    private var used: Set<String> = []
    /// Returns when a recording has waited long enough to hear where the folder is.
    private let limit: @Sendable () async -> Void
    /// The look for the folder that is still going, which can outlast `limit`.
    private var lookup: Lookup?
    /// Counts choices, so that one that took a while to keep doesn't undo a later one.
    private var choices = 0
    /// The look begun for the next recording.
    private var prepared: Task<URL?, Never>?

    init(
        standard: URL = CaptureEngine.moviesFolder, defaults: UserDefaults = .standard,
        bookmarks: SaveFolderBookmarks = .securityScoped,
        limit: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(3)) }
    ) {
        self.standard = standard
        self.defaults = defaults
        self.bookmarks = bookmarks
        self.limit = limit
    }

    /// The folder in the setting, whether or not it is there now.
    var url: URL { choice?.folder ?? standard }
    var name: SaveFolderName { SaveFolderName(url) }

    var isChosen: Bool { choice != nil }

    /// Keeps a folder from an open panel. Nothing changes if macOS makes no bookmark for it.
    func choose(_ picked: URL) async throws {
        choices += 1
        let number = choices
        let (bookmarks, standard) = (bookmarks, standard)
        // Away from the main thread, as the folder's disk can take its time.
        let made: Choice? = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // A link in the folder's place counts as missing later, so what it leads to
                // is kept.
                let isLink = SaveFolderBookmarks.kind(of: picked) == .typeSymbolicLink
                let folder = isLink ? picked.resolvingSymlinksInPath() : picked
                guard folder.standardizedFileURL.path != standard.standardizedFileURL.path else {
                    return continuation.resume(returning: nil)
                }
                do {
                    continuation.resume(
                        returning: Choice(bookmark: try bookmarks.make(folder), path: folder.path))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // Reset, or another folder, came after this one.
        guard number == choices else { return }
        choice = made
        endUnusedAccess()
    }

    /// Whether the folder in the setting can be used now, as a recording would find it. When
    /// its disk takes too long the answer is no, and `onLateAnswer` hears what the disk says
    /// in the end, if it ever does.
    func isAvailable(onLateAnswer: (@MainActor (Bool) -> Void)? = nil) async -> Bool {
        guard let choice else { return true }
        return await find(choice, onLateAnswer: onLateAnswer) != nil
    }

    /// Back to ~/Movies/ClipCut.
    func reset() {
        choices += 1
        choice = nil
        endUnusedAccess()
    }

    /// Starts looking for the folder, for the next `place()`. The limit counts from here, so
    /// during a countdown the wait is over before there is anything to film.
    func prepare() {
        prepared?.cancel()
        prepared = Task { [weak self] in
            guard let self, let choice else { return nil }
            return await find(choice)
        }
    }

    /// The folder for a recording that starts now. One that is gone, can't be written to or
    /// takes too long to answer stays in the setting, so the next recording tries it again.
    /// With `lookingAgain` what `prepare()` found is left for the recording it is for: that
    /// look can be as old as the toolbar.
    func place(lookingAgain: Bool = false) async -> Place {
        let prepared = lookingAgain ? nil : prepared
        if !lookingAgain { self.prepared = nil }
        guard let choice else { return Place(url: standard, skipped: nil) }
        var found =
            if let prepared {
                await withTaskCancellationHandler {
                    await prepared.value
                } onCancel: {
                    prepared.cancel()
                }
            } else {
                await find(choice)
            }
        // The disk may have answered since the look at Record ran out of time.
        if found == nil, prepared != nil, !isLooking, !Task.isCancelled { found = await find(choice) }
        guard let found else { return Place(url: standard, skipped: choice.folder) }
        used.insert(found.path)
        return Place(url: found, skipped: nil)
    }

    /// Whether a look for the folder is going and has no answer yet.
    var isLooking: Bool { lookup?.isAnswered.isSet == false }

    /// Nil also when the limit passes or the recording is called off first.
    private func find(_ choice: Choice, onLateAnswer: (@MainActor (Bool) -> Void)? = nil) async -> URL? {
        // One that is still going is asked again, so a disk that never answers holds up one
        // thread and not one for each recording.
        let lookup = self.lookup.flatMap { $0.bookmark == choice.bookmark ? $0 : nil } ?? look(for: choice)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        Task {
            _ = await lookup.task.value
            answer.yield()
        }
        let waiting = Task { [limit] in
            await limit()
            answer.yield()
        }
        defer { waiting.cancel() }
        for await _ in answers { break }
        // Asked of the look itself: on a busy main thread, an answer that came in time can
        // still be waiting for its turn when the limit passes.
        guard lookup.isAnswered.isSet else {
            if let onLateAnswer { Task { onLateAnswer(await lookup.task.value != nil) } }
            return nil
        }
        return await lookup.task.value
    }

    /// Looks on a thread of its own: a disk that is asleep, or a server that is gone, can
    /// hold it for as long as it likes.
    private func look(for choice: Choice) -> Lookup {
        let bookmarks = bookmarks
        let isAnswered = Flag()
        let task = Task {
            let found: SaveFolderBookmarks.Found? = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let found = bookmarks.find(choice.bookmark, lastAt: choice.path)
                    isAnswered.set()
                    continuation.resume(returning: found)
                }
            }
            if self.lookup?.bookmark == choice.bookmark { self.lookup = nil }
            return found.flatMap { keep($0, for: choice) }
        }
        let lookup = Lookup(bookmark: choice.bookmark, isAnswered: isAnswered, task: task)
        self.lookup = lookup
        return lookup
    }

    /// Nil when another folder was chosen meanwhile.
    private func keep(_ found: SaveFolderBookmarks.Found, for choice: Choice) -> URL? {
        guard self.choice?.bookmark == choice.bookmark else {
            if found.hasAccess { bookmarks.stopAccess(found.folder) }
            return nil
        }
        if found.hasAccess {
            // The new access started before the old one for the same folder ends.
            let old = open.updateValue(found.folder, forKey: found.folder.path)
            if let old { bookmarks.stopAccess(old) }
        }
        if found.bookmark != choice.bookmark || found.folder.path != choice.path {
            self.choice = Choice(bookmark: found.bookmark, path: found.folder.path)
        }
        return found.folder
    }

    /// After another folder was chosen: ends access to the earlier one, unless something was
    /// saved to it.
    private func endUnusedAccess() {
        prepared?.cancel()
        prepared = nil
        for (path, folder) in open where !used.contains(path) && path != choice?.path {
            open[path] = nil
            bookmarks.stopAccess(folder)
        }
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

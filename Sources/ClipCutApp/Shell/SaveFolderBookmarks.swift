import Foundation

/// How a chosen folder is kept across launches. Tests replace parts of it. Called away from
/// the main thread, since each of these can wait on the disk.
struct SaveFolderBookmarks: Sendable {
    var make: @Sendable (URL) throws -> Data
    /// The folder a bookmark leads to now, and whether macOS wants the bookmark made again.
    var resolve: @Sendable (Data) throws -> (folder: URL, isStale: Bool)
    var startAccess: @Sendable (URL) -> Bool
    var stopAccess: @Sendable (URL) -> Void

    /// Bookmarks only ClipCut can use. The entitlement for files the person selects covers
    /// them, so they need none of their own.
    static let securityScoped = files(creating: .withSecurityScope, resolving: .withSecurityScope)

    /// Resolving never asks for a password or connects to a server: a recording is starting.
    static func files(
        creating: URL.BookmarkCreationOptions, resolving: URL.BookmarkResolutionOptions
    ) -> Self {
        Self(
            make: { try $0.bookmarkData(options: creating, includingResourceValuesForKeys: nil, relativeTo: nil) },
            resolve: { data in
                var isStale = false
                let folder = try URL(
                    resolvingBookmarkData: data, options: resolving.union([.withoutUI, .withoutMounting]),
                    relativeTo: nil, bookmarkDataIsStale: &isStale)
                return (folder, isStale)
            },
            startAccess: { $0.startAccessingSecurityScopedResource() },
            stopAccess: { $0.stopAccessingSecurityScopedResource() })
    }

    struct Found: Sendable {
        let folder: URL
        /// The one to keep from now on.
        let bookmark: Data
        let hasAccess: Bool
    }

    /// The folder a bookmark leads to, with access to it, if a recording can go there now.
    func find(_ bookmark: Data, lastAt path: String) -> Found? {
        // The top of a network share can resolve to / on macOS 26.1. Access to that would be
        // access to the whole disk.
        guard let (folder, isStale) = try? resolve(bookmark), folder.standardizedFileURL.path != "/" else {
            return nil
        }
        let hasAccess = startAccess(folder)
        guard Self.kind(of: folder) == .typeDirectory, !Self.isInTrash(folder),
            FileManager.default.isWritableFile(atPath: folder.path)
        else {
            if hasAccess { stopAccess(folder) }
            return nil
        }
        // The bookmark follows a folder that was renamed or moved.
        let isSame = !isStale && folder.path == path
        return Found(
            folder: folder, bookmark: isSame ? bookmark : (try? make(folder)) ?? bookmark, hasAccess: hasAccess)
    }

    /// What is at a path itself: a link is a link, wherever it leads.
    static func kind(of url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// A bookmark also follows a folder into the Trash. Told by name, on this disk
    /// (~/.Trash) and on others (.Trashes).
    static func isInTrash(_ folder: URL) -> Bool {
        folder.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

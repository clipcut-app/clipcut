import Foundation

/// How a chosen folder is kept across launches. Tests replace parts of it.
@MainActor
struct SaveFolderBookmarks {
    var make: (URL) throws -> Data
    /// The folder a bookmark leads to now, and whether macOS wants the bookmark made again.
    var resolve: (Data) throws -> (folder: URL, isStale: Bool)
    var startAccess: (URL) -> Bool
    var stopAccess: (URL) -> Void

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
}

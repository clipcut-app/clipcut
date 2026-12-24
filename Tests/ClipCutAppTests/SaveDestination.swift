import ClipCutCore
import Foundation

@testable import ClipCutApp

/// Folders written in full in a test.
extension SaveFolderName: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(full: value) }
}

extension MP4Saver.Destination {
    /// One folder that is always there.
    @MainActor static func folder(_ url: URL, _ name: SaveFolderName) -> Self {
        Self(name: name, standard: url, find: { .init(url: url, skipped: nil) })
    }
}

extension MP4Saver {
    func save(_ project: Project, named name: String, to folder: URL, folderName: SaveFolderName) {
        save(project, named: name, to: .folder(folder, folderName))
    }
}

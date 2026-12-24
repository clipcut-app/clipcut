import ClipCutCore
import ClipCutExport
import Foundation

extension MP4Saver.Destination {
    /// ~/Movies/ClipCut, with no setting.
    @MainActor static var standard: Self {
        let folder = CaptureEngine.moviesFolder
        return Self(name: SaveFolderName(folder), standard: folder, find: { .init(url: folder, skipped: nil) })
    }

    /// Where recordings go too.
    @MainActor init(_ setting: SaveFolder) {
        self.init(name: setting.name, standard: setting.standard, find: { await setting.place(lookingAgain: true) })
    }
}

extension MP4Saver.Exporting {
    /// Saving through the real exporter, reading the movie from the package at `package()`,
    /// asked each time since the package can be moved while its window is open.
    static func exporter(package: @escaping @MainActor () -> URL) -> Self {
        Self(
            estimate: { @MainActor (project: Project) async throws(ExportError) -> Int in
                try await Exporter.plan(project, in: package()).estimatedFileSize
            },
            // Off the main thread: a disk that is asleep or gone can take its time.
            freeSpace: { folder in await Task.detached { FreeSpace.bytes(at: folder) }.value },
            clearLeftovers: { await Exporter.removeLeftovers(in: $0) },
            export: {
                @MainActor
                (project: Project, folder: URL, name: String, progress: @escaping @Sendable (ExportProgress) -> Void)
                    async throws(ExportError) -> MP4Saver.Saved in
                // Keeps App Nap from slowing the save, and its one-minute limit, while
                // ClipCut is in the background.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiated, reason: "Saving an MP4")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                // Made with the first recording, but it may have been deleted since. A chosen
                // folder that has gone is not made again.
                if folder == CaptureEngine.moviesFolder {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                let result = try await Exporter.export(
                    project, in: package(), toFolder: folder, name: name, progress: progress)
                return MP4Saver.Saved(
                    url: result.url, width: result.width, height: result.height, duration: result.duration,
                    bytes: result.bytes)
            })
    }
}

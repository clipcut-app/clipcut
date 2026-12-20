import ClipCutCore
import ClipCutExport
import Foundation

extension MP4Saver.Exporting {
    /// Saving through the real exporter, reading the movie from the package at `package()`,
    /// asked each time since the package can be moved while its window is open.
    static func exporter(package: @escaping @MainActor () -> URL) -> Self {
        Self(
            estimate: { @MainActor (project: Project) async throws(ExportError) -> Int in
                try await Exporter.plan(project, in: package()).estimatedFileSize
            },
            freeSpace: { (folder: URL) -> Int64? in
                let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                return values?.volumeAvailableCapacityForImportantUsage
            },
            export: {
                @MainActor
                (project: Project, folder: URL, name: String, progress: @escaping @Sendable (ExportProgress) -> Void)
                    async throws(ExportError) -> MP4Saver.Saved in
                // Keeps App Nap from slowing the save, and its one-minute limit, while
                // ClipCut is in the background.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiated, reason: "Saving an MP4")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                let result = try await Exporter.export(
                    project, in: package(), toFolder: folder, name: name, progress: progress)
                return MP4Saver.Saved(
                    url: result.url, width: result.width, height: result.height, duration: result.duration,
                    bytes: result.bytes)
            })
    }
}

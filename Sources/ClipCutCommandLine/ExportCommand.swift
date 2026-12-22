import ClipCutCore
import Foundation

#if os(macOS)
    import ClipCutExport
    import ClipCutRender
#endif

extension CommandLineTool {
    /// The video to save and the size it has to fit inside, if one was given.
    struct ExportRequest {
        var project: String
        var out: String
        var size: (width: Int, height: Int)?
    }

    /// Whether a command stops by itself, and leaves nothing half done, when the task it
    /// runs in is cancelled.
    public static func cleansUpWhenCancelled(_ arguments: [String]) -> Bool { arguments.first == "export" }

    mutating func export(_ args: ArraySlice<String>) async throws -> ExitCode {
        let request = try exportRequest(args)
        #if os(macOS)
            let package = url(for: request.project)
            let project = try ProjectFile.load(package: package)
            let file = url(for: request.out)
            // "link/../demo.mp4" is not where a shell would look for it, so say where it is.
            let out = request.out.split(separator: "/").contains("..") ? file.path : request.out
            // Before a frame is drawn, and again by the exporter when the video is complete.
            let taken = ToolError("\(out) already exists")
            guard (try? FileManager.default.attributesOfItem(atPath: file.path)) == nil else { throw taken }
            // A script expects the file it named, so a taken name gets no number.
            var settings = ExportSettings()
            settings.numbersTakenNames = false
            if let size = request.size { (settings.maxWidth, settings.maxHeight) = size }
            // Over ssh there may be no screen to ask. The export goes on without one only if this said so.
            if project.recording.events != nil,
                (try? await CursorBitmap.systemArrow()) == nil
            {
                progress("Warning: the system's arrow can't be read, so the video has no cursor")
                settings.savesWithoutArrow = true
            }
            let tenths = Tenths(report: progress)
            // Keeps the Mac from going to sleep halfway through.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving an MP4")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let result = try await Exporter.export(
                    project, in: package, toFolder: file.deletingLastPathComponent(),
                    name: file.deletingPathExtension().lastPathComponent, settings: settings,
                    progress: { tenths.reached($0.fraction) })
                print("Saved \(out), \(result.width)x\(result.height), \(result.duration)")
            } catch ExportError.namesTaken {
                throw taken
            }
            return .success
        #else
            throw ToolError("export needs macOS")
        #endif
    }

    func exportRequest(_ args: ArraySlice<String>) throws -> ExportRequest {
        var options = try Options(args, flags: ["--out", "--size"])
        let project = try options.positional("project")
        try options.finish()
        guard let out = options.flags["--out"] else { throw UsageError("--out <video.mp4> is required") }
        guard out.hasSuffix(".mp4") else { throw UsageError("--out '\(out)' must end in .mp4") }
        var request = ExportRequest(project: project, out: out)
        if let text = options.flags["--size"] {
            // The smallest size a video can have.
            guard let (width, height) = parseSize(text), width >= 2, height >= 2 else {
                throw UsageError("--size '\(text)' is not a size like 1280x720")
            }
            request.size = (width, height)
        }
        return request
    }
}

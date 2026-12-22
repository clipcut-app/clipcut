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
    public static func cleansUpWhenCancelled(_ arguments: [String]) -> Bool {
        arguments.first == "export" || arguments.first == "render"
    }

    mutating func export(_ args: ArraySlice<String>) async throws -> ExitCode {
        let request = try exportRequest(args)
        #if os(macOS)
            let package = url(for: request.project)
            let project = try ProjectFile.load(package: package)
            // Looked at before a frame is drawn, and again by the exporter when the video is complete.
            let (file, out) = try newFile(at: request.out)
            // A script expects the file it named, so a taken name gets no number.
            var settings = ExportSettings()
            settings.numbersTakenNames = false
            if let size = request.size { (settings.maxWidth, settings.maxHeight) = size }
            settings.savesWithoutArrow = await warnsOfNoArrow(for: project)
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
                throw ToolError("\(out) already exists")
            }
            return .success
        #else
            throw ToolError("export needs macOS")
        #endif
    }

    #if os(macOS)
        /// Over ssh there may be no screen to read the arrow from. The command then goes on
        /// without one.
        func warnsOfNoArrow(for project: Project) async -> Bool {
            guard project.recording.events != nil,
                (try? await CursorBitmap.systemArrow()) == nil
            else { return false }
            progress("Warning: the system's arrow can't be read, so no cursor is drawn")
            return true
        }
    #endif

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

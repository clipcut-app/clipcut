import ClipCutCore
import Foundation

#if os(macOS)
    import ClipCutExport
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
            // The exporter adds a number to a name that is taken. That suits someone who
            // presses Save again, but a script expects the file it named.
            guard (try? FileManager.default.attributesOfItem(atPath: file.path)) == nil else {
                throw ToolError("\(request.out) already exists")
            }
            var settings = ExportSettings()
            if let size = request.size { (settings.maxWidth, settings.maxHeight) = size }
            let tenths = Tenths(report: progress)
            // Keeps the Mac from going to sleep halfway through.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving an MP4")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let result = try await Exporter.export(
                project, in: package, toFolder: file.deletingLastPathComponent(),
                name: file.deletingPathExtension().lastPathComponent, settings: settings,
                progress: { tenths.reached($0.fraction) })
            // Its own name, which has a number if another program took the one asked for.
            let folder = (request.out as NSString).deletingLastPathComponent
            print(
                "Saved \((folder as NSString).appendingPathComponent(result.fileName)), "
                    + "\(result.width)x\(result.height), \(result.duration)")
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

import ClipCutCore
import Foundation

#if os(macOS)
    import ClipCutExport
#endif

extension CommandLineTool {
    /// The picture to save and the moment of the video it shows.
    struct RenderRequest {
        var project: String
        var time: MediaTime
        var out: String
    }

    mutating func render(_ args: ArraySlice<String>) async throws -> ExitCode {
        let request = try renderRequest(args)
        #if os(macOS)
            let package = url(for: request.project)
            let project = try ProjectFile.load(package: package)
            let length = project.timeline.outputDuration
            guard request.time < length else {
                throw ToolError("--at \(request.time) is not in the video, which is \(length) long")
            }
            let (file, out) = try newFile(at: request.out)
            var settings = ExportSettings()
            settings.numbersTakenNames = false
            settings.savesWithoutArrow = await warnsOfNoArrow(for: project)
            do {
                let frame = try await Exporter.saveStill(
                    of: project, in: package, at: request.time, toFolder: file.deletingLastPathComponent(),
                    name: file.deletingPathExtension().lastPathComponent, settings: settings)
                print("Saved \(out), \(frame.width)x\(frame.height)")
            } catch ExportError.namesTaken {
                throw ToolError("\(out) already exists")
            }
            return .success
        #else
            throw ToolError("render needs macOS")
        #endif
    }

    func renderRequest(_ args: ArraySlice<String>) throws -> RenderRequest {
        var options = try Options(args, flags: ["--at", "--out"])
        let project = try options.positional("project")
        try options.finish()
        guard let text = options.flags["--at"] else { throw UsageError("--at <seconds> is required") }
        guard let seconds = Double(text), seconds.isFinite, seconds >= 0, let time = MediaTime(seconds: seconds) else {
            throw UsageError("--at '\(text)' is not a time in seconds")
        }
        guard let out = options.flags["--out"] else { throw UsageError("--out <frame.png> is required") }
        guard out.hasSuffix(".png") else { throw UsageError("--out '\(out)' must end in .png") }
        return RenderRequest(project: project, time: time, out: out)
    }

    /// Where a video or a picture is to be saved, and how to name it to the person. Throws
    /// if anything is there already, a link that leads nowhere included.
    func newFile(at path: String) throws -> (file: URL, name: String) {
        let file = url(for: path)
        // "link/../demo.mp4" is not where a shell would look for it, so say where it is.
        let name = path.split(separator: "/").contains("..") ? file.path : path
        guard (try? FileManager.default.attributesOfItem(atPath: file.path)) == nil else {
            throw ToolError("\(name) already exists")
        }
        return (file, name)
    }
}

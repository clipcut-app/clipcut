import ClipCutCore
import Foundation

/// The `clipcut` command: create, inspect, edit and export projects without the app.
///
/// Saving videos and pictures needs macOS. Everything else also runs where only the project model does.
public struct CommandLineTool {
    public var standardOutput = ""
    public var standardError = ""
    let workingDirectory: URL
    /// Called with each line about how far a long command is, while it runs.
    let progress: @Sendable (String) -> Void

    public init(
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.workingDirectory = workingDirectory
        self.progress = progress
    }

    public enum ExitCode: Int32 {
        case success = 0
        case failure = 1
        case usage = 64
    }

    public static let usage = """
        Usage: clipcut <command> [arguments]

        Commands:
          new <project> --duration <seconds> --size <width>x<height> [--video <path>] [--events <path>]
              Create a project package for an existing recording.
          check <project> [--json]
              Validate a project, check its media exists and validate its events file.
          info <project> [--json]
              Show durations, kept segments, cuts and zooms.
          edit <project> <change> [values]
              Apply one change and save. Times are in seconds. Changes:
                trim <start> <end>            cut <start> <end>          uncut <cut-id>
                background <#RRGGBB>          background <#from> <#to> <angle>
                padding <0-0.284>             corner-radius <0-0.071>    shadow <0-1>
                cursor-scale <0.5-4>          cursor-smoothing <0-1>     cursor-hide-idle on|off
                zoom on|off                   zoom-add <start> <end> <scale> [<x> <y>]
                zoom-remove <zoom-id>
              zoom turns the zooms planned from clicks on or off. Added ones always play.
          export <project> --out <video.mp4> [--size <width>x<height>]
              Save the project as an MP4 that fits inside the size, 1920x1080 without one,
              and is never larger than the recording. Progress goes to standard error.
              Never replaces a file. Needs macOS.
          render <project> --at <seconds> --out <frame.png>
              Save the frame at that time in the exported video as a picture. Never replaces
              a file. Needs macOS.
          events check <file>
              Validate a cursor events file.
          version
              Print the version.

        Exit status: 0 on success, 1 when a project or file is invalid or a
        video or picture can't be saved, 64 on a usage error.
        """

    /// Runs one command. Output is collected in `standardOutput` and `standardError`, and
    /// `progress` is told how far an export is. Cancelling the task stops an export, which
    /// then leaves no file, unless it was complete and only being moved to its name.
    public mutating func run(_ arguments: [String]) async -> ExitCode {
        var args = arguments[...]
        guard let command = args.popFirst() else {
            writeError(Self.usage)
            return .usage
        }
        do {
            switch command {
            case "new": return try new(args)
            case "check": return try check(args)
            case "info": return try info(args)
            case "edit": return try edit(args)
            case "export": return try await export(args)
            case "render": return try await render(args)
            case "events": return try events(args)
            case "version", "--version":
                print("clipcut \(ClipCutVersion.current)")
                return .success
            case "help", "--help", "-h":
                print(Self.usage)
                return .success
            default:
                throw UsageError("unknown command '\(command)'")
            }
        } catch let error as UsageError {
            writeError("clipcut: \(error.message)\nRun 'clipcut help' for usage.")
            return .usage
        } catch {
            writeError("clipcut: \(error)")
            return .failure
        }
    }

    // MARK: Commands

    private mutating func new(_ args: ArraySlice<String>) throws -> ExitCode {
        var options = try Options(args, flags: ["--duration", "--size", "--video", "--events"])
        let path = try options.positional("project")
        try options.finish()
        let package = url(for: path)
        guard !FileManager.default.fileExists(atPath: package.appendingPathComponent(ProjectFile.fileName).path) else {
            throw ToolError("\(path) already has a project")
        }
        guard let durationText = options.flags["--duration"], let seconds = Double(durationText) else {
            throw UsageError("--duration <seconds> is required")
        }
        guard seconds.isFinite, let duration = MediaTime(seconds: seconds) else {
            throw UsageError("--duration '\(durationText)' is out of range")
        }
        guard let size = options.flags["--size"], let (width, height) = parseSize(size) else {
            throw UsageError("--size <width>x<height> is required, for example 3024x1964")
        }
        let recording = Recording(
            video: options.flags["--video"] ?? "media/screen.mov",
            events: options.flags["--events"],
            pixelWidth: width,
            pixelHeight: height
        )
        let project = Project(recording: recording, duration: duration)
        try ProjectFile.save(project, package: package)
        print("Created \(path)")
        return .success
    }

    private mutating func check(_ args: ArraySlice<String>) throws -> ExitCode {
        var options = try Options(args, switches: ["--json"])
        let path = try options.positional("project")
        try options.finish()
        let package = url(for: path)

        var issues: [ProjectIssue] = []
        do {
            let project = try ProjectFile.load(package: package)
            issues += missingFiles(in: project, package: package)
        } catch ProjectFileError.invalid(let found) {
            issues = found
        } catch let error as ProjectFileError {
            issues = [ProjectIssue(ProjectFile.fileName, error.description)]
        } catch {
            issues = [ProjectIssue(ProjectFile.fileName, "could not be read")]
        }

        if options.switches.contains("--json") {
            print(try json(CheckReport(valid: issues.isEmpty, issues: issues)))
        } else if issues.isEmpty {
            print("\(path) is valid")
        } else {
            issues.forEach { print($0.description) }
        }
        return issues.isEmpty ? .success : .failure
    }

    private mutating func info(_ args: ArraySlice<String>) throws -> ExitCode {
        var options = try Options(args, switches: ["--json"])
        let path = try options.positional("project")
        try options.finish()
        let project = try ProjectFile.load(package: url(for: path))
        let report = InfoReport(project)
        if options.switches.contains("--json") {
            print(try json(report))
            return .success
        }
        print(
            "Recording   \(project.recording.pixelWidth)x\(project.recording.pixelHeight), \(project.timeline.sourceDuration)"
        )
        print("Output      \(project.timeline.outputDuration)")
        print("Trim        \(project.timeline.trim)")
        for cut in project.timeline.cuts {
            print("Cut         \(cut.id)  \(cut.range)")
        }
        print("Segments    " + project.timeline.keptSegments.map(\.description).joined(separator: ", "))
        print("Click zooms \(project.zoom.isEnabled ? "on" : "off")")
        let playing = Set(project.playingZooms.map(\.id))
        for region in project.zoom.regions {
            let notes = (region.isAdded ? "  added" : "") + (playing.contains(region.id) ? "" : "  doesn't play")
            print("Zoom region \(region.id)  \(region.range)  \(region.scale)x\(notes)")
        }
        return .success
    }

    private mutating func edit(_ args: ArraySlice<String>) throws -> ExitCode {
        var args = args
        guard let path = args.popFirst() else { throw UsageError("edit needs a project") }
        guard let change = args.popFirst() else { throw UsageError("edit needs a change, such as 'cut 3.2 5'") }
        let command = try EditParser.parse(change, Array(args))
        let package = url(for: path)
        let project = try ProjectFile.load(package: package)
        let edited = try project.applying(command)
        try ProjectFile.save(edited, package: package)
        print("Saved \(path)")
        return .success
    }

    private mutating func events(_ args: ArraySlice<String>) throws -> ExitCode {
        var options = try Options(args)
        guard try options.positional("subcommand") == "check" else { throw UsageError("try 'events check <file>'") }
        let path = try options.positional("file")
        try options.finish()
        let events = try InputEventLog.load(url(for: path))
        print("\(path) has \(events.count) events")
        return .success
    }

    // MARK: Helpers

    mutating func print(_ line: String) {
        standardOutput += Self.escapingControlCharacters(line) + "\n"
    }

    private mutating func writeError(_ message: String) {
        standardError += Self.escapingControlCharacters(message) + "\n"
    }

    /// Text from project files and arguments is shown escaped, so it can never act as a
    /// terminal control sequence. Newlines and tabs pass through.
    static func escapingControlCharacters(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format:
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    func url(for path: String) -> URL {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : workingDirectory.appendingPathComponent(path)
        return url.standardizedFileURL
    }

    func parseSize(_ text: String) -> (Int, Int)? {
        let parts = text.split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return nil }
        return (width, height)
    }

    /// Checks that the media exists and that the events file, if any, is valid.
    private func missingFiles(in project: Project, package: URL) -> [ProjectIssue] {
        var paths = [("recording.video", project.recording.video)]
        if let events = project.recording.events { paths.append(("recording.events", events)) }
        return paths.compactMap { field, relative in
            guard let resolved = try? ProjectFile.resolve(relative, in: package) else {
                return ProjectIssue(field, "points outside the project")
            }
            guard FileManager.default.fileExists(atPath: resolved.path) else {
                return ProjectIssue(field, "\(relative) not found")
            }
            if field == "recording.events" {
                do {
                    _ = try InputEventLog.load(resolved)
                } catch {
                    return ProjectIssue(field, String(describing: error))
                }
            }
            return nil
        }
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

struct CheckReport: Encodable {
    var valid: Bool
    var issues: [ProjectIssue]
}

/// Durations in the JSON output are nanoseconds, like `project.json`.
struct InfoReport: Encodable {
    var sourceDuration: MediaTime
    var outputDuration: MediaTime
    var trim: TimeRange
    var cuts: [Timeline.Cut]
    var keptSegments: [TimeRange]
    var zoom: ZoomSettings

    init(_ project: Project) {
        sourceDuration = project.timeline.sourceDuration
        outputDuration = project.timeline.outputDuration
        trim = project.timeline.trim
        cuts = project.timeline.cuts
        keptSegments = project.timeline.keptSegments
        zoom = project.zoom
    }
}

struct UsageError: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

struct ToolError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

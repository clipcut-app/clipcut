import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCommandLine

@Suite struct CommandLineToolTests {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func run(_ arguments: String...) async -> (CommandLineTool.ExitCode, CommandLineTool) {
        var tool = CommandLineTool(workingDirectory: directory)
        let status = await tool.run(arguments)
        return (status, tool)
    }

    @Test func newCheckEditInfo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await run("new", "demo.clipcut", "--duration", "30", "--size", "3024x1964").0 == .success)

        let (missing, report) = await run("check", "demo.clipcut")
        #expect(missing == .failure)
        #expect(report.standardOutput.contains("recording.video: media/screen.mov not found"))

        let media = directory.appendingPathComponent("demo.clipcut/media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data().write(to: media.appendingPathComponent("screen.mov"))
        #expect(await run("check", "demo.clipcut").0 == .success)

        #expect(await run("edit", "demo.clipcut", "trim", "1", "29").0 == .success)
        #expect(await run("edit", "demo.clipcut", "cut", "5", "7.5").0 == .success)
        #expect(await run("edit", "demo.clipcut", "background", "#101418", "#3A4F5C", "90").0 == .success)

        let (status, info) = await run("info", "demo.clipcut", "--json")
        #expect(status == .success)
        let decoded = try JSONSerialization.jsonObject(with: Data(info.standardOutput.utf8)) as? [String: Any]
        #expect(decoded?["outputDuration"] as? Int == 25_500_000_000)

        let project = try ProjectFile.load(package: directory.appendingPathComponent("demo.clipcut"))
        #expect(project.timeline.cuts.map(\.id) == ["cut-1"])
    }

    @Test func infoSaysWhichZoomsWereAddedAndWhichPlay() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await run("new", "demo.clipcut", "--duration", "10", "--size", "1920x1080")
        for start in ["1", "2"] { _ = await run("edit", "demo.clipcut", "zoom-add", start, "4", "2") }
        let package = directory.appendingPathComponent("demo.clipcut")
        var project = try ProjectFile.load(package: package)
        let range = TimeRange(start: .milliseconds(6_000), end: .milliseconds(8_000))
        project.zoom.regions.append(ZoomRegion(id: "zoom-3", range: range, scale: 2))
        try ProjectFile.save(project, package: package)

        let text = await run("info", "demo.clipcut").1.standardOutput
        let lines = text.split(separator: "\n").filter { $0.localizedStandardContains("zoom") }
        #expect(lines.first == "Click zooms off")
        #expect(
            lines.dropFirst().map { $0.components(separatedBy: "x  ").dropFirst().joined() } == [
                "added  doesn't play", "added", "doesn't play",
            ])
    }

    @Test func invalidEditsLeaveTheProjectUnchanged() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await run("new", "demo.clipcut", "--duration", "10", "--size", "1920x1080")
        let before = try Data(contentsOf: directory.appendingPathComponent("demo.clipcut/project.json"))

        let (status, tool) = await run("edit", "demo.clipcut", "padding", "3")
        #expect(status == .failure)
        #expect(tool.standardError.contains("style.padding"))
        #expect(try Data(contentsOf: directory.appendingPathComponent("demo.clipcut/project.json")) == before)
    }

    @Test func usageErrors() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await run().0 == .usage)
        #expect(await run("record").0 == .usage)
        #expect(await run("new", "demo.clipcut", "--size", "10x10").0 == .usage)
        #expect(await run("check", "a", "b").0 == .usage)
        #expect(await run("check", "a", "--verbose").0 == .usage)
        #expect(await run("edit", "demo.clipcut", "sparkle", "1").0 == .usage)
        #expect(await run("edit", "demo.clipcut", "cut", "one", "2").0 == .usage)
        #expect(await run("edit", "demo.clipcut", "zoom-add", "1", "2", "2", "0.5").0 == .usage)
    }

    @Test func outOfRangeTimesAreUsageErrors() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await run("new", "a.clipcut", "--duration", "nan", "--size", "100x100").0 == .usage)
        #expect(await run("new", "a.clipcut", "--duration", "1e20", "--size", "100x100").0 == .usage)
        #expect(await run("new", "a.clipcut", "--duration", "10", "--size", "100x100").0 == .success)
        #expect(await run("edit", "a.clipcut", "cut", "1e10", "1e11").0 == .usage)
        #expect(await run("edit", "a.clipcut", "trim", "-inf", "2").0 == .usage)
    }

    @Test func outputNeverContainsRawControlCharacters() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("events.jsonl")
        let line = #"{"t":0,"type":"press","button":"\#u{1B}]0;x\#u{07}","x":1,"y":2}"#
        try Data((#"{"format":"clipcut-events","version":1}"# + "\n" + line + "\n").utf8).write(to: file)
        let (status, tool) = await run("events", "check", "events.jsonl", "\u{1B}[2J")
        #expect(status == .usage)
        #expect(!tool.standardError.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 })
        #expect(tool.standardError.contains("\\u{1B}"))

        let (_, decoded) = await run("events", "check", "events.jsonl")
        #expect(!decoded.standardError.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 })
        #expect(CommandLineTool.escapingControlCharacters("a\u{202E}b\n") == "a\\u{202E}b\n")
    }

    @Test func linkedEventsFileIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("real.jsonl")
        try InputEventLog.encode([]).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("link.jsonl"), withDestinationURL: target)
        #expect(await run("events", "check", "link.jsonl").0 == .failure)
        #expect(await run("events", "check", "real.jsonl").0 == .success)
    }

    @Test func versionAndHelp() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await run("version").1.standardOutput == "clipcut \(ClipCutVersion.current)\n")
        #expect(await run("help").1.standardOutput.hasPrefix("Usage: clipcut"))
    }

    @Test func eventsCheck() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("events.jsonl")
        try InputEventLog.encode([InputEvent(time: .zero, kind: .move(x: 1, y: 2))]).write(to: file)
        let (status, tool) = await run("events", "check", "events.jsonl")
        #expect(status == .success)
        #expect(tool.standardOutput == "events.jsonl has 1 events\n")
    }
}

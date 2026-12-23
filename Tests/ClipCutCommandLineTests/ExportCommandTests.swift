import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCommandLine

#if os(macOS)
    import ClipCutCapture
    import ClipCutTestSupport
#endif

@Suite struct ExportCommandTests {
    func request(_ arguments: String...) throws -> CommandLineTool.ExportRequest {
        try CommandLineTool().exportRequest(arguments[...])
    }

    @Test func readsTheVideoAndItsSize() throws {
        let plain = try request("demo.clipcut", "--out", "clips/demo.mp4")
        #expect(plain.project == "demo.clipcut" && plain.out == "clips/demo.mp4" && plain.size == nil)
        let small = try request("--size", "1280x720", "demo.clipcut", "--out", "demo.mp4")
        #expect(small.size?.width == 1280 && small.size?.height == 720)
    }

    @Test(arguments: [
        ["demo.clipcut"], ["--out", "demo.mp4"], ["demo.clipcut", "--out"], ["demo.clipcut", "--out", "demo.mov"],
        ["demo.clipcut", "--out", "demo"], ["demo.clipcut", "more", "--out", "demo.mp4"],
        ["demo.clipcut", "--out", "demo.mp4", "--size", "1280"],
        ["demo.clipcut", "--out", "demo.mp4", "--size", "0x720"],
        ["demo.clipcut", "--out", "demo.mp4", "--size", "-2x-2"],
        ["demo.clipcut", "--out", "demo.mp4", "--fps", "30"],
    ])
    func anythingElseIsAUsageError(arguments: [String]) async {
        var tool = CommandLineTool()
        #expect(await tool.run(["export"] + arguments) == .usage)
        #expect(tool.standardError.contains("Run 'clipcut help' for usage."))
    }

    @Test func progressIsOneLineForEachTenth() {
        let lines = Mutex<[String]>([])
        let tenths = Tenths { line in lines.withLock { $0.append(line) } }
        for frame in 0...300 { tenths.reached(Double(frame) / 300) }
        tenths.reached(1)
        #expect(lines.withLock { $0 } == (1...10).map { "\($0 * 10)%" })
    }

    #if os(macOS)
        /// Runs `body` with a folder that holds `demo.clipcut`, a recording of `frames` frames.
        func withRecording(frames: Int, _ body: @Sendable (URL) async throws -> Void) async throws {
            try await MovieTurns.shared.withTurn {
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("clipcut-cli-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let source = try SyntheticCaptureSource(
                    .init(width: 320, height: 180, framesPerSecond: 30, frameCount: frames))
                _ = try await Recorder.record(
                    source, to: folder.appendingPathComponent("demo.clipcut"),
                    settings: .init(dropsFramesWhenBusy: false))
                try await body(folder)
            }
        }

        @Test func savesAVideoAndNeverReplacesOne() async throws {
            try await withRecording(frames: 15) { folder in
                let lines = Mutex<[String]>([])
                var tool = CommandLineTool(
                    workingDirectory: folder, progress: { line in lines.withLock { $0.append(line) } })
                let export = ["export", "demo.clipcut", "--out", "small.mp4", "--size", "200x100"]
                #expect(await tool.run(export) == .success, "\(tool.standardError)")
                #expect(tool.standardOutput == "Saved small.mp4, 178x100, 0.500s\n")
                #expect(lines.withLock { $0.last } == "100%")
                let video = folder.appendingPathComponent("small.mp4")
                let saved = try Data(contentsOf: video)
                #expect(saved.count > 1000)

                #expect(await tool.run(export) == .failure)
                #expect(tool.standardError == "clipcut: small.mp4 already exists\n")
                #expect(try Data(contentsOf: video) == saved)
                let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
                #expect(names == ["demo.clipcut", "small.mp4"])
            }
        }

        /// Fills a pipe with empty lines until no more goes in.
        func fill(_ pipe: Pipe) {
            let file = pipe.fileHandleForWriting.fileDescriptor
            let flags = fcntl(file, F_GETFL)
            _ = fcntl(file, F_SETFL, flags | O_NONBLOCK)
            var line = UInt8(ascii: "\n")
            while write(file, &line, 1) == 1 {}
            _ = fcntl(file, F_SETFL, flags)
        }

        /// The tool itself, stopped as Control-C does while the export is under way.
        @Test func anExportThatIsStoppedLeavesNoFile() async throws {
            try await withRecording(frames: 600) { folder in
                let tool = Process()
                tool.executableURL = Bundle(for: InTheTestBundle.self).bundleURL
                    .deletingLastPathComponent().appendingPathComponent("clipcut")
                tool.arguments = ["export", "demo.clipcut", "--out", "demo.mp4"]
                tool.currentDirectoryURL = folder
                // The pipe is full, so the tool waits in its first line about progress.
                let errors = Pipe()
                fill(errors)
                tool.standardError = errors
                let (ended, end) = AsyncStream.makeStream(of: Void.self)
                tool.terminationHandler = { _ in end.finish() }
                try tool.run()
                // The file is there once the encoder has begun.
                let clock = ContinuousClock()
                let latest = clock.now + .seconds(60)
                func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }
                while try files().count < 2, tool.isRunning, clock.now < latest {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let underWay = try files()
                #expect(underWay.contains { $0.hasPrefix(".demo.") })
                kill(tool.processIdentifier, SIGINT)
                try await Task.sleep(for: .milliseconds(300))
                let reading = errors.fileHandleForReading
                let output = await withCheckedContinuation { done in
                    DispatchQueue.global().async { done.resume(returning: try? reading.readToEnd()) }
                }
                for await _ in ended {}
                let lines = String(decoding: output ?? Data(), as: UTF8.self).split(separator: "\n")
                #expect(lines.last == "clipcut: the export was stopped")
                // A shell sees that it was interrupted, not that it failed.
                #expect(tool.terminationReason == .uncaughtSignal && tool.terminationStatus == SIGINT)
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["demo.clipcut"])
            }
        }
    #else
        @Test func saysThatItNeedsMacOS() async {
            var tool = CommandLineTool()
            #expect(await tool.run(["export", "demo.clipcut", "--out", "demo.mp4"]) == .failure)
            #expect(tool.standardError == "clipcut: export needs macOS\n")
        }
    #endif
}

#if os(macOS)
    /// Only says which bundle these tests are in.
    private final class InTheTestBundle {}
#endif

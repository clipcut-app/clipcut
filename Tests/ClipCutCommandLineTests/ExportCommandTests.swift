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

        /// Fills a pipe, given its end for writing, with empty lines until no more goes in.
        func fill(_ file: Int32) {
            let flags = fcntl(file, F_GETFL)
            _ = fcntl(file, F_SETFL, flags | O_NONBLOCK)
            var line = UInt8(ascii: "\n")
            while write(file, &line, 1) == 1 {}
            _ = fcntl(file, F_SETFL, flags)
        }

        /// Takes everything out of a full pipe and fills it again. Returns what was in it
        /// besides empty lines.
        func refill(_ pipe: Pipe, _ file: Int32) -> String {
            var bytes = [UInt8](repeating: 0, count: 1 << 17)
            let count = max(0, read(pipe.fileHandleForReading.fileDescriptor, &bytes, bytes.count))
            fill(file)
            let lines = String(decoding: bytes[..<count], as: UTF8.self).split(separator: "\n")
            return lines.map { $0 + "\n" }.joined()
        }

        /// What a program is doing, for the log.
        func sample(_ program: Process) async throws -> String {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: file) }
            let sampler = Process()
            sampler.executableURL = URL(filePath: "/usr/bin/sample")
            sampler.arguments = ["\(program.processIdentifier)", "1", "-file", file.path]
            sampler.standardOutput = FileHandle.nullDevice
            sampler.standardError = FileHandle.nullDevice
            let (ended, end) = AsyncStream.makeStream(of: Void.self)
            sampler.terminationHandler = { _ in end.finish() }
            try sampler.run()
            for await _ in ended {}
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? "it could not be sampled"
            return text.split(separator: "\n").prefix(200).joined(separator: "\n")
        }

        /// The tool itself, stopped as Control-C does while the export is under way. macOS can
        /// write to a program's errors before the export has begun: `OBJC_HELP` has it do so.
        @Test func anExportThatIsStoppedLeavesNoFile() async throws {
            try await withRecording(frames: 600) { folder in
                for systemWrites in [false, true] { try await stopAnExport(in: folder, systemWrites: systemWrites) }
            }
        }

        func stopAnExport(in folder: URL, systemWrites: Bool) async throws {
            let tool = Process()
            tool.executableURL = Bundle(for: InTheTestBundle.self).bundleURL
                .deletingLastPathComponent().appendingPathComponent("clipcut")
            tool.arguments = ["export", "demo.clipcut", "--out", "demo.mp4"]
            tool.currentDirectoryURL = folder
            if systemWrites {
                tool.environment = ProcessInfo.processInfo.environment.merging(["OBJC_HELP": "YES"]) { $1 }
            }
            // The pipe is full, so the tool waits in its first line about progress.
            let errors = Pipe()
            // A descriptor of its own, because starting the tool closes the pipe's.
            let writing = fcntl(errors.fileHandleForWriting.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            fill(writing)
            tool.standardError = errors
            let (ended, end) = AsyncStream.makeStream(of: Void.self)
            tool.terminationHandler = { _ in end.finish() }
            try tool.run()
            // The file is there once the encoder has begun, which takes half a second. A tool
            // that takes longer may be waiting to write something else, so that is let through.
            let clock = ContinuousClock()
            let latest = clock.now + .seconds(60)
            var nextLook = clock.now + .seconds(1)
            var written = ""
            func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }
            while try files().count < 2, tool.isRunning, clock.now < latest {
                try await Task.sleep(for: .milliseconds(20))
                guard clock.now > nextLook else { continue }
                written += refill(errors, writing)
                nextLook = clock.now + .milliseconds(200)
            }
            let isUnderWay = try files().contains { $0.hasPrefix(".demo.") }
            if !isUnderWay, tool.isRunning { print("The export has not begun:\n\(try await sample(tool))") }
            #expect(isUnderWay, "the tool wrote: \(written)")
            // The pipe ends with the tool only if nothing else can write to it.
            close(writing)
            kill(tool.processIdentifier, SIGINT)
            try await Task.sleep(for: .milliseconds(300))
            let reading = errors.fileHandleForReading
            let output = await withCheckedContinuation { done in
                DispatchQueue.global().async { done.resume(returning: try? reading.readToEnd()) }
            }
            for await _ in ended {}
            // Some of it can still be in the pipe when the export begins.
            written += String(decoding: output ?? Data(), as: UTF8.self)
            #expect(written.contains("OBJC_HELP") == systemWrites)
            let lines = written.split(separator: "\n")
            #expect(lines.last == "clipcut: the export was stopped")
            // A shell sees that it was interrupted, not that it failed.
            #expect(tool.terminationReason == .uncaughtSignal && tool.terminationStatus == SIGINT)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["demo.clipcut"])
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

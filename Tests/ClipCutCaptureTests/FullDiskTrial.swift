import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

/// Records onto a small disk until it is full. Prints numbers only.
@Suite(.serialized) struct FullDiskTrial {
    /// `leaveKB` stays free for the movie to fill by itself; 0 has something else fill the
    /// disk to the last block.
    @Test(arguments: ["APFS", "HFS+", "ExFAT"], [(0, 0), (24, 0), (0, 256), (24, 256)])
    func untilFull(_ system: String, _ sizes: (Int, Int)) async throws {
        let (leaveKB, reserveKB) = sizes
        let name = "FULL \(system) leave \(leaveKB) reserve \(reserveKB)"
        say("\(name) begins")
        let base = FileManager.default.temporaryDirectory.appending(path: "full-\(UUID().uuidString)")
        let mount = base.appending(path: "mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = base.appending(path: "disk.dmg")
        #expect(run("/usr/bin/hdiutil", "create", "-size", "64m", "-fs", system, "-volname", "Full", image.path) == 0)
        #expect(run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", mount.path, image.path) == 0)
        say("\(name) mounted, free \(free(mount))")
        defer {
            _ = run("/usr/bin/hdiutil", "detach", "-force", mount.path)
            try? FileManager.default.removeItem(at: base)
        }
        let reserve = mount.appending(path: "reserve")
        if reserveKB > 0 {
            let file = open(reserve.path, O_WRONLY | O_CREAT, 0o600)
            let wrote = write(file, [UInt8](repeating: 7, count: reserveKB * 1024), reserveKB * 1024)
            fsync(file)
            close(file)
            say("\(name) wrote \(wrote)")
        }
        let start = free(mount)
        let package = mount.appending(path: "Full.clipcut")
        let source = try SyntheticCaptureSource(
            .init(
                width: 1280, height: 720, framesPerSecond: 30, frameCount: 1_800,
                pointerEvents: (0..<2000).map {
                    InputEvent(time: .milliseconds(Int64($0) * 20), kind: .move(x: Double($0 % 1200), y: 100))
                }, pacing: .realTime))
        let filling = Thread { [self] in
            Thread.sleep(forTimeInterval: 8)
            let filler = open(mount.appending(path: "filler").path, O_WRONLY | O_CREAT, 0o600)
            let block = [UInt8](repeating: 7, count: 256 * 1024)
            var size = block.count
            while size >= 4096 {
                if free(mount) - size < leaveKB * 1024 || write(filler, block, size) != size { size /= 2 }
                if size == block.count { fsync(filler) }
            }
            fsync(filler)
            close(filler)
            say("\(name) filled, free \(free(mount))")
        }
        filling.start()
        let began = ContinuousClock.now
        let ended = await Limited.run(for: .seconds(50)) { () async -> String in
            do {
                let outcome = try await Recorder.record(
                    source, to: package, settings: .init(dropsFramesWhenBusy: false))
                return "finished whole, \(outcome.writtenFrames) frames"
            } catch {
                return "ended: \(error)"
            }
        }
        say("\(name) after \(ContinuousClock.now - began): \(ended ?? "STILL RECORDING")")
        let movie = package.appending(path: "media/screen.mov")
        let size = (try? FileManager.default.attributesOfItem(atPath: movie.path)[.size] as? NSNumber)?.intValue ?? -1
        say("\(name) free \(start) then \(free(mount)), movie \(size)")
        for attempt in 1...2 {
            do {
                let project = try await RecordingRecovery.recover(package)
                say(
                    "\(name) try \(attempt) recovered \(project.timeline.sourceDuration.seconds) s events \(project.recording.events ?? "none")"
                )
                break
            } catch {
                say("\(name) try \(attempt): \(error), free \(free(mount))")
            }
            unlink(reserve.path)
            sync()
            say("\(name) without the reserve: free \(free(mount))")
        }
    }

    private func say(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

    private func free(_ url: URL) -> Int {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return -1 }
        return Int(info.f_bavail) * Int(info.f_bsize)
    }

    private func run(_ tool: String, _ arguments: String...) -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

/// Records onto a small disk until it is full. Prints numbers only.
@Suite(.serialized) struct FullDiskTrial {
    @Test(arguments: ["APFS", "HFS+", "ExFAT"], [0, 256]) func untilFull(_ system: String, _ reserveKB: Int) async throws {
        say("FULL \(system) \(reserveKB) begins")
        let base = FileManager.default.temporaryDirectory.appending(path: "full-\(UUID().uuidString)")
        let mount = base.appending(path: "mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = base.appending(path: "disk.dmg")
        #expect(run("/usr/bin/hdiutil", "create", "-size", "64m", "-fs", system, "-volname", "Full", image.path) == 0)
        #expect(run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", mount.path, image.path) == 0)
        say("FULL \(system) \(reserveKB) mounted, free \(free(mount))")
        defer {
            _ = run("/usr/bin/hdiutil", "detach", "-force", mount.path)
            try? FileManager.default.removeItem(at: base)
        }
        // Leave about 5 MB.
        let filler = open(mount.appending(path: "filler").path, O_WRONLY | O_CREAT, 0o600)
        let block = [UInt8](repeating: 7, count: 256 * 1024)
        while free(mount) > 5_000_000, write(filler, block, block.count) == block.count { fsync(filler) }
        close(filler)
        let reserve = mount.appending(path: "reserve")
        if reserveKB > 0 {
            let file = open(reserve.path, O_WRONLY | O_CREAT, 0o600)
            let wrote = write(file, block, reserveKB * 1024)
            fsync(file)
            close(file)
            say("FULL \(system) reserve \(wrote)")
        }
        let start = free(mount)
        let package = mount.appending(path: "Full.clipcut")
        let source = try SyntheticCaptureSource(
            .init(
                width: 2560, height: 1440, framesPerSecond: 60, frameCount: 20_000,
                pointerEvents: (0..<2000).map {
                    InputEvent(time: .milliseconds(Int64($0) * 20), kind: .move(x: Double($0 % 2000), y: 100))
                }))
        let began = ContinuousClock.now
        let ended = await Limited.run(for: .seconds(75)) { () async -> String in
            do {
                let outcome = try await Recorder.record(
                    source, to: package, settings: .init(dropsFramesWhenBusy: false))
                return "finished whole, \(outcome.writtenFrames) frames"
            } catch {
                return "ended: \(error)"
            }
        }
        say("FULL \(system) \(reserveKB) after \(ContinuousClock.now - began): \(ended ?? "STILL RECORDING")")
        let movie = package.appending(path: "media/screen.mov")
        let size = (try? FileManager.default.attributesOfItem(atPath: movie.path)[.size] as? NSNumber)?.intValue ?? -1
        say("FULL \(system) \(reserveKB) free \(start) then \(free(mount)), movie \(size)")
        for attempt in 1...2 {
            do {
                let project = try await RecordingRecovery.recover(package)
                say(
                    "FULL \(system) \(reserveKB) try \(attempt) recovered \(project.timeline.sourceDuration.seconds) s events \(project.recording.events ?? "none")"
                )
                break
            } catch {
                say("FULL \(system) \(reserveKB) try \(attempt): \(error), free \(free(mount))")
            }
            unlink(reserve.path)
            sync()
            say("FULL \(system) \(reserveKB) without the reserve: free \(free(mount))")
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

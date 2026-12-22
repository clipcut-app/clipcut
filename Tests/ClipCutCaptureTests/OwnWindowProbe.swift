import AppKit
import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// Temporary, for #264: looks for frames that hold one of this process's windows while
/// different things happen beside the recording.
@Suite(.serialized, .enabled(if: RealCapture.environment["CLIPCUT_PROBE_HELPER"] != nil)) struct OwnWindowProbe {
    static let helper = RealCapture.environment["CLIPCUT_PROBE_HELPER"]

    final class Events: Sendable {
        let list = Mutex<[(name: String, at: ContinuousClock.Instant)]>([])
        func mark(_ name: String) { list.withLock { $0.append((name, .now)) } }
        func before(_ time: ContinuousClock.Instant) -> String {
            list.withLock { all in
                all.filter { $0.at <= time }.suffix(3).map { "\($0.name) \(time - $0.at) ago" }.joined(separator: ", ")
            }
        }
    }

    static func launch(_ mode: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper!)
        process.arguments = [mode]
        try process.run()
        return process
    }

    /// One long recording with `action` over and over.
    static func long(
        _ name: String, seconds: Int = 24, _ action: @escaping @Sendable (Events) async throws -> Void
    ) async throws {
        let source = try DisplayCaptureSource(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
        let samples = try await source.start()
        let started = ContinuousClock.now
        let events = Events()
        let watching = Task { try await OwnWindowCaptureTests.markerFrames(in: samples, since: started) }
        var rounds = 0
        while ContinuousClock.now - started < .seconds(seconds) {
            try await action(events)
            rounds += 1
        }
        await source.stop()
        let (frames, marked) = try await watching.value
        print("PROBE \(name): \(rounds) rounds, \(frames) frames, \(marked.count) marked")
        for frame in marked.prefix(12) { print("PROBE   \(frame); after \(events.before(started + frame.read))") }
    }

    /// Many short recordings.
    static func starts(_ name: String, count: Int = 40, beside: @Sendable () async throws -> Void = {}) async throws {
        var (all, bad) = (0, 0)
        for round in 1...count {
            let source = try DisplayCaptureSource(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
            try await beside()
            let samples = try await source.start()
            let started = ContinuousClock.now
            let watching = Task { try await OwnWindowCaptureTests.markerFrames(in: samples, since: started) }
            try await Task.sleep(for: .milliseconds(350))
            await source.stop()
            let (frames, marked) = try await watching.value
            all += frames
            bad += marked.count
            for frame in marked { print("PROBE   \(name) round \(round) of \(frames) frames: \(frame)") }
        }
        print("PROBE \(name): \(count) starts, \(all) frames, \(bad) marked")
    }

    @Test func lookForOwnWindows() async throws {
        print("PROBE allowed \(RealCapture.isAllowed)")
        await KeeperWindow.ensure()
        let display = CGMainDisplayID()
        let marker = await MarkerWindow(on: display)
        try await Task.sleep(for: .milliseconds(500))
        let shown = try await OwnWindowCaptureTests.markerInScreenshot(of: display)
        print("PROBE marker in a screenshot: \(shown)")
        // Changes the picture all the time, so that frames keep coming.
        let animation = try Self.launch("animate")
        defer { animation.terminate() }
        try await Task.sleep(for: .seconds(1))

        try await Self.long("nothing else") { _ in try await Task.sleep(for: .milliseconds(500)) }
        try await Self.long("screenshots") { events in
            events.mark("shot")
            _ = try await OwnWindowCaptureTests.markerInScreenshot(of: display)
            events.mark("shot done")
            try await Task.sleep(for: .milliseconds(200))
        }
        for mode in ["flash", "flash-regular"] {
            try await Self.long("another app, \(mode)") { events in
                events.mark("launch")
                let app = try Self.launch(mode)
                while app.isRunning { try await Task.sleep(for: .milliseconds(20)) }
                events.mark("exit")
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        try await Self.long("own windows open and close") { events in
            events.mark("open")
            let other = await MarkerWindow(on: display)
            try await Task.sleep(for: .milliseconds(150))
            await other.close()
            events.mark("closed")
            try await Task.sleep(for: .milliseconds(150))
        }
        try await Self.long("the same program again", seconds: 30) { events in
            events.mark("launch")
            _ = try await PostedInput.runInItsOwnProcess()
            events.mark("exit")
        }
        try await Self.starts("starts")
        try await Self.starts("starts beside launches") { _ = try Self.launch("flash") }

        await MainActor.run { marker.window.sharingType = .none }
        try await Task.sleep(for: .milliseconds(300))
        let hidden = try await OwnWindowCaptureTests.markerInScreenshot(of: display)
        print("PROBE marker in a screenshot, sharing none: \(hidden)")
        await marker.close()
    }
}

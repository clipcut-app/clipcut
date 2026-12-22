import AppKit
import ClipCutCore
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing

@testable import ClipCutCapture

/// Temporary, for #264: looks for frames that hold one of this process's windows while
/// another copy of the same program has a window of its own.
@Suite(.enabled(if: RealCapture.environment["CLIPCUT_PROBE_HELPER"] != nil), .timeLimit(.minutes(6)))
struct OwnWindowProbe {
    static let holdKey = "CLIPCUT_PROBE_HOLD"

    /// A copy of this program with a gray window, open until it is ended.
    static func copy() async throws -> Process {
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", "holdAWindow"]
        var environment = RealCapture.environment.merging([holdKey: "1"]) { $1 }
        let images = (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
        environment["DYLD_INSERT_LIBRARIES"] = images.first { $0.contains("/libclang_rt.") }
        process.environment = environment
        let log = URL(fileURLWithPath: "/tmp/copy-\(getpid()).log")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
        return process
    }

    /// Waits until the system lists `process`, and says what it lists it as.
    static func wait(for process: Process, _ name: String) async throws {
        let began = ContinuousClock.now
        while ContinuousClock.now - began < .seconds(8) {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if content.applications.contains(where: { $0.processID == process.processIdentifier }) {
                print("PROBE \(name): the copy was listed after \(ContinuousClock.now - began)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        print("PROBE \(name): the copy was never listed, running \(process.isRunning)")
        let log = (try? String(contentsOfFile: "/tmp/copy-\(getpid()).log", encoding: .utf8)) ?? "no log"
        for line in log.split(separator: "\n").suffix(12) { print("PROBE copy | \(line)") }
    }

    static func end(_ process: pid_t) async throws {
        kill(process, SIGKILL)
        for _ in 0..<200 where kill(process, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
    }

    /// `rounds` recordings; `during` runs while each is under way.
    static func record(
        _ name: String, rounds: Int = 4, during: @Sendable () async throws -> Void = {}
    ) async throws {
        var (all, bad) = (0, 0)
        var lines: [String] = []
        for round in 1...rounds {
            let source = try DisplayCaptureSource(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
            let samples = try await source.start()
            let started = ContinuousClock.now
            let watching = Task { try await OwnWindowCaptureTests.markerFrames(in: samples, since: started) }
            try await Task.sleep(for: .milliseconds(600))
            let began = ContinuousClock.now - started
            try await during()
            let ended = ContinuousClock.now - started
            try await Task.sleep(for: .milliseconds(600))
            await source.stop()
            let (frames, marked) = try await watching.value
            all += frames
            bad += marked.count
            if let first = marked.first, let last = marked.last {
                lines.append(
                    "round \(round): \(marked.count) of \(frames), first \(first), last \(last); "
                        + "beside it from \(began) to \(ended)")
            }
        }
        print("PROBE \(name): \(rounds) recordings, \(all) frames, \(bad) marked")
        for line in lines.prefix(8) { print("PROBE   \(line)") }
    }

    @Test(.enabled(if: RealCapture.environment["CLIPCUT_PROBE_HOLD"] == nil)) func lookForOwnWindows() async throws {
        await KeeperWindow.ensure()
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let animation = Process()
        animation.executableURL = URL(fileURLWithPath: RealCapture.environment["CLIPCUT_PROBE_HELPER"]!)
        animation.arguments = ["animate"]
        try animation.run()
        defer { animation.terminate() }
        try await Task.sleep(for: .seconds(1))
        let also = { (match: (@Sendable (SCRunningApplication) -> Bool)?) in
            DisplayCaptureSource.probeAlso.withLock { $0 = match }
        }

        try await Self.record("alone")
        var other = try await Self.copy()
        try await Self.wait(for: other, "copy")
        print("PROBE reading the list")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        for app in content.applications where [getpid(), other.processIdentifier].contains(app.processID) {
            print(
                "PROBE listed \(app.processID == getpid() ? "this" : "copy") '\(app.applicationName)' "
                    + "bundle '\(app.bundleIdentifier)'")
        }
        for app in content.applications where app.processID == animation.processIdentifier {
            print("PROBE listed animation '\(app.applicationName)' bundle '\(app.bundleIdentifier)'")
        }
        let name = content.applications.first { $0.processID == getpid() }!.bundleIdentifier

        try await Self.record("copy open before the start")
        also { $0.bundleIdentifier == name }
        try await Self.record("copy open before the start, both left out")
        also(nil)
        await MainActor.run { marker.window.sharingType = .none }
        try await Self.record("copy open before the start, window not shared")
        await MainActor.run { marker.window.sharingType = .readOnly }
        try await Self.end(other.processIdentifier)

        try await Self.record("copy ended before the start")
        for both in [false, true] {
            if both { also { $0.bundleIdentifier == name } }
            try await Self.record("copy opened and ended while recording, both \(both)") {
                let copy = try await Self.copy()
                try await Self.wait(for: copy, "during")
                try await Task.sleep(for: .milliseconds(500))
                try await Self.end(copy.processIdentifier)
            }
        }
        // The copy is open at the start and ends while recording.
        for both in [false, true] {
            if both { also { $0.bundleIdentifier == name } } else { also(nil) }
            for _ in 0..<3 {
                other = try await Self.copy()
                try await Self.wait(for: other, "ends")
                let ending = other.processIdentifier
                try await Self.record("copy open before the start ends while recording, both \(both)", rounds: 1) {
                    try await Self.end(ending)
                }
            }
        }
        also(nil)
        await marker.close()
    }
}

@Suite struct OwnWindowHolder {
    @Test(.enabled(if: RealCapture.environment["CLIPCUT_PROBE_HOLD"] != nil)) func holdAWindow() async throws {
        await KeeperWindow.ensure()
        try await Task.sleep(for: .seconds(120))
    }
}

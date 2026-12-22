import AppKit
import ClipCutCore
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing

@testable import ClipCutCapture

/// Temporary, for #264: looks for frames that hold one of this process's windows. One
/// scenario a run, named by CLIPCUT_PROBE, since a scenario can leave the system's
/// capture service stuck for the process.
@Suite(.enabled(if: RealCapture.environment["CLIPCUT_PROBE"] != nil), .timeLimit(.minutes(1)))
struct OwnWindowProbe {
    static let began = ContinuousClock.now
    static let name = RealCapture.environment["CLIPCUT_PROBE"] ?? ""

    static func say(_ text: String) {
        let at = String(format: "%.2f", Double((ContinuousClock.now - began) / .milliseconds(1)) / 1000)
        print("PROBE \(name) \(at) \(text)")
    }

    /// A copy of this program with a gray window, open until it is ended.
    static func copy(_ mode: String) throws -> Process {
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", "holdAWindow"]
        var environment = RealCapture.environment
        environment["CLIPCUT_PROBE"] = nil
        environment["CLIPCUT_PROBE_HOLD"] = mode
        let images = (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
        environment["DYLD_INSERT_LIBRARIES"] = images.first { $0.contains("/libclang_rt.") }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    static func record(
        _ label: String, shots: Int = 0, during: @Sendable () async throws -> Void = {}
    ) async throws {
        let source = try DisplayCaptureSource(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
        let samples = try await source.start()
        let started = ContinuousClock.now
        say("\(label): started")
        let watching = Task { try await OwnWindowCaptureTests.markerFrames(in: samples, since: started) }
        try await Task.sleep(for: .milliseconds(400))
        var taken: [String] = []
        for _ in 0..<shots {
            let from = ContinuousClock.now - started
            let shown = try await OwnWindowCaptureTests.markerInScreenshot(of: CGMainDisplayID())
            taken.append("\(shown) from \(from) to \(ContinuousClock.now - started)")
            try await Task.sleep(for: .milliseconds(100))
        }
        try await during()
        try await Task.sleep(for: .milliseconds(400))
        await source.stop()
        let (frames, marked) = try await watching.value
        say("\(label): \(marked.count) marked of \(frames)")
        if let first = marked.first, let last = marked.last { say("  \(label): first \(first), last \(last)") }
        if shots > 0, !marked.isEmpty || taken.contains(where: { $0.hasPrefix("0 ") }) {
            for shot in taken { say("  \(label): screenshot \(shot)") }
        }
    }

    @Test func lookForOwnWindows() async throws {
        await KeeperWindow.ensure()
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let animation = Process()
        animation.executableURL = URL(fileURLWithPath: RealCapture.environment["CLIPCUT_PROBE_HELPER"]!)
        animation.arguments = ["animate"]
        try animation.run()
        defer { animation.terminate() }
        try await Task.sleep(for: .milliseconds(500))
        Self.say("begins")
        let parts = Self.name.split(separator: "-").map(String.init)
        if parts.contains("floating") { await MainActor.run { marker.window.level = .floating } }
        if parts.contains("unshared") { await MainActor.run { marker.window.sharingType = .none } }
        var other: Process?
        for mode in ["window", "list", "record"] where parts.contains("copy\(mode)") {
            other = try Self.copy(mode)
            // Long enough for it to start, and to have used the capture service.
            try await Task.sleep(for: .seconds(4))
            Self.say("copy running \(other!.isRunning)")
        }
        defer { if let other { kill(other.processIdentifier, SIGKILL) } }
        let shots = parts.contains("shots") ? 4 : 0
        for round in 1...8 where ContinuousClock.now - Self.began < .seconds(40) {
            if parts.contains("two") {
                async let one: Void = Self.record("round \(round) a", shots: shots)
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...300)))
                async let two: Void = Self.record("round \(round) b", shots: 0)
                _ = try await (one, two)
            } else if parts.contains("click") {
                try await Self.record("round \(round)", shots: 2) {
                    let began = ContinuousClock.now
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        CGEvent(
                            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 200, y: 344),
                            mouseButton: .left)?.post(tap: .cghidEventTap)
                        try await Task.sleep(for: .milliseconds(60))
                    }
                    for _ in 0..<4 {
                        let shown = try await OwnWindowCaptureTests.markerInScreenshot(of: CGMainDisplayID())
                        Self.say("round \(round): screenshot \(shown), \(ContinuousClock.now - began) after a click")
                        try await Task.sleep(for: .milliseconds(150))
                    }
                }
            } else if parts.contains("posted") {
                let other = await PostedInput.otherWindow()
                try await Self.record("round \(round)") {
                    _ = try await PostedInput.runInItsOwnProcess()
                }
                await other.close()
            } else if parts.contains("later") {
                try await Self.record("round \(round)") {
                    let copy = try Self.copy("window")
                    let process = copy.processIdentifier
                    try await Task.sleep(for: .seconds(2))
                    kill(process, SIGKILL)
                }
            } else {
                try await Self.record("round \(round)", shots: shots)
            }
        }
        Self.say("ends")
        await marker.close()
    }
}

@Suite struct OwnWindowHolder {
    @Test(.enabled(if: RealCapture.environment["CLIPCUT_PROBE_HOLD"] != nil)) func holdAWindow() async throws {
        let mode = RealCapture.environment["CLIPCUT_PROBE_HOLD"]
        let window = await MainActor.run {
            let app = NSApplication.shared
            if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
            let window = NSWindow(
                contentRect: NSRect(x: 60, y: 300, width: 80, height: 80), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .gray
            window.orderFrontRegardless()
            window.display()
            CATransaction.flush()
            return window
        }
        try await Task.sleep(for: .milliseconds(500))
        if mode == "list" { _ = try await OwnWindowCaptureTests.isOwnProcessListed() }
        if mode == "record" {
            let source = try DisplayCaptureSource(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
            let samples = try await source.start()
            _ = try await OwnWindowCaptureTests.markerFrames(in: samples, since: .now)
        }
        try await Task.sleep(for: .seconds(70))
        await window.close()
    }
}

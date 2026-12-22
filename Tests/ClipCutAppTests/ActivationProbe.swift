import AppKit
import Foundation
import Testing

@testable import ClipCutApp

// Temporary: finds out whether an app started from a test can become active on the runner.
@Suite(.serialized) struct ActivationProbeTests {
    static let key = "PROBE_MODE"

    @Test(.enabled(if: EditorInFrontTests.isAskedFor), .timeLimit(.minutes(1)))
    func probeActivation() async throws {
        if ProcessInfo.processInfo.environment[Self.key] != nil { try await ActivationProbe.run() }
        try await Self.child(["PROBE_MODE": "bare"], filter: "probeActivation")
    }

    @Test(.enabled(if: EditorInFrontTests.isAskedFor), .timeLimit(.minutes(1)))
    func probeStopByClick() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "probe-\(UUID().uuidString).json")
        try await Self.child(
            ["PROBE_CLICK": "1", RecordingApp.fileKey: file.path], filter: "editorComesToTheFrontWhenARecordingEnds")
        print("PROBE click seen: \((try? String(contentsOf: file, encoding: .utf8)) ?? "nothing")")
    }

    static func child(_ extra: [String: String], filter: String) async throws {
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", filter]
        process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        let log = FileManager.default.temporaryDirectory.appending(path: "probe-\(UUID().uuidString).log")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
        for _ in 0..<800 where process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        for line in try String(contentsOf: log, encoding: .utf8).split(separator: "\n") where line.contains("app:") {
            print("PROBE \(filter.prefix(8)): \(line)")
        }
        print("PROBE \(filter.prefix(8)): ended \(process.terminationStatus)")
    }
}

@MainActor enum ActivationProbe {
    static func state(_ window: NSWindow?) -> String {
        let front = NSWorkspace.shared.frontmostApplication
        return "active \(NSApp.isActive) key \(window?.isKeyWindow == true) front \(front?.localizedName ?? "none") "
            + "(\(front?.processIdentifier ?? 0), me \(getpid())) policy \(NSApp.activationPolicy().rawValue) "
            + "bundle \(Bundle.main.bundleIdentifier ?? "none")"
    }

    static func note(_ step: String) { FileHandle.standardError.write(Data("app: \(step)\n".utf8)) }

    /// `point` is in AppKit's coordinates.
    static func click(at point: CGPoint) {
        let place = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    final class Pressable: NSView {
        var onPress: () -> Void = {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { onPress() }
    }

    static func run() async throws -> Never {
        NSApplication.shared.setActivationPolicy(.regular)
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.run() } }
        try await Task.sleep(for: .seconds(1))
        note("can post \(CGPreflightPostEventAccess())")
        let window = NSWindow(
            contentRect: NSRect(x: 300, y: 300, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1))
        note("window shown: \(state(window))")
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(for: .seconds(2))
        note("activate(ignoringOtherApps): \(state(window))")
        NSApp.activate()
        try await Task.sleep(for: .seconds(1))
        note("activate(): \(state(window))")
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        try await Task.sleep(for: .seconds(1))
        note("NSRunningApplication: \(state(window))")
        let panel = RecorderToolbarPanel()
        let press = Pressable()
        press.onPress = {
            note("panel pressed")
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        panel.contentView = press
        panel.backgroundColor = .gray
        panel.setFrame(NSRect(x: 100, y: 600, width: 200, height: 92), display: true)
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(500))
        click(at: CGPoint(x: 200, y: 646))
        try await Task.sleep(for: .seconds(2))
        note("activate from a panel press: \(state(window))")
        click(at: CGPoint(x: 450, y: 400))
        try await Task.sleep(for: .seconds(1))
        note("click on the window: \(state(window))")
        exit(0)
    }
}

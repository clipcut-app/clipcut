import AppKit
import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

/// Opening a recording brings ClipCut and its editor to the front. Runs on the macOS CI
/// jobs, as LaunchTests does: it opens real windows and takes the keyboard.
@Suite struct EditorInFrontTests {
    /// An app only becomes active, and its windows key, as it handles events, and running an
    /// app here could end the test process. So this test runs itself again in a process of
    /// its own, which is the app and leaves what it saw in a file.
    @Test(.enabled(if: LaunchTests.isAskedFor), .timeLimit(.minutes(1)))
    func stopBringsTheEditorForwardAndHidesTheToolbar() async throws {
        if let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey] {
            try await RecordingApp.run(savingTo: URL(fileURLWithPath: path))
        }
        let seen = try await RecordingApp.runInItsOwnProcess()
        print("QA editor in front: \(seen)")
        #expect(seen.toolbarAtLaunch)
        #expect(seen.recorded)
        #expect(seen.isActive)
        #expect(seen.editorHasTheKeyboard)
        #expect(!seen.toolbarAfterStop)
        // A click on the Dock icon is for the editor, also when it was hidden with ⌘H;
        // without an editor it brings the toolbar back.
        #expect(!seen.toolbarAfterDockClick)
        #expect(seen.wasHidden)
        #expect(!seen.toolbarAfterDockClickWhileHidden)
        #expect(seen.toolbarAfterDockClickWithoutEditor)
    }
}

/// ClipCut as it launches, but filming a synthetic source with no countdown. It records,
/// stops, and has its Dock icon clicked.
private enum RecordingApp {
    struct Seen: Codable, Sendable {
        var toolbarAtLaunch = false
        var recorded = false
        var isActive = false
        var editorHasTheKeyboard = false
        var toolbarAfterStop = true
        var toolbarAfterDockClick = true
        var wasHidden = false
        var toolbarAfterDockClickWhileHidden = true
        var toolbarAfterDockClickWithoutEditor = false
    }

    /// Names the file, in the process that is the app.
    static let fileKey = "CLIPCUT_EDITOR_IN_FRONT_FILE"

    static func runInItsOwnProcess() async throws -> Seen {
        let file = FileManager.default.temporaryDirectory.appending(path: "editor-in-front-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        // The same test run, with only this test in it.
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", "stopBringsTheEditorForwardAndHidesTheToolbar"]
        process.environment = ProcessInfo.processInfo.environment.merging([fileKey: file.path]) { $1 }
        // Kept out of the log, where its lines would read as this run's own.
        let log = file.appendingPathExtension("log")
        try Data().write(to: log)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
        for _ in 0..<1000 where process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        if !FileManager.default.fileExists(atPath: file.path) {
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").suffix(30)
            Issue.record("the app left nothing: \(lines.map { "| \($0)" }.joined(separator: "\n"))")
        }
        return try JSONDecoder().decode(Seen.self, from: Data(contentsOf: file))
    }

    @MainActor static func run(savingTo file: URL) async throws -> Never {
        let folder = file.deletingPathExtension()
        let engine = CaptureEngine(folder: folder) { _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        let suite = "EditorInFrontTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { exit(1) }
        NSApplication.shared.setActivationPolicy(.regular)
        let app = AppDelegate(engine: engine, defaults: defaults)
        app.toolbarModel.countdownOn = false
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let toolbar = app.toolbar else { exit(1) }

        var seen = Seen()
        seen.toolbarAtLaunch = toolbarIsOnScreen
        toolbar.toggleRecording()
        await handleEvents { app.toolbarModel.phase == .recording }
        try await Task.sleep(for: .milliseconds(300))
        toolbar.toggleRecording()

        await handleEvents { NSApp.isActive && editor?.isKeyWindow == true && !toolbarIsOnScreen }
        seen.recorded = engine.package != nil
        seen.isActive = NSApp.isActive
        seen.editorHasTheKeyboard = editor?.isKeyWindow == true
        seen.toolbarAfterStop = toolbarIsOnScreen

        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        seen.toolbarAfterDockClick = toolbar.isVisible
        NSApp.hide(nil)
        await handleEvents { NSApp.isHidden }
        seen.wasHidden = NSApp.isHidden
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        seen.toolbarAfterDockClickWhileHidden = toolbar.isVisible
        NSApp.unhide(nil)
        await handleEvents { !NSApp.isHidden }

        editor?.close()
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        seen.toolbarAfterDockClickWithoutEditor = toolbar.isVisible
        await app.editors.saveAll()

        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        try JSONEncoder().encode(seen).write(to: file, options: .atomic)
        exit(0)
    }

    @MainActor private static var toolbarIsOnScreen: Bool {
        NSApp.windows.contains { $0 is RecorderToolbarPanel && $0.isVisible }
    }

    @MainActor private static var editor: NSWindow? {
        NSApp.windows.first { $0 is EditorWindow && $0.isVisible }
    }

    /// Handles events as a running app would until `done`, or for eight seconds.
    @MainActor private static func handleEvents(until done: () -> Bool) async {
        for _ in 0..<160 where !done() {
            while let event = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

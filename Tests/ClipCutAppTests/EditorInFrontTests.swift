import AppKit
import Carbon
import ClipCutCapture
import ClipCutCore
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// Opening a recording brings ClipCut and its editor to the front. It opens real windows and
/// takes the keyboard, so it runs only where `CLIPCUT_APP_TESTS` is set: a CI step of its own,
/// after the capture tests, which would film those windows. One at a time: only one app can
/// be in front.
@Suite(.serialized) struct EditorInFrontTests {
    static var isAskedFor: Bool { ProcessInfo.processInfo.environment["CLIPCUT_APP_TESTS"] != nil }

    /// An app only becomes active, and its windows key, while it runs, and running an app
    /// here could end the test process. So this test runs itself again in a process of
    /// its own, which is the app and leaves what it saw in a file.
    @Test(.enabled(if: isAskedFor), .timeLimit(.minutes(1)))
    func editorComesToTheFrontWhenARecordingEnds() async throws {
        if let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey] {
            try await RecordingApp.run(savingTo: URL(fileURLWithPath: path))
        }
        let seen: RecordingApp.Seen = try await RecordingApp.runInItsOwnProcess()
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
        // A recording that stops by itself shows its editor and leaves the keyboard alone.
        #expect(seen.otherAppInFront)
        #expect(seen.editorAfterStoppingByItself)
        #expect(!seen.isActiveAfterStoppingByItself)
    }

    @Test(.enabled(if: isAskedFor), .timeLimit(.minutes(1)))
    func theToolbarWaitsToBeAskedForAtLogin() async throws {
        if let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey] {
            try await RecordingApp.runAtLogin(savingTo: URL(fileURLWithPath: path))
        }
        let seen: RecordingApp.SeenAtLogin = try await RecordingApp.runInItsOwnProcess()
        print("QA opened at login: \(seen)")
        #expect(!seen.toolbarAtLaunch)
        #expect(seen.toolbarOnceAskedFor)
    }

    @Test(.enabled(if: isAskedFor), .timeLimit(.minutes(1)))
    func theFileMenuClosesTheWindowInFront() async throws {
        if let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey] {
            try await MenusApp.run(savingTo: URL(fileURLWithPath: path))
        }
        let seen: MenusApp.Seen = try await RecordingApp.runInItsOwnProcess()
        print("QA File menu: \(seen)")
        #expect(seen.items == ["Close ⌘w", "Close All ⌥⌘w", "Save MP4 ⌘s", "Show MP4 in Finder ⇧⌘r"])
        // Both ask the window first, as its close button does.
        #expect(seen.askedByClose == 1)
        #expect(seen.askedByCloseAll == 1)
        #expect(seen.staysOpenWhenItSaysNo)
    }
}

/// The app's own menus, as SwiftUI builds them, over a window that doesn't agree to close.
private struct MenusApp: App {
    struct Seen: Codable, Sendable {
        var items: [String] = []
        var askedByClose = 0
        var askedByCloseAll = 0
        var staysOpenWhenItSaysNo = false
    }

    @MainActor private final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
        var asked = 0

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            asked += 1
            return false
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            Task { await look() }
        }

        private func look() async {
            let window = NSWindow(
                contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            for _ in 0..<100 where !window.isKeyWindow { try? await Task.sleep(for: .milliseconds(50)) }

            var seen = Seen()
            let file = NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu
            file?.update()
            let items = (file?.items ?? []).filter { !$0.isSeparatorItem }
            seen.items = items.map { "\($0.title) \(Self.keys(of: $0))" }
            func press(_ title: String) -> Int {
                asked = 0
                if let index = file?.indexOfItem(withTitle: title), index >= 0 { file?.performActionForItem(at: index) }
                return asked
            }
            seen.askedByClose = press("Close")
            seen.askedByCloseAll = press("Close All")
            seen.staysOpenWhenItSaysNo = window.isVisible
            guard let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey],
                let data = try? JSONEncoder().encode(seen)
            else { exit(2) }
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            exit(0)
        }

        private static func keys(of item: NSMenuItem) -> String {
            let marks: [(NSEvent.ModifierFlags, String)] = [
                (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
            ]
            return marks.filter { item.keyEquivalentModifierMask.contains($0.0) }.map { $0.1 }.joined()
                + item.keyEquivalent
        }
    }

    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    private let focus = EditorFocus()

    var body: some Scene {
        MenuBarExtra("Menus") { EmptyView() }
            .commands { EditorCommands(focus: focus) }
    }

    @MainActor static func run(savingTo file: URL) async throws -> Never {
        // From the run loop, as `RecordingApp.launch` does.
        RunLoop.main.perform { MainActor.assumeIsolated { MenusApp.main() } }
        try await Task.sleep(for: .seconds(40))
        exit(3)
    }
}

/// ClipCut as it launches, but filming a synthetic source with no countdown. It records,
/// stops, has its Dock icon clicked, and records again until the source ends.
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
        var otherAppInFront = false
        var editorAfterStoppingByItself = false
        var isActiveAfterStoppingByItself = true
    }

    struct SeenAtLogin: Codable, Sendable {
        var toolbarAtLaunch = true
        var toolbarOnceAskedFor = false
    }

    /// Names the file, in the process that is the app.
    static let fileKey = "CLIPCUT_EDITOR_IN_FRONT_FILE"

    static func runInItsOwnProcess<Report: Decodable>(_ test: String = #function) async throws -> Report {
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
        process.arguments = arguments + ["--filter", String(test.prefix { $0 != "(" })]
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
            process.waitUntilExit()
            let how = process.terminationReason == .exit ? "exit status" : "signal"
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").suffix(40)
            Issue.record(
                """
                the app ended with \(how) \(process.terminationStatus) and left nothing:
                \(lines.map { "| \($0)" }.joined(separator: "\n"))
                """)
        }
        return try JSONDecoder().decode(Report.self, from: Data(contentsOf: file))
    }

    @MainActor private final class Takes {
        var count = 0
    }

    /// Says how far the app got, for when it ends early.
    private static func note(_ step: String) {
        FileHandle.standardError.write(Data("app: \(step)\n".utf8))
    }

    @MainActor static func run(savingTo file: URL) async throws -> Never {
        let folder = file.deletingPathExtension()
        let takes = Takes()
        let engine = CaptureEngine(folder: folder) { _ throws(CaptureError) in
            takes.count += 1
            // The first runs until it is stopped, the second ends by itself.
            return try SyntheticCaptureSource(
                .init(
                    width: 320, height: 200, framesPerSecond: 30, frameCount: takes.count == 1 ? nil : 30,
                    pacing: .realTime))
        }
        let suite = "EditorInFrontTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { exit(2) }
        // The sentence before macOS asks about the screen has been seen.
        defaults.set(true, forKey: RecorderToolbarModel.screenAskSeenKey)
        let app = AppDelegate(engine: engine, defaults: defaults)
        app.toolbarModel.countdownOn = false
        launch(app)
        await wait { app.toolbar != nil && toolbarIsOnScreen }
        guard let toolbar = app.toolbar else { exit(4) }
        toolbar.readScreen = { .allowed }

        var seen = Seen()
        seen.toolbarAtLaunch = toolbarIsOnScreen
        note("launched")
        toolbar.toggleRecording()
        await wait { app.toolbarModel.phase == .recording }
        try await Task.sleep(for: .milliseconds(300))
        note("stopping from \(app.toolbarModel.phase)")
        toolbar.toggleRecording()

        await wait { NSApp.isActive && editor?.isKeyWindow == true && !toolbarIsOnScreen }
        seen.recorded = engine.package != nil
        seen.isActive = NSApp.isActive
        seen.editorHasTheKeyboard = editor?.isKeyWindow == true
        seen.toolbarAfterStop = toolbarIsOnScreen
        note("stopped")

        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        seen.toolbarAfterDockClick = toolbar.isVisible
        NSApp.hide(nil)
        await wait { NSApp.isHidden }
        seen.wasHidden = NSApp.isHidden
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        seen.toolbarAfterDockClickWhileHidden = toolbar.isVisible
        NSApp.unhide(nil)
        await wait { !NSApp.isHidden && editor != nil }
        note("hidden and shown")

        editor?.close()
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        seen.toolbarAfterDockClickWithoutEditor = toolbar.isVisible

        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        finder?.activate()
        NSApp.deactivate()
        await wait { !NSApp.isActive }
        seen.otherAppInFront = !NSApp.isActive
        note("recording again")
        toolbar.toggleRecording()
        await wait { editor != nil }
        // Longer than activating takes, had it been asked for.
        try await Task.sleep(for: .milliseconds(500))
        seen.editorAfterStoppingByItself = editor != nil
        seen.isActiveAfterStoppingByItself = NSApp.isActive
        note("stopped by itself")

        await app.editors.saveAll()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        try JSONEncoder().encode(seen).write(to: file, options: .atomic)
        exit(0)
    }

    /// ClipCut as macOS opens it at login, until ⇧⌘1.
    @MainActor static func runAtLogin(savingTo file: URL) async throws -> Never {
        let suite = "EditorInFrontTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { exit(2) }
        let app = AppDelegate(engine: CaptureEngine(folder: file.deletingPathExtension()), defaults: defaults)
        app.launchEvent = { .opening(Int(kAEOpenApplication), reason: Int(keyAELaunchedAsLogInItem)) }
        launch(app)
        await wait { app.toolbar != nil }
        guard app.toolbar != nil else { exit(4) }
        // Longer than the toolbar takes to show.
        try await Task.sleep(for: .milliseconds(500))
        var seen = SeenAtLogin()
        seen.toolbarAtLaunch = toolbarIsOnScreen
        app.toggleToolbar()
        await wait { toolbarIsOnScreen }
        seen.toolbarOnceAskedFor = toolbarIsOnScreen
        defaults.removePersistentDomain(forName: suite)
        try JSONEncoder().encode(seen).write(to: file, options: .atomic)
        exit(0)
    }

    @MainActor private static func launch(_ app: AppDelegate) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.delegate = app
        // Runs from the run loop, not from this function, which the main queue is busy with
        // until it waits: the app's own tasks need that queue.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                NSApp.run()
                note("NSApp.run returned")
                exit(3)
            }
        }
    }

    @MainActor private static var toolbarIsOnScreen: Bool {
        NSApp.windows.contains { $0 is RecorderToolbarPanel && $0.isVisible }
    }

    @MainActor private static var editor: NSWindow? {
        NSApp.windows.first { $0 is EditorWindow && $0.isVisible }
    }

    /// Waits until `done`, or for six seconds.
    @MainActor private static func wait(until done: () -> Bool) async {
        for _ in 0..<120 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

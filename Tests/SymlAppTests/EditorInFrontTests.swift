import AppKit
import Carbon
import Foundation
import SwiftUI
import SymlCapture
import SymlCore
import SymlExport
import Testing

@testable import SymlApp

/// Opening a recording brings Syml and its editor to the front. It opens real windows and
/// takes the keyboard, so it runs only where `SYML_APP_TESTS` is set: a CI step of its own,
/// after the capture tests, which would film those windows. One at a time: only one app can
/// be in front.
@Suite(.serialized) struct EditorInFrontTests {
    static var isAskedFor: Bool { ProcessInfo.processInfo.environment["SYML_APP_TESTS"] != nil }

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
        #expect(seen.stripAfterDockClick, "a strip that was hidden comes back")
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
        // Report a problem closes as a recording starts.
        #expect(seen.reportOpened)
        #expect(!seen.reportAtRecord)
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
        // Rename… has no key.
        #expect(
            seen.items == [
                "Close ⌘w", "Close All ⌥⌘w", "Rename… ", "Save MP4 ⌘s", "Show MP4 in Finder ⇧⌘r",
            ])
        // Both ask the window first, as its close button does.
        #expect(seen.askedByClose == 1)
        #expect(seen.askedByCloseAll == 1)
        #expect(seen.staysOpenWhenItSaysNo)
        // In place of the standard item, which would open an empty help book.
        #expect(seen.helpItems == ["Report a Problem…"])
        // Syml's menu in the menu bar, by what the recorder is doing.
        let idle = "Show Recording Toolbar ⇧⌘1"
        #expect(seen.recorderMenus["Idle"]?.dropLast() == [idle, "Settings… ⌘,", "Report a Problem… "])
        // Without its key here: the app's own menu, in the same menu bar, has ⌘Q already.
        #expect(seen.recorderMenus["Idle"]?.last == "Quit Syml ⌘")
        #expect(seen.recorderMenus["Recording"]?.prefix(2) == ["Stop Recording ⇧⌘2", "Hide Recording Strip ⇧⌘1"])
        #expect(seen.recorderMenus["Strip hidden"]?.prefix(2) == ["Stop Recording ⇧⌘2", "Show Recording Strip ⇧⌘1"])
        #expect(seen.recorderMenus["Recording"]?.contains(idle) == false)
    }

    /// Stop and close quits again from the task in which the save ends, not from a menu.
    @Test(.enabled(if: isAskedFor), .timeLimit(.minutes(1)))
    func quittingDuringASaveEndsTheApp() async throws {
        if let path = ProcessInfo.processInfo.environment[RecordingApp.fileKey] {
            try await RecordingApp.runQuittingDuringASave(savingTo: URL(fileURLWithPath: path))
        }
        let seen: RecordingApp.SeenQuitting = try await RecordingApp.runInItsOwnProcess()
        print("QA quit during a save: \(seen)")
        #expect(seen.hasQuit)
    }
}

/// The app's own menus, as SwiftUI builds them, over a window that doesn't agree to close.
private struct MenusApp: App {
    struct Seen: Codable, Sendable {
        var items: [String] = []
        var helpItems: [String] = []
        var recorderMenus: [String: [String]] = [:]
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
            let help = NSApp.mainMenu?.items.first { $0.title == "Help" }?.submenu
            help?.update()
            seen.helpItems = (help?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
            for title in ["Idle", "Recording", "Strip hidden"] {
                let menu = NSApp.mainMenu?.items.first { $0.title == title }?.submenu
                menu?.update()
                seen.recorderMenus[title] = menu?.items.filter { !$0.isSeparatorItem }.map {
                    "\($0.title) \(Self.keys(of: $0))"
                }
            }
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
            .commands {
                HelpCommands(model: RecorderToolbarModel(), showReport: {})
                EditorCommands(focus: focus)
                CommandMenu("Idle") { menu(.idle) }
                CommandMenu("Recording") { menu(.recording) }
                CommandMenu("Strip hidden") { menu(.recording, stripIsHidden: true) }
            }
    }

    private func menu(_ phase: RecordingFlow.Phase, stripIsHidden: Bool = false) -> RecorderMenu {
        let model = RecorderToolbarModel()
        model.phase = phase
        model.stripIsHidden = stripIsHidden
        return RecorderMenu(
            model: model, showToolbar: {}, toggleStrip: {}, stopRecording: {}, showSettings: {}, showReport: {})
    }

    @MainActor static func run(savingTo file: URL) async throws -> Never {
        // From the run loop, as `RecordingApp.launch` does.
        RunLoop.main.perform { MainActor.assumeIsolated { MenusApp.main() } }
        try await Task.sleep(for: .seconds(40))
        exit(3)
    }
}

/// Syml as it launches, but filming a synthetic source with no countdown. It records,
/// stops, has its Dock icon clicked, and records again until the source ends.
private enum RecordingApp {
    struct Seen: Codable, Sendable {
        var toolbarAtLaunch = false
        var stripAfterDockClick = false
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
        var reportOpened = false
        var reportAtRecord = true
    }

    struct SeenAtLogin: Codable, Sendable {
        var toolbarAtLaunch = true
        var toolbarOnceAskedFor = false
    }

    struct SeenQuitting: Codable, Sendable {
        var hasQuit: Bool

        func write(to file: URL) { try? JSONEncoder().encode(self).write(to: file, options: .atomic) }
    }

    /// Names the file, in the process that is the app.
    static let fileKey = "SYML_EDITOR_IN_FRONT_FILE"

    static func runInItsOwnProcess<Report: Decodable>(_ test: String = #function) async throws -> Report {
        let file = FileManager.default.temporaryDirectory.appending(path: "editor-in-front-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let process = TestRun.process(running: test, environment: [fileKey: file.path])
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
        toolbar.hide()
        await wait { !toolbarIsOnScreen }
        let wasPutAway = !toolbarIsOnScreen
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        seen.stripAfterDockClick = wasPutAway && toolbarIsOnScreen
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
        app.showReport()
        seen.reportOpened = app.report.window?.isVisible == true

        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        finder?.activate()
        NSApp.deactivate()
        await wait { !NSApp.isActive }
        seen.otherAppInFront = !NSApp.isActive
        note("recording again")
        toolbar.toggleRecording()
        seen.reportAtRecord = app.report.window?.isVisible != false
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

    /// Syml as macOS opens it at login, until ⇧⌘1.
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

    /// Syml quits while an MP4 saves, and its question is answered with Stop and close.
    @MainActor static func runQuittingDuringASave(savingTo file: URL) async throws -> Never {
        let folder = file.deletingPathExtension()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let package = folder.appending(path: "Saving.syml", directoryHint: .isDirectory)
        let movie = try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, frameCount: 30))
        _ = try await Recorder.record(movie, to: package, settings: .init(dropsFramesWhenBusy: false))
        // Saves until it is stopped.
        var exporting = MP4SaverTests.FakeExport().make()
        exporting.export = { _, _, _, _ async throws(ExportError) -> MP4Saver.Saved in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            throw .cancelled
        }
        let suite = "EditorInFrontTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { exit(2) }
        let editors = EditorWindows(makeModel: { [exporting] opened, _ in
            EditorModel(opened, exporting: exporting, savesTo: { .folder(folder, "~/Movies/Syml") })
        })
        let app = AppDelegate(
            engine: CaptureEngine(folder: folder), editors: editors, defaults: defaults)
        launch(app)
        await wait { app.toolbar != nil }
        await editors.open(package)
        guard let saver = editors.controller(for: package)?.model.saver else { exit(4) }
        editors.controller(for: package)?.model.saveMP4()
        await wait { saver.isSaving }
        note("saving: \(saver.isSaving)")

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
            SeenQuitting(hasQuit: true).write(to: file)
        }
        // As the menu does: from the run loop, not from a task.
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        await wait { saver.closeQuestion != nil }
        guard saver.closeQuestion == .stopSaving else { exit(5) }
        note("asked")
        // On a thread of its own, because an app that hangs as it quits runs nothing on the main one.
        // Syml gives what it still has to write five seconds.
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 15)
            SeenQuitting(hasQuit: false).write(to: file)
            exit(0)
        }
        saver.confirmClose()
        try await Task.sleep(for: .seconds(40))
        exit(3)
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

import AppKit
import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

/// Opening a recording brings ClipCut and its editor to the front. Runs on the macOS CI
/// jobs, as LaunchTests does: it opens real windows and takes the keyboard.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct EditorInFrontTests {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "EditorInFrontTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// Handles events as a running app would, since the window server says who is active
    /// and which window is key through them, until `done` or ten seconds have gone.
    static func runApp(until done: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            while let event = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            if done() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    static var toolbarIsOnScreen: Bool {
        NSApp.windows.contains { $0 is RecorderToolbarPanel && $0.isVisible }
    }

    /// The app as it launches, recording a synthetic source with no countdown.
    func launchedApp() throws -> AppDelegate {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let engine = CaptureEngine(folder: folder) { _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        let defaults = try #require(UserDefaults(suiteName: "EditorInFrontTests-\(UUID().uuidString)"))
        let app = AppDelegate(engine: engine, defaults: defaults)
        app.toolbarModel.countdownOn = false
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        return app
    }

    @Test(.enabled(if: LaunchTests.isAskedFor))
    func stopBringsTheEditorForwardAndHidesTheToolbar() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try launchedApp()
        let toolbar = try #require(app.toolbar)
        #expect(Self.toolbarIsOnScreen)

        toolbar.toggleRecording()
        #expect(try await Self.runApp { app.toolbarModel.phase == .recording })
        try await Task.sleep(for: .milliseconds(300))
        toolbar.toggleRecording()

        var editor: NSWindow? { NSApp.windows.first { $0 is EditorWindow && $0.isVisible } }
        #expect(try await Self.runApp { editor?.isKeyWindow == true && NSApp.isActive })
        #expect(NSApp.isActive)
        #expect(editor?.isKeyWindow == true)
        #expect(try await Self.runApp { !Self.toolbarIsOnScreen })

        // A click on the Dock icon is for the editor; without one it brings the toolbar back.
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        #expect(!toolbar.isVisible)
        editor?.close()
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        #expect(toolbar.isVisible)
        toolbar.hide()
        #expect(try await Self.runApp { !Self.toolbarIsOnScreen })
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        await app.editors.saveAll()
    }
}

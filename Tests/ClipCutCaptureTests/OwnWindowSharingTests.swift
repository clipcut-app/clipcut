import AppKit
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

@MainActor struct OwnWindowSharingTests {
    static func window(_ sharing: NSWindow.SharingType) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.sharingType = sharing
        return window
    }

    final class App { var windows: [NSWindow] = [] }

    @Test func sharesWindowsAgainAsTheyWere() {
        let (editor, toolbar) = (Self.window(.readOnly), Self.window(.none))
        let sharing = OwnWindowSharing { [editor, toolbar] }
        for _ in 0..<2 {
            sharing.stop()
            sharing.stop()
            #expect(editor.sharingType == .none)
            #expect(toolbar.sharingType == .none)
            sharing.resume()
            #expect(editor.sharingType == .readOnly)
            #expect(toolbar.sharingType == .none)
        }
    }

    @Test func aWindowThatOpensLaterIsNotSharedEither() {
        for name in OwnWindowSharing.windowsMayHaveOpened {
            let later = Self.window(.readOnly)
            let app = App()
            let sharing = OwnWindowSharing { app.windows }
            sharing.stop()
            app.windows = [later]
            NotificationCenter.default.post(Notification(name: name))
            #expect(later.sharingType == .none, "after \(name.rawValue)")
            sharing.resume()
            #expect(later.sharingType == .readOnly)
            NotificationCenter.default.post(Notification(name: name))
            #expect(later.sharingType == .readOnly)
        }
    }
}

/// Clicks on the bare desktop while recording. macOS answers by sweeping every window aside,
/// so CI runs this in a step of its own: other tests look for their windows on screen.
@Suite(.enabled(if: RealCapture.environment["CLIPCUT_DESKTOP_CLICKS"] != nil), .timeLimit(.minutes(1)))
struct DesktopClickTests {
    static let display = CGMainDisplayID()

    @Test func windowsSweptAsideAreInNoFrame() async throws {
        await KeeperWindow.ensure()
        let marker = await MarkerWindow(on: Self.display)
        try await Task.sleep(for: .milliseconds(500))

        // On this machine a click does sweep the window aside, and the next brings it back.
        let whole = try await OwnWindowCaptureTests.markerInScreenshot(of: Self.display)
        #expect(whole > OwnWindowCaptureTests.markerMinimum)
        try await Self.click()
        try await Self.waitUntil("a click sweeps the window aside") { $0 < whole / 2 }
        try await Self.click()
        try await Self.waitUntil("the next click brings it back") { $0 > whole / 2 }

        let sharing = await OwnWindowSharing { [marker.window] }
        await sharing.stop()
        for round in 1...6 {
            let source = try DisplayCaptureSource(.init(displayID: Self.display, framesPerSecond: 60))
            let samples = try await source.start()
            let started = ContinuousClock.now
            let watching = Task { try await OwnWindowCaptureTests.markerFrames(in: samples, since: started) }
            for _ in 0..<2 {
                try await Task.sleep(for: .milliseconds(400))
                try await Self.click()
                try await Task.sleep(for: .milliseconds(800))
            }
            await source.stop()
            let (frames, marked) = try await watching.value
            print("QA desktop clicks: \(frames) frames, \(marked.count) with the marker")
            #expect(frames > 0)
            #expect(marked.isEmpty, "recording \(round)")
        }
        await sharing.resume()
        try await Self.waitUntil("the window is on screen and shared again") { $0 > whole / 2 }
        await marker.close()
    }

    /// Beside the marker window, halfway up the screen.
    static func click() async throws {
        let y = NSScreen.screens[0].frame.height / 2
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 200, y: y), mouseButton: .left)
            try #require(event).post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Asks for up to five seconds how much of the marker a screenshot of the display shows.
    static func waitUntil(_ what: Comment, _ holds: (Int) -> Bool) async throws {
        var shown = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(250))
            shown = try await OwnWindowCaptureTests.markerInScreenshot(of: display)
            if holds(shown) { return }
        }
        #expect(holds(shown), what)
    }
}

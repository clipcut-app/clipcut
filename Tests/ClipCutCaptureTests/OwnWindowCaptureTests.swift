import AppKit
import ClipCutCore
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing

@testable import ClipCutCapture

/// ClipCut's own windows (toolbar, countdown, area picker) must never be in a recording,
/// including ones it opens after the recording started, and whether or not it had a
/// window when it started. Checked with a window filled with a marker green, which a
/// screenshot of everything on the display must show and the recording must not.
@Suite(.serialized, .enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
struct OwnWindowCaptureTests {
    /// Runs before this suite opens a window, but another suite may already have one open.
    @Test(.enabled(if: RealCapture.isAllowed)) func withNoWindowARecordingDoesNotStart() async throws {
        guard try await !Self.isOwnProcessListed() else {
            print("QA own windows: a window was already open, so the no-window start was not tried")
            return
        }
        let source = try DisplayCaptureSource(.init(framesPerSecond: 30))
        await #expect(throws: CaptureError.ownWindowsNotHidden) { _ = try await source.start() }
        print("QA own windows: with no window the start was refused")
        // And the refused start left nothing running.
        await KeeperWindow.ensure()
        let samples = try await source.start()
        await source.stop()
        for try await _ in samples {}
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func windowsOpenedWhileRecordingAreLeftOut() async throws {
        await KeeperWindow.ensure()
        let display = CGMainDisplayID()
        let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
        let samples = try await source.start()
        let watching = Task { try await Self.markerFrames(in: samples) }
        try await Task.sleep(for: .milliseconds(300))

        let window = await MarkerWindow(on: display)
        try await Task.sleep(for: .milliseconds(600))
        let shown = try await Self.markerInScreenshot(of: display)
        print("QA own windows: marker in a screenshot of the display: \(shown)")
        #expect(shown > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        try await Task.sleep(for: .milliseconds(600))
        await window.close()
        await source.stop()

        let (frames, marked) = try await watching.value
        print("QA own windows: \(frames) frames, \(marked) with the marker")
        #expect(frames > 0)
        #expect(marked == 0)
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func aWindowOpenBeforeTheStartIsLeftOut() async throws {
        let display = CGMainDisplayID()
        let window = await MarkerWindow(on: display)
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
        let samples = try await source.start()
        let watching = Task { try await Self.markerFrames(in: samples) }
        try await Task.sleep(for: .milliseconds(800))
        let shown = try await Self.markerInScreenshot(of: display)
        #expect(shown > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        await window.close()
        await source.stop()

        let (frames, marked) = try await watching.value
        #expect(frames > 0)
        #expect(marked == 0)
    }

    /// Chroma samples of marker green that make a patch of it, well under the window's own.
    static let markerMinimum = 400

    static func isOwnProcessListed() async throws -> Bool {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let own = ProcessInfo.processInfo.processIdentifier
        return content.applications.contains { $0.processID == own }
    }

    /// Frames read until the samples end, and how many of them hold a patch of the marker.
    static func markerFrames(in samples: LiveSamples) async throws -> (frames: Int, marked: Int) {
        var frames = 0
        var marked = 0
        for try await sample in samples {
            guard case .frame(let frame) = sample else { continue }
            frames += 1
            if markerSamples(in: frame.pixelBuffer) > markerMinimum { marked += 1 }
        }
        return (frames, marked)
    }

    /// The marker in a picture of everything on the display, taken in the recording's own
    /// format, so the same check reads both.
    static func markerInScreenshot(of display: CGDirectDisplayID) async throws -> Int {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let screen = try #require(content.displays.first { $0.displayID == display })
        let filter = SCContentFilter(display: screen, excludingWindows: [])
        let settings = SCStreamConfiguration()
        settings.width = Int(screen.width) / 2 * 2
        settings.height = Int(screen.height) / 2 * 2
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.showsCursor = false
        let buffer = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: settings)
        let picture = try #require(buffer.imageBuffer)
        return markerSamples(in: picture)
    }

    /// Chroma samples of a 4:2:0 picture close to marker green. Pure green is far from
    /// neutral on both chroma axes, which a desktop picture or a window frame rarely is.
    static func markerSamples(in picture: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard CVPixelBufferGetPlaneCount(picture) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(picture, 1)
        else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(picture, 1)
        let height = CVPixelBufferGetHeightOfPlane(picture, 1)
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in 0..<height {
            for x in 0..<width {
                let cb = bytes[y * row + 2 * x]
                let cr = bytes[y * row + 2 * x + 1]
                if cb < 80, cr < 70 { count += 1 }
            }
        }
        return count
    }
}

/// A borderless window filled with pure green, in the middle of a display and above
/// other windows.
@MainActor final class MarkerWindow {
    static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    let window: NSWindow

    init(on display: CGDirectDisplayID) {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
        let screen =
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
            } ?? NSScreen.screens[0]
        let side = min(320, screen.frame.width / 3, screen.frame.height / 3)
        let frame = NSRect(x: screen.frame.midX - side / 2, y: screen.frame.midY - side / 2, width: side, height: side)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.green
        window.level = .screenSaver
        window.orderFrontRegardless()
        window.display()
        CATransaction.flush()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

/// A small window kept open for the rest of the test process, as ClipCut keeps its
/// toolbar, so the system lists the process and its windows can be left out.
@MainActor enum KeeperWindow {
    private static var window: NSWindow?

    static func ensure() async {
        if window == nil {
            let app = NSApplication.shared
            if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
            let keeper = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 24, height: 24), styleMask: .borderless, backing: .buffered,
                defer: false)
            keeper.isReleasedWhenClosed = false
            keeper.backgroundColor = .gray
            keeper.orderFrontRegardless()
            keeper.display()
            CATransaction.flush()
            window = keeper
        }
        // The system's list of windows catches up a moment later.
        for _ in 0..<40 {
            if (try? await OwnWindowCaptureTests.isOwnProcessListed()) == true { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

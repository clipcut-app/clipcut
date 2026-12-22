import AppKit
import ClipCutCore
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing

@testable import ClipCutCapture

/// The icons on the desktop, left out of a recording when asked. Checked with a file on the
/// desktop whose icon is the marker green: a recording that keeps the icons must show it.
///
/// With the tests of ClipCut's own windows, since they look for the same green one at a time.
extension OwnWindowCaptureTests {
    @Test(.enabled(if: RealCapture.isAllowed)) func desktopIconsAreLeftOutWhenAsked() async throws {
        await KeeperWindow.ensure()
        let display = CGMainDisplayID()
        let file = URL(filePath: NSHomeDirectory()).appending(path: "Desktop/clipcut-\(UUID().uuidString)")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await Self.makeIconGreen(of: file))
        // Finder draws a new file a moment later.
        var shown = 0
        for _ in 0..<80 where shown <= Self.markerMinimum {
            try await Task.sleep(for: .milliseconds(250))
            shown = try await Self.markerInScreenshot(of: display)
        }
        try await Self.printDesktop("with a file")
        print("QA desktop icons: the icon in a screenshot of the display: \(shown)")
        try #require(shown > Self.markerMinimum, "the icon is not on screen, so this test proves nothing")

        for hides in [false, true] {
            let source = try DisplayCaptureSource(
                .init(displayID: display, framesPerSecond: 30, hidesDesktopIcons: hides))
            let samples = try await source.start()
            let watching = Task { () -> (frames: Int, marked: Int, last: [UInt8]) in
                var frames = 0
                var marked = 0
                var last: [UInt8] = []
                for try await sample in samples {
                    guard case .frame(let frame) = sample else { continue }
                    frames += 1
                    if Self.markerSamples(in: frame.pixelBuffer) > Self.markerMinimum { marked += 1 }
                    last = Self.corners(of: frame.pixelBuffer)
                }
                return (frames, marked, last)
            }
            try await Task.sleep(for: .milliseconds(700))
            await source.stop()
            let (frames, marked, last) = try await watching.value
            print("QA desktop icons: hidden \(hides): \(marked) of \(frames) frames show the icon, corners \(last)")
            #expect(frames > 0)
            #expect(marked == (hides ? 0 : frames))
        }
        try await Self.trial(display)
    }

    /// TEMPORARY: what a second file and a restart of Finder do to a recording that hides icons.
    static func trial(_ display: CGDirectDisplayID) async throws {
        let source = try DisplayCaptureSource(
            .init(displayID: display, framesPerSecond: 30, hidesDesktopIcons: true))
        let samples = try await source.start()
        let started = ContinuousClock.now
        let watching = Task { try await Self.markerFrames(in: samples, since: started) }
        let second = URL(filePath: NSHomeDirectory()).appending(path: "Desktop/clipcut-\(UUID().uuidString)")
        try Data().write(to: second)
        defer { try? FileManager.default.removeItem(at: second) }
        _ = await makeIconGreen(of: second)
        try await Task.sleep(for: .seconds(3))
        try await printDesktop("with a second file")
        print("TRIAL second file on screen: \(try await markerInScreenshot(of: display))")
        print("TRIAL restarting Finder \(ContinuousClock.now - started) after the start")
        let kill = try Process.run(URL(filePath: "/usr/bin/killall"), arguments: ["Finder"])
        kill.waitUntilExit()
        for _ in 0..<5 {
            try await Task.sleep(for: .seconds(2))
            print("TRIAL after the restart, on screen: \(try await markerInScreenshot(of: display))")
        }
        try await printDesktop("after restarting Finder")
        await source.stop()
        let (frames, marked) = try await watching.value
        let first = marked.first?.description ?? "-"
        print("TRIAL \(marked.count) of \(frames) frames show an icon, first \(first)")
    }

    /// TEMPORARY: every window at or near desktop level.
    static func printDesktop(_ when: String) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let level = CGWindowLevelForKey(.desktopIconWindow)
        print("TRIAL \(when): icon level \(level), desktop \(CGWindowLevelForKey(.desktopWindow))")
        for window in content.windows {
            let app = window.owningApplication?.bundleIdentifier ?? "-"
            guard window.windowLayer < 0 || app == "com.apple.finder" else { continue }
            print(
                "TRIAL \(window.windowID) layer \(window.windowLayer) \(app)",
                "\"\(window.title ?? "")\" \(window.frame) on screen \(window.isOnScreen)")
        }
    }

    @MainActor static func makeIconGreen(of file: URL) -> Bool {
        let icon = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            MarkerWindow.green.setFill()
            rect.fill()
            return true
        }
        return NSWorkspace.shared.setIcon(icon, forFile: file.path)
    }

    /// The brightness near each corner.
    static func corners(of picture: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return [] }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let (width, height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        return [(0.1, 0.2), (0.9, 0.7), (0.1, 0.8), (0.4, 0.2)].map {
            bytes[Int(Double(height) * $0.1) * row + Int(Double(width) * $0.0)]
        }
    }
}

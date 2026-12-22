import AppKit
import ClipCutCore
import Foundation
import ScreenCaptureKit
import Testing

@testable import ClipCutCapture

/// TEMPORARY: what Finder's icon window holds on a CI machine, and what a restart does.
extension OwnWindowCaptureTests {
    @Test(.enabled(if: RealCapture.isAllowed)) func trialFinder() async throws {
        await KeeperWindow.ensure()
        try await Self.printPixels("before")
        let file = URL(filePath: NSHomeDirectory()).appending(path: "Desktop/clipcut-\(UUID().uuidString)")
        try Data(count: 64).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await Task.sleep(for: .seconds(6))
        try await Self.printPixels("with a file")
        let clock = ContinuousClock()
        let look = (0..<50).map { _ in clock.measure { _ = DesktopIconWatch.openWindows() } }.sorted()
        print("TRIAL a look at the windows: fastest \(look[0]), median \(look[25]), slowest \(look[49])")

        let source = try DisplayCaptureSource(
            .init(displayID: CGMainDisplayID(), framesPerSecond: 30, hidesDesktopIcons: true))
        let samples = try await source.start()
        let reading = Task {
            var frames = 0
            for try await sample in samples { if case .frame = sample { frames += 1 } }
            return frames
        }
        let began = clock.now
        let kill = try Process.run(URL(filePath: "/usr/bin/killall"), arguments: ["Finder"])
        kill.waitUntilExit()
        try await Self.follow(until: 4, since: began)
        if DesktopIconWatch.openWindows().isEmpty {
            print("TRIAL opening Finder at \(clock.now - began)")
            let open = try Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-a", "Finder"])
            open.waitUntilExit()
            try await Self.follow(until: 20, since: began)
        }
        await source.stop()
        print("TRIAL \(try await reading.value) frames")
        try await Self.printPixels("after the restart")
    }

    static func follow(until seconds: Int, since began: ContinuousClock.Instant) async throws {
        var known: Set<CGWindowID>?
        while ContinuousClock.now - began < .seconds(seconds) {
            let now = DesktopIconWatch.openWindows()
            if now != known { print("TRIAL icon windows \(now.sorted()) at \(ContinuousClock.now - began)") }
            known = now
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// How much of Finder's icon window has anything drawn in it. Only the count is printed.
    static func printPixels(_ when: String) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let numbers = DesktopIconWatch.openWindows()
        for window in content.windows where numbers.contains(window.windowID) {
            let settings = SCStreamConfiguration()
            settings.width = Int(window.frame.width)
            settings.height = Int(window.frame.height)
            settings.backgroundColor = .clear
            settings.showsCursor = false
            let picture = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
            let bitmap = NSBitmapImageRep(cgImage: picture)
            var drawn = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 8)
                where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { drawn += 1 }
            }
            print("TRIAL \(when): window \(window.windowID) \(window.frame), \(drawn) of its points drawn")
        }
        if numbers.isEmpty { print("TRIAL \(when): no icon window") }
    }
}

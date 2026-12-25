import AppKit
import Foundation
import Testing

/// Launches the built app and looks at what it puts on screen. Runs on the macOS CI jobs,
/// which set `CLIPCUT_REAL_CAPTURE`, since it needs a window server and opens real windows.
@Suite(.serialized) struct LaunchTests {
    /// The app built next to the tests by `swift build --build-tests`.
    static var executable: URL? {
        let folder = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
        let url = folder.appendingPathComponent("ClipCutApp")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static var isAskedFor: Bool { ProcessInfo.processInfo.environment["CLIPCUT_REAL_CAPTURE"] != nil }

    private final class Marker {}

    /// The layers of a process's on-screen windows. Ordinary windows are on layer 0; the
    /// toolbar floats above them, and the menu bar item sits on the status layer.
    static func windowLayers(of pid: pid_t) -> [Int] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid else { return nil }
            return info[kCGWindowLayer as String] as? Int
        }
    }

    @Test(.enabled(if: isAskedFor), .timeLimit(.minutes(1)))
    func launchingShowsOnlyTheToolbar() async throws {
        let app = try #require(Self.executable, "ClipCutApp is built next to the tests")
        let process = Process()
        process.executableURL = app
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        let pid = process.processIdentifier
        let toolbarLevel = Int(CGWindowLevelForKey(.floatingWindow))
        // Wait for the toolbar, then a moment more for any window that opens after it.
        for _ in 0..<50 where !Self.windowLayers(of: pid).contains(toolbarLevel) {
            try await Task.sleep(for: .milliseconds(200))
        }
        try await Task.sleep(for: .seconds(1))
        let layers = Self.windowLayers(of: pid)
        print("QA launch: window layers \(layers)")
        #expect(layers.contains(toolbarLevel), "the toolbar shows")
        #expect(!layers.contains(0), "no ordinary window opens")
    }
}

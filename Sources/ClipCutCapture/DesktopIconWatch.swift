import AppKit
import CoreGraphics
import Synchronization

/// While a recording leaves the desktop's icons out, looks four times a second for windows
/// Finder has opened for them since the start, as it does when it restarts or a display is
/// added, and has them left out too. Until then their icons are in the recording.
final class DesktopIconWatch: Sendable {
    private struct State {
        var hasEnded = false
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    static let pause = Duration.milliseconds(250)
    static let longestPause = Duration.seconds(4)

    /// The windows Finder draws the desktop's icons in, on every display and Space. The
    /// desktop picture is not in them, and Finder's ordinary windows are at another level.
    static func openWindows() -> Set<CGWindowID> {
        let level = Int(CGWindowLevelForKey(.desktopIconWindow))
        let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(
            all.compactMap { window in
                guard window[kCGWindowLayer as String] as? Int == level,
                    let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                    NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.finder"
                else { return nil }
                return window[kCGWindowNumber as String] as? CGWindowID
            })
    }

    /// Does nothing once the recording has ended. `update` is as for `follow`.
    func start(
        leftOut: Set<CGWindowID>, open: @escaping @Sendable () -> Set<CGWindowID>,
        update: @escaping @Sendable () async throws -> Set<CGWindowID>
    ) {
        state.withLock { state in
            guard !state.hasEnded else { return }
            state.task = Task.detached {
                await Self.follow(leftOut: leftOut, open: open, update: update) { try await Task.sleep(for: $0) }
            }
        }
    }

    func end() {
        state.withLock { state in
            state.hasEnded = true
            state.task?.cancel()
            state.task = nil
        }
    }

    /// Calls `update` when `open` has a window that is not left out yet. It returns the
    /// windows left out from then on. While that fails, or a window is still missing from
    /// them, it is called again after longer and longer pauses. Ends when `wait` throws.
    static func follow(
        leftOut: Set<CGWindowID>, open: () -> Set<CGWindowID>, update: () async throws -> Set<CGWindowID>,
        wait: (Duration) async throws -> Void
    ) async {
        var leftOut = leftOut
        var pause = Self.pause
        while (try? await wait(pause)) != nil {
            let windows = open()
            if !windows.isSubset(of: leftOut) {
                if let updated = try? await update() { leftOut = updated }
                if !windows.isSubset(of: leftOut) {
                    pause = min(pause * 2, longestPause)
                    continue
                }
            }
            pause = Self.pause
        }
    }
}

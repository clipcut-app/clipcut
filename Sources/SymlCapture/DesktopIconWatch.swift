import AppKit
import CoreGraphics
import Synchronization

/// While a recording leaves the desktop's icons out, looks twice a second for windows
/// Finder has opened for them since the start, as it does when it restarts or a display is
/// added, and has them left out too. Until then their icons are in the recording.
final class DesktopIconWatch: Sendable {
    private struct State {
        var hasEnded = false
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    static let pause = Duration.milliseconds(500)
    /// The most looks from one update that did not help to the next: four seconds.
    static let longestGap = 8
    /// How long the system has to answer an update. It takes a fraction of a second, but on a
    /// busy Mac an answer can fail to come at all.
    static let updateLimit = Duration.seconds(10)

    /// The windows Finder draws the desktop's icons in, on every display and Space. The
    /// desktop picture is not in them, and Finder's ordinary windows are at another level.
    ///
    /// This reads the details of every open window. The call that gives only their numbers
    /// can't be used from Swift.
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

    /// Does nothing once the recording has ended. `update` is as for `follow`. One that is
    /// not over within `limit` is cancelled and counts as failed.
    func start(
        leftOut: Set<CGWindowID>, limit: Duration = updateLimit, open: @escaping @Sendable () -> Set<CGWindowID>,
        update: @escaping @Sendable (Set<CGWindowID>, Set<CGWindowID>) async throws -> Set<CGWindowID>
    ) {
        state.withLock { state in
            guard !state.hasEnded else { return }
            state.task = Task.detached {
                await Self.follow(leftOut: leftOut, open: open) { windows, before in
                    let updated = await Limited.run(for: limit) { try? await update(windows, before) }
                    guard case .some(.some(let updated)) = updated else { throw CancellationError() }
                    return updated
                } wait: {
                    try await Task.sleep(for: Self.pause)
                }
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

    /// Calls `update` with the windows `open` gave, and those left out so far, when one of the
    /// first is not among the second. It returns the windows left out from then on. While that
    /// fails, or a window is still missing from them, it is called again after more and more
    /// looks, or at once when the open windows have changed. `wait` comes before each look, and
    /// ends this by throwing.
    static func follow(
        leftOut: Set<CGWindowID>, open: () -> Set<CGWindowID>,
        update: (Set<CGWindowID>, Set<CGWindowID>) async throws -> Set<CGWindowID>, wait: () async throws -> Void
    ) async {
        var leftOut = leftOut
        var before = leftOut
        var (gap, looksToSkip) = (1, 0)
        while (try? await wait()) != nil {
            let windows = open()
            if windows != before { (gap, looksToSkip) = (1, 0) }
            before = windows
            guard !windows.isSubset(of: leftOut) else { continue }
            guard looksToSkip == 0 else {
                looksToSkip -= 1
                continue
            }
            if let updated = try? await update(windows, leftOut) { leftOut = updated }
            gap = min(gap * 2, longestGap)
            looksToSkip = gap - 1
        }
    }
}

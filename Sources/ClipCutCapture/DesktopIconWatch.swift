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

    /// Does nothing once the recording has ended. `update` is as for `follow`.
    func start(
        leftOut: Set<CGWindowID>, open: @escaping @Sendable () -> Set<CGWindowID>,
        update: @escaping @Sendable (Set<CGWindowID>, Set<CGWindowID>) async throws -> Set<CGWindowID>
    ) {
        state.withLock { state in
            guard !state.hasEnded else { return }
            state.task = Task.detached {
                await Self.follow(leftOut: leftOut, open: open, update: update) {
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

/// The windows Finder draws the desktop's icons in, on every display and Space. The desktop
/// picture is not in them, and Finder's ordinary windows are at another level.
///
/// Each look reads the numbers of all windows, and details only of those that are new, so
/// it stays cheap with many windows open.
final class DesktopIconWindows: Sendable {
    private struct Seen {
        var icons: Set<CGWindowID> = []
        /// Windows open at the last look, and those whose details need no further look.
        var open: Set<CGWindowID> = []
        var known: Set<CGWindowID> = []
    }

    private let seen = Mutex(Seen())
    private let numbers: @Sendable () -> Set<CGWindowID>
    private let icons: @Sendable (Set<CGWindowID>) -> Set<CGWindowID>

    /// `numbers` gives every open window, and `icons` those of the given ones with icons.
    init(
        numbers: @escaping @Sendable () -> Set<CGWindowID> = DesktopIconWindows.allNumbers,
        icons: @escaping @Sendable (Set<CGWindowID>) -> Set<CGWindowID> = DesktopIconWindows.withIcons
    ) {
        self.numbers = numbers
        self.icons = icons
    }

    /// Those open now, for a caller that asks now and then. A window is looked at twice, in
    /// case the first look came before Finder had put it at its level.
    func now() -> Set<CGWindowID> {
        seen.withLock { seen in
            let open = numbers()
            let new = open.subtracting(seen.known)
            seen.icons.formIntersection(open)
            if !new.isEmpty { seen.icons.formUnion(icons(new)) }
            seen.known = open.intersection(seen.open)
            seen.open = open
            return seen.icons
        }
    }

    static func allNumbers() -> Set<CGWindowID> {
        // The array holds the numbers themselves in place of pointers.
        guard let all = CGWindowListCreate(.optionAll, kCGNullWindowID) else { return [] }
        return Set((0..<CFArrayGetCount(all)).map { CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(all, $0))) })
    }

    static func withIcons(among windows: Set<CGWindowID>) -> Set<CGWindowID> {
        guard let asked = CFArrayCreateMutable(nil, windows.count, nil) else { return [] }
        for window in windows { CFArrayAppendValue(asked, UnsafeRawPointer(bitPattern: UInt(window))) }
        let level = Int(CGWindowLevelForKey(.desktopIconWindow))
        let details = CGWindowListCreateDescriptionFromArray(asked) as? [[String: Any]] ?? []
        return Set(
            details.compactMap { window in
                guard window[kCGWindowLayer as String] as? Int == level,
                    let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                    NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.finder"
                else { return nil }
                return window[kCGWindowNumber as String] as? CGWindowID
            })
    }
}

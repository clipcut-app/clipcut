import AppKit

/// Keeps ClipCut's own windows from being shared while it records.
///
/// A display recording already leaves them out. But macOS sweeps every window aside when
/// someone clicks the desktop, and can draw one of them into a single frame as they move.
/// A window that is not shared is in no frame at all. Windows that are never shared, such
/// as the toolbar, stay as they are.
@MainActor public final class OwnWindowSharing {
    private let windows: @MainActor () -> [NSWindow]
    /// The windows to share again, as they were.
    private var stopped: [(window: Weak, sharing: NSWindow.SharingType)] = []
    private var watchers: [any NSObjectProtocol] = []

    private struct Weak { weak var window: NSWindow? }

    /// Tests name their own windows: other tests in the process look for theirs on screen.
    public init(windows: @escaping @MainActor () -> [NSWindow] = { NSApplication.shared.windows }) {
        self.windows = windows
    }

    /// Posted by code that has made a window to show soon. AppKit's own notices come only
    /// once a window is on screen.
    public nonisolated static let windowWasMade = Notification.Name("ClipCutWindowWasMade")

    /// The last also comes after a window has opened behind others, where the second does not.
    static let windowsMayHaveOpened = [
        windowWasMade, NSWindow.didChangeOcclusionStateNotification, NSApplication.didUpdateNotification,
    ]

    /// Stops sharing every window, and each one that opens, until `resume`.
    public func stop() {
        guard watchers.isEmpty else { return }
        stopSharing()
        watchers = Self.windowsMayHaveOpened.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                // They are posted on the main thread.
                MainActor.assumeIsolated { self?.stopSharing() }
            }
        }
    }

    /// Shares the windows again.
    public func resume() {
        for watcher in watchers { NotificationCenter.default.removeObserver(watcher) }
        watchers = []
        for (entry, sharing) in stopped { entry.window?.sharingType = sharing }
        stopped = []
    }

    private func stopSharing() {
        for window in windows() where window.sharingType != .none {
            stopped.append((Weak(window: window), window.sharingType))
            window.sharingType = .none
        }
    }
}

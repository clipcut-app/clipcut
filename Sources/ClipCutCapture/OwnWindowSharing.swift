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
    private var watcher: (any NSObjectProtocol)?

    private struct Weak { weak var window: NSWindow? }

    /// Tests name their own windows: other tests in the process look for theirs on screen.
    public init(windows: @escaping @MainActor () -> [NSWindow] = { NSApplication.shared.windows }) {
        self.windows = windows
    }

    /// Stops sharing every window, and each one that comes on screen, until `resume`.
    public func stop() {
        guard watcher == nil else { return }
        stopSharing()
        watcher = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // AppKit posts it on the main thread.
            MainActor.assumeIsolated { self?.stopSharing() }
        }
    }

    /// Shares the windows again.
    public func resume() {
        guard let watcher else { return }
        NotificationCenter.default.removeObserver(watcher)
        self.watcher = nil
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

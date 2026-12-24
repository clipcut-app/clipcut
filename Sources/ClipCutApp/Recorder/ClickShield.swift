import AppKit

/// A picker closes as the mouse goes down, so the second click of a double click would press
/// whatever is behind it: the app there, or the toolbar if it has just arrived. A small clear
/// window stays under the pointer for as long as a second click can come, and takes it.
@MainActor
enum ClickShield {
    /// How far from the first click a second one is still taken, in points.
    static let reach: CGFloat = 16

    private(set) static var panel: AreaPickerPanel?
    private static var end: Task<Void, Never>?

    /// Takes the clicks around `point`, in screen points.
    static func cover(_ point: CGPoint) {
        self.panel?.orderOut(nil)
        let panel = AreaPickerPanel(
            frame: CGRect(x: point.x - reach, y: point.y - reach, width: reach * 2, height: reach * 2))
        // Over the toolbar too, which is one above the pickers. The keyboard stays where it is.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = ShieldView()
        panel.orderFrontRegardless()
        self.panel = panel
        waitForAnother()
    }

    /// A third click can follow a second.
    fileprivate static func waitForAnother() {
        end?.cancel()
        end = Task {
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            // Another click may have come just as the wait ended.
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
            panel = nil
        }
    }
}

private final class ShieldView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { ClickShield.waitForAnother() }
}

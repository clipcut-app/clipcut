import AppKit
import SwiftUI
import SymlCapture
import SymlDesign

/// A window of one column, such as Settings: as tall as its content, and left out of
/// recordings. Esc closes it. ⌘W is in the File menu.
final class SmallWindow: NSWindow {
    static let width = 560.0

    init(title: String) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 160),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        self.title = title
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = NSColor(Palette.bench100)
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        animationBehavior = .none
    }

    func fill(with host: NSHostingView<some View>) {
        let height = host.fittingSize.height
        // From here `fit` sizes the window.
        host.sizingOptions = []
        contentView = host
        fit(height)
        // Left out of recordings from before it appears.
        NotificationCenter.default.post(name: OwnWindowSharing.windowWasMade, object: self)
    }

    /// As tall as its content, with the title bar kept in place.
    func fit(_ height: Double) {
        guard height > 0 else { return }
        let old = frame
        var frame = frameRect(
            forContentRect: CGRect(x: 0, y: 0, width: Self.width, height: height.rounded(.up)))
        guard frame.size != old.size else { return }
        frame.origin = CGPoint(x: old.minX, y: old.maxY - frame.height)
        setFrame(frame, display: true)
    }

    /// Puts it in the middle of the display the pointer is on, or beside the toolbar where
    /// that would be under it.
    func place(clearOf toolbar: CGRect?) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        setFrameOrigin(Self.origin(of: frame.size, in: screen.visibleFrame, clearOf: toolbar))
    }

    /// Between the window and the toolbar.
    private static let toolbarGap: CGFloat = 16
    /// A window grows down by this much while it is open, such as Settings when macOS holds
    /// back Open at login.
    private static let roomToGrow: CGFloat = 44

    /// In the middle of `area`. Where the toolbar would be over the window, above it, or below
    /// it, or on the side with more room when it fits in neither.
    static func origin(of size: CGSize, in area: CGRect, clearOf toolbar: CGRect?) -> CGPoint {
        var origin = CGPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded())
        let grown = CGRect(x: origin.x, y: origin.y - roomToGrow, width: size.width, height: size.height + roomToGrow)
        guard let toolbar, toolbar.intersects(grown) else { return origin }
        let (above, below) = (toolbar.maxY + toolbarGap, toolbar.minY - toolbarGap - size.height)
        if above + size.height <= area.maxY {
            origin.y = min(above + roomToGrow, area.maxY - size.height)
        } else if below >= area.minY {
            origin.y = below
        } else {
            origin.y = area.maxY - toolbar.maxY > toolbar.minY - area.minY ? area.maxY - size.height : area.minY
        }
        return origin
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { performClose(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

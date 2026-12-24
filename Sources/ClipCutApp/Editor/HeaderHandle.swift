import AppKit
import SwiftUI

/// What a double click on a window's title bar does, as chosen in System Settings under
/// Desktop & Dock.
enum TitleBarAction: Equatable {
    case zoom, minimize, nothing

    static let key = "AppleActionOnDoubleClick"

    /// `setting` is macOS's own word for the choice. Fill and Zoom are the same here: the
    /// editor has no size of its own, so it zooms to the whole screen. macOS has no public way
    /// to ask for Fill.
    init(setting: String?) {
        switch setting {
        case "Minimize": self = .minimize
        case "None": self = .nothing
        default: self = .zoom
        }
    }
}

/// The space behind the header's parts. It does what the title bar it stands in for would: a
/// drag moves the window, and a double click does what the person chose for title bars.
struct HeaderHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {}

    final class HandleView: NSView {
        /// Read at each double click, since the setting can change while the editor is open.
        var setting: () -> String? = { UserDefaults.standard.string(forKey: TitleBarAction.key) }
        /// Hands a drag to macOS. Tests replace it.
        var drag: (NSWindow, NSEvent) -> Void = { $0.performDrag(with: $1) }
        /// When a first press came here. A second one alone began on something that has gone:
        /// Save MP4 makes way for the saving row as it is pressed.
        private var firstAt: TimeInterval?
        /// The second press of a double click, until it is let go or becomes a drag.
        private var second: NSEvent?

        // As a title bar does, it takes the press that brings the window to the front.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let isSecond =
                event.clickCount == 2
                && firstAt.map { event.timestamp - $0 <= NSEvent.doubleClickInterval } ?? false
            firstAt = event.clickCount == 1 ? event.timestamp : nil
            if isSecond { second = event } else { drag(window, event) }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let press = second else { return }
            let moved = hypot(
                event.locationInWindow.x - press.locationInWindow.x,
                event.locationInWindow.y - press.locationInWindow.y)
            guard moved > 3 else { return }
            second = nil
            drag(window, press)
        }

        override func mouseUp(with event: NSEvent) {
            guard second != nil, let window else { return }
            second = nil
            // A window in full screen has no other size to go to.
            guard !window.styleMask.contains(.fullScreen) else { return }
            switch TitleBarAction(setting: setting()) {
            case .zoom: window.zoom(nil)
            case .minimize: window.miniaturize(nil)
            case .nothing: break
            }
        }
    }
}

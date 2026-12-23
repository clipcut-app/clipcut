import Foundation

/// A connected display, as the toolbar and the display picker see it. Frames are in screen
/// points with the origin at the bottom left of the main display, as AppKit uses them.
struct BarDisplay: Equatable, Sendable {
    /// Its UUID, see `NSScreen.displayIdentifier`.
    var id: String
    var name: String
    var frame: CGRect
    /// Without the menu bar and the Dock.
    var visible: CGRect
}

/// Which display the display picker outlines.
enum DisplayPick {
    /// The display an arrow key moves to: left to right, then top to bottom, going round at
    /// the ends.
    static func step(from id: String?, by offset: Int, in displays: [BarDisplay]) -> BarDisplay? {
        let ordered = displays.sorted {
            $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.maxY > $1.frame.maxY
        }
        guard !ordered.isEmpty else { return nil }
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return ordered[0] }
        return ordered[((index + offset) % ordered.count + ordered.count) % ordered.count]
    }

    /// The display most of a window is on, or nil when it is on none of them.
    static func display(under window: CGRect, in displays: [BarDisplay]) -> BarDisplay? {
        func shared(_ display: BarDisplay) -> CGFloat {
            let part = display.frame.intersection(window)
            return part.isNull ? 0 : part.width * part.height
        }
        return displays.max { shared($0) < shared($1) }.flatMap { shared($0) > 0 ? $0 : nil }
    }
}

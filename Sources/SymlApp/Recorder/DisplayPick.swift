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
    /// The height of the strip beside a built-in camera, or nothing.
    var notch: CGFloat = 0
}

/// The displays the SOURCE readout's menu lists in Display mode.
enum DisplayList {
    static let pointAt = "Point at a display…"
}

/// Which display the display picker outlines, and what it says on each.
enum DisplayPick {
    static let hint = "Click to choose this display. Esc goes back."
    /// Between the toolbar and a plate that makes room for it.
    static let plateGap: CGFloat = 24

    /// Left to right, then top to bottom.
    static func inOrder(_ displays: [BarDisplay]) -> [BarDisplay] {
        displays.sorted {
            $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.maxY > $1.frame.maxY
        }
    }

    /// Displays that share a name get a number after it, in the order of `inOrder`.
    static func numbered(_ displays: [BarDisplay]) -> [BarDisplay] {
        let ordered = inOrder(displays)
        return displays.map { display in
            let alike = ordered.filter { $0.name == display.name }
            guard alike.count > 1, let index = alike.firstIndex(where: { $0.id == display.id }) else { return display }
            var named = display
            named.name += " (\(index + 1))"
            return named
        }
    }

    /// Where a plate of `size` goes on a display: in the middle. Where the toolbar would cover
    /// it, it goes above the toolbar, or below when there is no room.
    static func plate(_ size: CGSize, on display: CGRect, clearOf toolbar: CGRect?) -> CGRect {
        var plate = CGRect(
            x: (display.midX - size.width / 2).rounded(), y: (display.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
        guard let toolbar, toolbar.intersects(plate) else { return plate }
        plate.origin.y = toolbar.maxY + plateGap
        if plate.maxY > display.maxY - plateGap { plate.origin.y = toolbar.minY - plateGap - size.height }
        return plate
    }

    /// The display an arrow key moves to, going round at the ends.
    static func step(from id: String?, by offset: Int, in displays: [BarDisplay]) -> BarDisplay? {
        let ordered = inOrder(displays)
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

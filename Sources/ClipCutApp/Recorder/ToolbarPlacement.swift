import Foundation

/// Where the recording toolbar sits on a display. Frames are in screen points with the
/// origin at the bottom left, as AppKit uses them.
enum ToolbarPlacement {
    static let barSize = CGSize(width: 760, height: 92)
    /// The bar opens centred, this far above the bottom of the display.
    static let bottomOffset: CGFloat = 120

    /// The bar's frame on a display: its saved spot, or centred above the bottom, moved as
    /// little as needed to sit inside the visible part of the display.
    static func frame(display: CGRect, visible: CGRect, savedOffset: CGPoint?) -> CGRect {
        let origin =
            if let savedOffset {
                CGPoint(x: display.minX + savedOffset.x, y: display.minY + savedOffset.y)
            } else {
                CGPoint(x: display.midX - barSize.width / 2, y: display.minY + bottomOffset)
            }
        // Right and top first, so a display narrower than the bar pins it to the left and bottom.
        let x = max(visible.minX, min(origin.x, visible.maxX - barSize.width))
        let y = max(visible.minY, min(origin.y, visible.maxY - barSize.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: barSize)
    }

    static let slipHeight: CGFloat = 52
    static let slipGap: CGFloat = 8

    /// The StatusSlip: flush with the bar's left edge, 8 pt below it, or 8 pt above when
    /// below would leave the visible part of the display. At most as wide as the bar.
    static func slipFrame(width: CGFloat, bar: CGRect, visible: CGRect) -> CGRect {
        let below = bar.minY - slipGap - slipHeight
        let y = below >= visible.minY ? below : bar.maxY + slipGap
        return CGRect(x: bar.minX, y: y, width: min(width, barSize.width), height: slipHeight)
    }

    /// A frame's spot relative to its display, so it survives displays being rearranged.
    static func offset(of frame: CGRect, on display: CGRect) -> CGPoint {
        CGPoint(x: frame.minX - display.minX, y: frame.minY - display.minY)
    }
}

/// The toolbar's saved spot on each display, keyed by the display's UUID.
struct ToolbarPositions {
    static let key = "recorder.toolbarOffsets"
    let defaults: UserDefaults

    func offset(forDisplay id: String) -> CGPoint? {
        guard let pair = (defaults.dictionary(forKey: Self.key)?[id] as? [Double]), pair.count == 2,
            pair.allSatisfy(\.isFinite)
        else { return nil }
        return CGPoint(x: pair[0], y: pair[1])
    }

    func save(_ offset: CGPoint, forDisplay id: String) {
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[id] = [Double(offset.x), Double(offset.y)]
        defaults.set(all, forKey: Self.key)
    }
}

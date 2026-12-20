import ClipCutCore
import Foundation

/// The part of a display a recording keeps, and its size in pixels: the whole display, or
/// an area of it.
struct CaptureRegion: Equatable, Sendable {
    /// The area, in points from the display's top-left corner, as ScreenCaptureKit takes
    /// it; `nil` for the whole display.
    var sourceRect: CGRect?
    /// Where the kept part's top left is, in points from the display's top-left corner.
    var offset: CGPoint
    /// The recording's size in pixels: even, since video with halved colour resolution
    /// needs that.
    var width: Int
    var height: Int

    /// The smallest area, in points, as the area picker allows.
    static let smallestArea: CGFloat = 64

    /// `display` is the display's size in points and `scale` its pixels in a point. `area`
    /// is in points from the display's bottom-left corner, as AppKit gives it.
    init(display: CGSize, scale: Double, area: CGRect?) throws(CaptureError) {
        guard scale.isFinite, scale > 0 else { throw .sourceUnavailable("the display has no size a project can store") }
        guard let area else {
            sourceRect = nil
            offset = .zero
            width = Self.evenPixels(Double(display.width) * scale)
            height = Self.evenPixels(Double(display.height) * scale)
            try Self.check(width, height)
            return
        }
        let bounds = CGRect(origin: .zero, size: display)
        guard
            [area.minX, area.minY, area.width, area.height].allSatisfy(\.isFinite),
            area.width >= Self.smallestArea, area.height >= Self.smallestArea,
            bounds.insetBy(dx: -0.5, dy: -0.5).contains(area)
        else {
            throw .invalidConfiguration("the area must be on the display and at least 64 by 64 points")
        }
        // Rounded down, as the area picker's size tag shows it, and the area cut to match
        // so the picture is never stretched.
        let left = max(0, area.minX)
        let top = max(0, display.height - area.maxY)
        width = Self.evenPixelsDown(Double(min(area.width, display.width - left)) * scale)
        height = Self.evenPixelsDown(Double(min(area.height, display.height - top)) * scale)
        try Self.check(width, height)
        let rect = CGRect(
            x: left, y: top, width: CGFloat(Double(width) / scale), height: CGFloat(Double(height) / scale))
        sourceRect = rect
        offset = rect.origin
    }

    private static func check(_ width: Int, _ height: Int) throws(CaptureError) {
        guard width >= 2, height >= 2, max(width, height) <= ProjectLimits.maxPixelDimension else {
            throw .sourceUnavailable("the display has no size a project can store")
        }
    }

    /// Where a recorded window's picture sits in frames `width` by `height` pixels, for
    /// pointer positions: the stream scales the window to fit and centres it, so a window
    /// made bigger or smaller, or moved to a display with another scale, stays whole.
    /// `window` is its frame now, in global points.
    static func placement(of window: CGRect, width: Int, height: Int) -> PointerPlacement? {
        let size = (width: Double(window.width), height: Double(window.height))
        guard [Double(window.minX), Double(window.minY), size.width, size.height].allSatisfy(\.isFinite),
            size.width > 0, size.height > 0, width > 0, height > 0
        else { return nil }
        let scale = min(Double(width) / size.width, Double(height) / size.height)
        // The picture's top left is this far in from the frame's, in pixels.
        let left = (Double(width) - size.width * scale) / 2
        let top = (Double(height) - size.height * scale) / 2
        return PointerPlacement(
            originX: Double(window.minX) - left / scale, originY: Double(window.minY) - top / scale, scale: scale)
    }

    /// The nearest even number of pixels.
    static func evenPixels(_ length: Double) -> Int {
        guard length.isFinite, length >= 2, length < 1e9 else { return 0 }
        return Int(length.rounded()) / 2 * 2
    }

    /// An even number of pixels, rounded down.
    static func evenPixelsDown(_ length: Double) -> Int {
        guard length.isFinite, length >= 2, length < 1e9 else { return 0 }
        return Int(length / 2) * 2
    }
}

/// Where the recorded picture is on the global grid now: the point at its top left, and
/// pixels in a point. Pointer positions are counted from it.
struct PointerPlacement: Equatable, Sendable {
    var originX: Double
    var originY: Double
    var scale: Double
}

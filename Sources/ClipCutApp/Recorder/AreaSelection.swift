import Foundation

/// A part of the area a press can grab to resize it: a corner bracket or an edge.
enum AreaGrip: CaseIterable, Sendable {
    case bottomLeft, bottomRight, topLeft, topRight, left, right, bottom, top

    /// The horizontal side this grip moves: -1 the left, 1 the right, 0 neither.
    var xSide: Int {
        switch self {
        case .bottomLeft, .topLeft, .left: -1
        case .bottomRight, .topRight, .right: 1
        case .bottom, .top: 0
        }
    }

    /// The vertical side this grip moves: -1 the bottom, 1 the top, 0 neither.
    var ySide: Int {
        switch self {
        case .bottomLeft, .bottomRight, .bottom: -1
        case .topLeft, .topRight, .top: 1
        case .left, .right: 0
        }
    }
}

/// What a press lands on.
enum AreaHit: Equatable, Sendable {
    case outside, inside, grip(AreaGrip)
}

enum ArrowKey: Sendable { case left, right, up, down }

/// The area picker's geometry on one display. Everything is in points relative to the
/// display, origin at the bottom left as AppKit draws.
struct AreaSelection {
    static let minSide: CGFloat = 64
    static let bracketLength: CGFloat = 30
    /// How far either side of an edge a press still grabs it.
    static let gripReach: CGFloat = 6
    /// The band a bracket's stroke fills beside an edge: 1 pt keyline, 4 pt marker, 1 pt keyline.
    static let bracketBand: CGFloat = 6
    /// The space between the bracket's outer edge and the size tag.
    static let tagGap: CGFloat = 4

    let bounds: CGRect
    private(set) var area: CGRect?

    private var press: (point: CGPoint, hit: AreaHit, start: CGRect?)?

    /// - Parameter area: the last confirmed area. Dropped unless it is at least 64 × 64 and fits.
    init(displaySize: CGSize, area: CGRect?) {
        bounds = CGRect(origin: .zero, size: displaySize)
        if let area, area.minX.isFinite, area.minY.isFinite, area.width.isFinite, area.height.isFinite,
            area.width >= Self.minSide, area.height >= Self.minSide, bounds.contains(area)
        {
            self.area = area
        }
    }

    // MARK: Pointer

    func hit(_ point: CGPoint) -> AreaHit {
        guard let area else { return .outside }
        let reach = Self.gripReach
        let near = { (value: CGFloat, edge: CGFloat) in abs(value - edge) <= reach }
        let alongX = point.x >= area.minX - reach && point.x <= area.maxX + reach
        let alongY = point.y >= area.minY - reach && point.y <= area.maxY + reach
        let nearLeft = near(point.x, area.minX) && alongY
        let nearRight = near(point.x, area.maxX) && alongY
        let nearBottom = near(point.y, area.minY) && alongX
        let nearTop = near(point.y, area.maxY) && alongX
        // A bracket reaches 30 pt from its corner along both edges.
        let onLeftBracket = point.x <= area.minX + Self.bracketLength
        let onRightBracket = point.x >= area.maxX - Self.bracketLength
        let onBottomBracket = point.y <= area.minY + Self.bracketLength
        let onTopBracket = point.y >= area.maxY - Self.bracketLength
        if (nearLeft && onBottomBracket) || (nearBottom && onLeftBracket) { return .grip(.bottomLeft) }
        if (nearRight && onBottomBracket) || (nearBottom && onRightBracket) { return .grip(.bottomRight) }
        if (nearLeft && onTopBracket) || (nearTop && onLeftBracket) { return .grip(.topLeft) }
        if (nearRight && onTopBracket) || (nearTop && onRightBracket) { return .grip(.topRight) }
        if nearLeft { return .grip(.left) }
        if nearRight { return .grip(.right) }
        if nearBottom { return .grip(.bottom) }
        if nearTop { return .grip(.top) }
        return area.contains(point) ? .inside : .outside
    }

    mutating func press(at point: CGPoint) {
        let point = Self.whole(point)
        press = (point, hit(point), area)
    }

    /// - Parameter keepRatio: Shift is down; resizing keeps the ratio the area had at the press.
    mutating func drag(to point: CGPoint, keepRatio: Bool) {
        guard let press else { return }
        let point = Self.whole(point)
        switch (press.hit, press.start) {
        case (.inside, let start?):
            area = moved(start, by: point.x - press.point.x, point.y - press.point.y)
        case (.grip(let grip), let start?):
            let delta = resizeDelta(start, grip: grip, from: press.point, to: point)
            area =
                keepRatio
                ? resizedKeepingRatio(start, grip: grip, by: delta)
                : resized(start, grip: grip, by: delta)
        default:
            area = drawn(from: press.point, to: point)
        }
    }

    mutating func release() {
        press = nil
    }

    // MARK: Keys

    /// The first area without a pointer: half the display each way, in its middle.
    mutating func makeFirst() {
        guard press == nil, area == nil else { return }
        let size = CGSize(
            width: max(Self.minSide, (bounds.width / 2).rounded()),
            height: max(Self.minSide, (bounds.height / 2).rounded()))
        area = CGRect(
            x: (bounds.midX - size.width / 2).rounded(.down), y: (bounds.midY - size.height / 2).rounded(.down),
            width: size.width, height: size.height)
    }

    /// Arrow keys move the area: 1 pt, or 10 pt with Shift.
    /// Ignored during a drag, which rebuilds the area from where the press began.
    mutating func nudge(_ key: ArrowKey, by step: CGFloat) {
        guard press == nil, let start = area else { return }
        let (dx, dy): (CGFloat, CGFloat) =
            switch key {
            case .left: (-step, 0)
            case .right: (step, 0)
            case .up: (0, step)
            case .down: (0, -step)
            }
        area = moved(start, by: dx, dy)
    }

    /// Option-arrow keys grow or shrink the right or bottom edge: by 1 pt, or 10 pt with Shift.
    mutating func resize(_ key: ArrowKey, by step: CGFloat) {
        guard press == nil, let start = area else { return }
        let (grip, delta): (AreaGrip, CGPoint) =
            switch key {
            case .left: (.right, CGPoint(x: -step, y: 0))
            case .right: (.right, CGPoint(x: step, y: 0))
            case .up: (.bottom, CGPoint(x: 0, y: step))
            case .down: (.bottom, CGPoint(x: 0, y: -step))
            }
        area = resized(start, grip: grip, by: delta)
    }

    // MARK: Geometry

    private func drawn(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        let (minX, maxX) = Self.span(
            fixed: anchor.x, moving: point.x, side: point.x < anchor.x ? -1 : 1, in: bounds.minX...bounds.maxX)
        let (minY, maxY) = Self.span(
            fixed: anchor.y, moving: point.y, side: point.y < anchor.y ? -1 : 1, in: bounds.minY...bounds.maxY)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func moved(_ start: CGRect, by dx: CGFloat, _ dy: CGFloat) -> CGRect {
        var rect = start.offsetBy(dx: dx, dy: dy)
        rect.origin.x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        return rect
    }

    /// How far a grip has been dragged. An edge can be grabbed a few points outside it, so with
    /// the pointer at the display's edge it goes all the way there instead of stopping short.
    private func resizeDelta(_ start: CGRect, grip: AreaGrip, from press: CGPoint, to point: CGPoint) -> CGPoint {
        var delta = CGPoint(x: point.x - press.x, y: point.y - press.y)
        if grip.xSide < 0, point.x <= bounds.minX { delta.x = min(delta.x, bounds.minX - start.minX) }
        if grip.xSide > 0, point.x >= bounds.maxX { delta.x = max(delta.x, bounds.maxX - start.maxX) }
        if grip.ySide < 0, point.y <= bounds.minY { delta.y = min(delta.y, bounds.minY - start.minY) }
        if grip.ySide > 0, point.y >= bounds.maxY { delta.y = max(delta.y, bounds.maxY - start.maxY) }
        return delta
    }

    private func resized(_ start: CGRect, grip: AreaGrip, by delta: CGPoint) -> CGRect {
        var (minX, maxX, minY, maxY) = (start.minX, start.maxX, start.minY, start.maxY)
        if grip.xSide != 0 {
            let fixed = grip.xSide < 0 ? maxX : minX
            let edge = (grip.xSide < 0 ? minX : maxX) + delta.x
            (minX, maxX) = Self.span(fixed: fixed, moving: edge, side: grip.xSide, in: bounds.minX...bounds.maxX)
        }
        if grip.ySide != 0 {
            let fixed = grip.ySide < 0 ? maxY : minY
            let edge = (grip.ySide < 0 ? minY : maxY) + delta.y
            (minY, maxY) = Self.span(fixed: fixed, moving: edge, side: grip.ySide, in: bounds.minY...bounds.maxY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Resizing with Shift. Corners keep the opposite corner; an edge grows the other two
    /// edges about their middle.
    private func resizedKeepingRatio(_ start: CGRect, grip: AreaGrip, by delta: CGPoint) -> CGRect {
        let ratio = start.width / start.height
        // Dragged onto or past the opposite side, the area stops at its smallest size below.
        var width = max(1, start.width + delta.x * CGFloat(grip.xSide))
        var height = max(1, start.height + delta.y * CGFloat(grip.ySide))
        switch (grip.xSide, grip.ySide) {
        case (0, _): width = height * ratio
        case (_, 0): height = width / ratio
        default: if width / ratio >= height { height = width / ratio } else { width = height * ratio }
        }
        // Room on each axis, measured from the sides that stay put.
        let roomX: CGFloat =
            switch grip.xSide {
            case -1: start.maxX - bounds.minX
            case 1: bounds.maxX - start.minX
            default: bounds.width
            }
        let roomY: CGFloat =
            switch grip.ySide {
            case -1: start.maxY - bounds.minY
            case 1: bounds.maxY - start.minY
            default: bounds.height
            }
        let shrink = min(1, roomX / width, roomY / height)
        width *= shrink
        height *= shrink
        let grow = max(1, Self.minSide / width, Self.minSide / height)
        width = (width * grow).rounded()
        height = (height * grow).rounded()
        let x: CGFloat =
            switch grip.xSide {
            case -1: start.maxX - width
            case 1: start.minX
            default: (start.midX - width / 2).rounded()
            }
        let y: CGFloat =
            switch grip.ySide {
            case -1: start.maxY - height
            case 1: start.minY
            default: (start.midY - height / 2).rounded()
            }
        var rect = CGRect(x: x, y: y, width: width, height: height)
        rect.origin.x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        return rect
    }

    /// One axis of a draw or resize. `fixed` stays put and `moving` follows the pointer on
    /// `side` of it, stopping at the minimum size rather than crossing over.
    private static func span(
        fixed: CGFloat, moving: CGFloat, side: Int, in limit: ClosedRange<CGFloat>
    ) -> (CGFloat, CGFloat) {
        let moving = min(max(moving, limit.lowerBound), limit.upperBound)
        if side > 0 {
            let upper = max(moving, fixed + minSide)
            return upper > limit.upperBound ? (limit.upperBound - minSide, limit.upperBound) : (fixed, upper)
        }
        let lower = min(moving, fixed - minSide)
        return lower < limit.lowerBound ? (limit.lowerBound, limit.lowerBound + minSide) : (lower, fixed)
    }

    private static func whole(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x.rounded(), y: point.y.rounded())
    }

    // MARK: Size tag

    /// The size the recording is encoded at: the area in pixels, rounded down to even numbers.
    static func encodedSize(_ size: CGSize, scale: CGFloat) -> PixelSize {
        precondition(scale.isFinite && scale > 0, "A display's backing scale is a positive number")
        let even = { (points: CGFloat) in Int((points * scale / 2).rounded(.down)) * 2 }
        return PixelSize(width: even(size.width), height: even(size.height))
    }

    /// The encoded size in points, which is what the tag and the toolbar readout show.
    static func shownSize(_ size: CGSize, scale: CGFloat) -> AreaSize {
        let pixels = encodedSize(size, scale: scale)
        return AreaSize(width: Int(CGFloat(pixels.width) / scale), height: Int(CGFloat(pixels.height) / scale))
    }

    /// The size tag: `936 × 536  @2×`, points first, then the backing scale.
    static func tag(for size: CGSize, scale: CGFloat) -> String {
        let shown = shownSize(size, scale: scale)
        let scaleText = scale == scale.rounded() ? String(Int(scale)) : String(format: "%.1f", Double(scale))
        return "\(shown.width) × \(shown.height)  @\(scaleText)×"
    }

    /// What VoiceOver reads: the size, and the place counted from the display's top left corner.
    func accessibilityValue(scale: CGFloat) -> String {
        guard let area else { return "No area chosen" }
        let shown = Self.shownSize(area.size, scale: scale)
        let (left, top) = (Int((area.minX - bounds.minX).rounded()), Int((bounds.maxY - area.maxY).rounded()))
        return "\(shown.width) by \(shown.height) points, \(left) from the left, \(top) from the top"
    }

    /// The size tag's frame. It hangs under the bottom-left bracket; where that would leave
    /// the display it sits above the top-left bracket, and where neither fits, inside the area
    /// 10 pt in from its bottom-left corner. It never runs past the display's sides.
    func tagFrame(for area: CGRect, tagSize: CGSize) -> CGRect {
        let offset = Self.bracketBand + Self.tagGap
        var origin: CGPoint
        if area.minY - bounds.minY >= offset + tagSize.height {
            origin = CGPoint(x: area.minX - Self.bracketBand, y: area.minY - offset - tagSize.height)
        } else if area.maxY + offset + tagSize.height <= bounds.maxY {
            origin = CGPoint(x: area.minX - Self.bracketBand, y: area.maxY + offset)
        } else {
            origin = CGPoint(x: area.minX + offset, y: area.minY + offset)
        }
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - tagSize.width)
        return CGRect(origin: origin, size: tagSize)
    }

    /// Which sides draw their bracket arms inside the area instead of outside: those within
    /// the bracket band of the display's edge, so the brackets stay on screen.
    func bracketsInside(_ area: CGRect) -> BracketSides {
        BracketSides(
            left: area.minX - bounds.minX < Self.bracketBand, right: bounds.maxX - area.maxX < Self.bracketBand,
            bottom: area.minY - bounds.minY < Self.bracketBand, top: bounds.maxY - area.maxY < Self.bracketBand)
    }
}

extension AreaSelection {
    /// The two arms of the bracket at each corner, in the band just outside the area, or just
    /// inside on the sides named. A corner outside `display` has none.
    static func bracketArms(
        around area: CGRect, inside: BracketSides = .none, on display: CGRect = .infinite
    ) -> [CGRect] {
        // Each corner with the direction pointing into the area.
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: area.minX, y: area.minY), 1, 1), (CGPoint(x: area.maxX, y: area.minY), -1, 1),
            (CGPoint(x: area.minX, y: area.maxY), 1, -1), (CGPoint(x: area.maxX, y: area.maxY), -1, -1),
        ]
        return corners.flatMap { corner, inwardX, inwardY -> [CGRect] in
            guard corner.x >= display.minX, corner.x <= display.maxX, corner.y >= display.minY,
                corner.y <= display.maxY
            else { return [] }
            let xInside = inwardX > 0 ? inside.left : inside.right
            let yInside = inwardY > 0 ? inside.bottom : inside.top
            // Where each band starts: at the edge when inside, a band's width out when outside.
            let x0 = xInside ? corner.x : corner.x - inwardX * bracketBand
            let y0 = yInside ? corner.y : corner.y - inwardY * bracketBand
            return [
                rect(x0, corner.x + inwardX * bracketLength, y0, y0 + inwardY * bracketBand),
                rect(x0, x0 + inwardX * bracketBand, y0, corner.y + inwardY * bracketLength),
            ]
        }
    }

    /// The rectangle between two x and two y values, in either order.
    private static func rect(_ x0: CGFloat, _ x1: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// A window's frame relative to a display. The window list gives bounds
    /// with the origin at the top left of the main display, y down; AppKit and the picker
    /// put it at the bottom left, y up.
    static func localFrame(windowBounds: CGRect, display: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: windowBounds.minX - display.minX, y: mainDisplayHeight - windowBounds.maxY - display.minY,
            width: windowBounds.width, height: windowBounds.height)
    }
}

struct BracketSides: Equatable, Sendable {
    var left, right, bottom, top: Bool
    static let none = BracketSides(left: false, right: false, bottom: false, top: false)
}

/// A size in pixels, as the recording is encoded. The toolbar never shows it: it shows
/// `AreaSize`, in points.
struct PixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
}

/// The last confirmed area on each display, keyed by the display's UUID, in points
/// relative to that display.
struct AreaMemory {
    static let key = "recorder.areas"
    let defaults: UserDefaults

    func area(forDisplay id: String) -> CGRect? {
        guard let values = defaults.dictionary(forKey: Self.key)?[id] as? [Double], values.count == 4,
            values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0
        else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    func save(_ area: CGRect, forDisplay id: String) {
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[id] = [area.minX, area.minY, area.width, area.height].map(Double.init)
        defaults.set(all, forKey: Self.key)
    }
}

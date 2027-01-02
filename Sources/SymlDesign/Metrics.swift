/// A text style. Sizes are in points.
public struct TypeStyle: Hashable, Sendable {
    public enum Family: Sendable { case sans, mono }

    public var family: Family
    public var size: Double
    public var lineHeight: Double
    /// 100 to 900, as in CSS.
    public var weight: Int
    /// Extra space between letters, in points.
    public var tracking: Double = 0
    /// Edge labels are always set in capitals.
    public var uppercase = false

    public init(
        family: Family, size: Double, lineHeight: Double, weight: Int, tracking: Double = 0, uppercase: Bool = false
    ) {
        self.family = family
        self.size = size
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
        self.uppercase = uppercase
    }
}

/// Schibsted Grotesk for words, Martian Mono for numbers and edge labels.
public enum Typography {
    public static let display = TypeStyle(family: .sans, size: 40, lineHeight: 40, weight: 900, tracking: -1.2)
    public static let title = TypeStyle(family: .sans, size: 17, lineHeight: 22, weight: 700)
    public static let body = TypeStyle(family: .sans, size: 14, lineHeight: 20, weight: 400)
    public static let bodyStrong = TypeStyle(family: .sans, size: 14, lineHeight: 20, weight: 700)
    public static let label = TypeStyle(family: .sans, size: 13, lineHeight: 18, weight: 500)
    /// Mode names under toolbar icons.
    public static let toolbar = TypeStyle(family: .sans, size: 12, lineHeight: 16, weight: 500)

    /// The recording strip's counter.
    public static let timecodeLarge = TypeStyle(family: .mono, size: 16, lineHeight: 20, weight: 600)
    public static let timecode = TypeStyle(family: .mono, size: 14, lineHeight: 18, weight: 600)
    public static let mono = TypeStyle(family: .mono, size: 12, lineHeight: 16, weight: 400)
    /// Section labels, like the edge code printed on film. Never for sentences.
    public static let edge = TypeStyle(
        family: .mono, size: 10, lineHeight: 14, weight: 600, tracking: 1.6, uppercase: true)
    /// Size and zoom tags on marker fills.
    public static let tag = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600, tracking: 0.4)
}

/// Spacing steps, in points.
public enum Spacing {
    public static let s1 = 4.0
    public static let s2 = 8.0
    public static let s3 = 12.0
    public static let s4 = 16.0
    public static let s5 = 20.0
    public static let s6 = 24.0
    public static let s8 = 32.0
    public static let s12 = 48.0
}

/// Corner radii, in points. Named so it never clashes with SwiftUI's `Shape`.
public enum Corners {
    /// Controls, buttons and clips are square-cornered, like cut stock.
    public static let none = 0.0
    /// Only the floating toolbar's outer corners.
    public static let hairline = 2.0
}

/// Stroke widths, in points.
public enum Strokes {
    public static let hair = 1.0
    /// A hairline with Increase Contrast on.
    public static let hairIncreased = 1.5
    public static let icon = 1.75
    /// The marker box. Area brackets on the desktop use `markOverlay`.
    public static let mark = 2.5
    public static let markOverlay = 4.0
    /// The keyboard focus box, drawn `focusOffset` outside the part.
    public static let focus = 2.0
    public static let focusOffset = 2.0
}

/// A drop shadow. Offsets and blur are in points.
public struct Shadow: Hashable, Sendable {
    public var color: DesignColor
    public var opacity: Double
    public var x: Double
    public var y: Double
    /// The CSS blur length, as the design gives it.
    public var blur: Double

    /// The radius SwiftUI's `shadow(radius:)` and `CALayer.shadowRadius` take: about half
    /// the CSS blur.
    public var radius: Double { blur / 2 }
}

public enum Elevation {
    /// The floating toolbar and recording strip over the desktop, with a 1 pt inner
    /// top edge in `Palette.bench600`.
    public static let float = Shadow(color: DesignColor(hex: 0x000000), opacity: 0.45, x: 0, y: 20, blur: 40)
    public static let floatTopEdge = Palette.bench600
}

/// Durations in seconds and the clamp curve: fast start, hard stop, no overshoot.
public enum Motion {
    /// Mode box, marker box, segment selection.
    public static let clamp = 0.140
    /// Toolbar folding into the recording strip and back.
    public static let fold = 0.180
    /// Hover and pressed colour changes.
    public static let fade = 0.090
    /// Toolbar hides: fade only.
    public static let hide = 0.100

    /// Control points of cubic-bezier(0.2, 0, 0, 1).
    public static let clampCurve = (x1: 0.2, y1: 0.0, x2: 0.0, y2: 1.0)
    /// Where a spring is needed: critically damped, so it settles without a bounce.
    public static let clampSpring = (stiffness: 900.0, damping: 60.0)
}

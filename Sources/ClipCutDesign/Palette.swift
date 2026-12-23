import Foundation

/// An sRGB colour from the design system, 8 bits a channel.
public struct DesignColor: Hashable, Sendable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(hex: UInt32) {
        red = UInt8((hex >> 16) & 0xFF)
        green = UInt8((hex >> 8) & 0xFF)
        blue = UInt8(hex & 0xFF)
    }

    public var hex: UInt32 { UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue) }

    public var description: String {
        let digits = String(hex, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// WCAG 2 relative luminance, from 0 for black to 1 for white.
    public var relativeLuminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio between two colours, from 1 to 21.
    public func contrast(with other: DesignColor) -> Double {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// ClipCut's colours. The bench ramp is the ground, acetate is text, marker means
/// chosen and splice means recording or cut.
public enum Palette {
    /// The preview stage behind the composed frame.
    public static let bench000 = DesignColor(hex: 0x121309)
    /// Window ground.
    public static let bench100 = DesignColor(hex: 0x15160F)
    /// Timeline well and other recessed areas.
    public static let bench200 = DesignColor(hex: 0x1A1B13)
    /// Raised surfaces: the recording toolbar and strip.
    public static let bench300 = DesignColor(hex: 0x1E2017)
    /// Blocks and pressed controls.
    public static let bench400 = DesignColor(hex: 0x282B1F)
    /// Section rules inside a surface; the toolbar's perforations.
    public static let bench500 = DesignColor(hex: 0x2C2F22)
    /// Decorative dividers. Never the only edge of a control.
    public static let bench600 = DesignColor(hex: 0x3A3D2E)
    /// Control edges and grips.
    public static let bench700 = DesignColor(hex: 0x767962)

    public static let acetate400 = DesignColor(hex: 0xA9A58C)
    public static let acetate600 = DesignColor(hex: 0xC9C4AE)
    public static let acetate800 = DesignColor(hex: 0xEBE6D3)

    /// Selected or zoomed. Never decoration, never keyboard focus.
    public static let marker = DesignColor(hex: 0xF4C430)
    /// Text on marker, and the keyline around marker strokes over screen content.
    public static let markerInk = DesignColor(hex: 0x15160F)
    /// Recording and cuts.
    public static let splice = DesignColor(hex: 0xF3634B)
    /// Text and glyphs on splice fills, always at full strength.
    public static let spliceInk = DesignColor(hex: 0x15160F)

    public static let text = acetate800
    public static let textSecondary = acetate600
    public static let textMuted = acetate400
    /// The 1 px edge of a control.
    public static let border = bench700
    /// Hairline rules between groups. Decorative only.
    public static let divider = bench600
    /// Borders and dividers with Increase Contrast on.
    public static let edgeIncreased = acetate400
    public static let edgeIncreasedDisabled = bench700
    /// Keyboard focus: the box shape, 2 px, outside the part.
    public static let focus = acetate800
    public static let selection = marker
    public static let record = splice
}

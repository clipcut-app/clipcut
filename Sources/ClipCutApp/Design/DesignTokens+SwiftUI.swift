import AppKit
import ClipCutDesign
import SwiftUI

extension Color {
    init(_ color: DesignColor, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double(color.red) / 255,
            green: Double(color.green) / 255,
            blue: Double(color.blue) / 255,
            opacity: opacity)
    }
}

/// Where a type style's face comes from: the bundled design font when it is registered,
/// otherwise the system face of the same kind, so numbers stay fixed-pitch.
enum FontFace: Equatable {
    case design(DesignFonts.Face)
    case system(Font.Design)

    static func resolve(_ family: TypeStyle.Family, isAvailable: (String) -> Bool = Self.isInstalled) -> FontFace {
        switch family {
        case .sans: isAvailable(DesignFonts.sans.postScriptName) ? .design(DesignFonts.sans) : .system(.default)
        case .mono: isAvailable(DesignFonts.mono.postScriptName) ? .design(DesignFonts.mono) : .system(.monospaced)
        }
    }

    static func isInstalled(_ name: String) -> Bool {
        _ = DesignFonts.bundled
        return NSFont(name: name, size: 12) != nil
    }
}

extension Font {
    /// The design system's face for a style, or the matching system face when the
    /// design fonts are not registered.
    init(_ style: TypeStyle) {
        if case .design(let face) = FontFace.resolve(style.family),
            let font = DesignFonts.font(face, size: style.size, weight: style.weight)
        {
            self = Font(font as CTFont)
            return
        }
        let design: Font.Design = style.family == .mono ? .monospaced : .default
        self = Font.system(size: style.size, weight: Font.Weight(cssWeight: style.weight), design: design)
    }
}

extension Font.Weight {
    init(cssWeight: Int) {
        self =
            switch cssWeight {
            case ..<150: .ultraLight
            case ..<250: .thin
            case ..<350: .light
            case ..<450: .regular
            case ..<550: .medium
            case ..<650: .semibold
            case ..<750: .bold
            case ..<850: .heavy
            default: .black
            }
    }
}

extension View {
    /// Sets text in a design-system style: face, weight, tracking and capitals.
    func textStyle(_ style: TypeStyle) -> some View {
        font(Font(style))
            .tracking(style.tracking)
            .textCase(style.uppercase ? .uppercase : nil)
    }
}

extension Animation {
    /// The clamp move: fast start, hard stop, no overshoot.
    static func clamp(duration: Double = Motion.clamp) -> Animation {
        let curve = Motion.clampCurve
        return .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: duration)
    }
}

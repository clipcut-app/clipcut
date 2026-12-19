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

/// Where a type style's face comes from: the design font when it is installed or
/// bundled, otherwise the system face of the same kind, so numbers stay fixed-pitch.
enum FontFace: Equatable {
    case named(String)
    case system(Font.Design)

    static func resolve(_ family: TypeStyle.Family, isAvailable: (String) -> Bool = Self.isInstalled) -> FontFace {
        switch family {
        case .sans: isAvailable(sansName) ? .named(sansName) : .system(.default)
        case .mono: isAvailable(monoName) ? .named(monoName) : .system(.monospaced)
        }
    }

    static let sansName = "Schibsted Grotesk"
    static let monoName = "Martian Mono"

    static func isInstalled(_ name: String) -> Bool { NSFont(name: name, size: 12) != nil }
}

extension Font {
    /// The design system's face for a style, or the matching system face until the fonts
    /// are bundled with the app.
    init(_ style: TypeStyle) {
        let weight = Font.Weight(cssWeight: style.weight)
        self =
            switch FontFace.resolve(style.family) {
            case .named(let name): Font.custom(name, fixedSize: style.size).weight(weight)
            case .system(let design): Font.system(size: style.size, weight: weight, design: design)
            }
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

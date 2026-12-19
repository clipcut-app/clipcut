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

extension Font {
    /// The design system's face for a style. Until the fonts are bundled with the app,
    /// macOS substitutes its own sans and mono faces at the same size and weight.
    init(_ style: TypeStyle) {
        let name =
            switch style.family {
            case .sans: "Schibsted Grotesk"
            case .mono: "Martian Mono"
            }
        self = Font.custom(name, fixedSize: style.size).weight(Font.Weight(cssWeight: style.weight))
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

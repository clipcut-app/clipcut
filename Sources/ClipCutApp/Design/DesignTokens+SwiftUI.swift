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

extension NSColor {
    convenience init(_ color: DesignColor, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255,
            alpha: alpha)
    }
}

extension CAMediaTimingFunction {
    /// The design's clamp curve, for AppKit animations.
    @MainActor static let clamp: CAMediaTimingFunction = {
        let curve = Motion.clampCurve
        return CAMediaTimingFunction(
            controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2))
    }()
}

extension Font {
    /// The design system's face for a style, from the fonts bundled with the app.
    init(_ style: TypeStyle) {
        self = DesignFonts.swiftUIFont(for: style)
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

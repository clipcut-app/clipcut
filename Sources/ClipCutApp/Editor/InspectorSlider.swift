import ClipCutCore
import Foundation

/// The inspector's sliders, and the one for the selected zoom's level: what each shows for a
/// project, and the edit that sets it.
///
/// A slider counts in the units people read. Padding and corners are whole pixels on a
/// frame 450 px tall (`Style.referenceSize`), and the project keeps them as fractions.
enum InspectorSlider: CaseIterable, Sendable {
    case padding, corners, cursorSize, level

    /// What the slider can set. A project may hold more: up to 128 px of padding, and a cursor
    /// from 0.5× to 4×.
    var range: ClosedRange<Double> {
        switch self {
        case .padding: 0...64
        case .corners: 0...32
        case .cursorSize: 1...3
        // A zoom at 1× would be none.
        case .level: 1.1...4
        }
    }

    /// The values at the ends of the ruler, which the thumb may stop short of.
    private var ruler: ClosedRange<Double> { self == .level ? 1...4 : range }

    var step: Double {
        switch self {
        case .padding, .corners: 1
        case .cursorSize: 0.25
        case .level: 0.1
        }
    }

    /// It counts in times, and the project has the same number.
    private var isTimes: Bool { self == .cursorSize || self == .level }

    var standard: Double {
        switch self {
        case .padding: 12
        case .corners: 10
        case .cursorSize: 1
        case .level: ZoomRules.standardLevel
        }
    }

    // MARK: The project

    /// The project's own number. A level is that of `zoom`.
    func stored(in project: Project, zoom: ZoomRegion? = nil) -> Double {
        switch self {
        case .padding: project.style.padding
        case .corners: project.style.cornerRadius
        case .cursorSize: project.cursor.scale
        case .level: zoom?.scale ?? standard
        }
    }

    /// `stored` as the slider shows it. A size set outside the app, or by an older version of
    /// it, may be out of range.
    func value(ofStored stored: Double) -> Double {
        isTimes ? stored : (stored * Style.referenceSize).rounded()
    }

    func stored(ofValue value: Double) -> Double {
        isTimes ? value : value / Style.referenceSize
    }

    func command(stored: Double, zoom: ZoomRegion? = nil) -> EditCommand {
        switch self {
        case .padding: .setPadding(stored)
        case .corners: .setCornerRadius(stored)
        case .cursorSize: .setCursorScale(stored)
        case .level: .setZoomScale(id: zoom?.id ?? "", scale: stored)
        }
    }

    // MARK: The ruler

    /// How far along the ruler `value` is, from 0 to 1. Beyond the range it is at the
    /// nearest end.
    func fraction(of value: Double) -> Double {
        let along = (value - ruler.lowerBound) / (ruler.upperBound - ruler.lowerBound)
        return min(max(along, 0), 1)
    }

    /// The value at `x` on a ruler `width` points wide: the nearest step, or the default
    /// within 3 pt of its tick.
    func value(atX x: Double, width: Double) -> Double {
        if abs(x - fraction(of: standard) * width) < 3 { return standard }
        return nearestStep(toX: x, width: width)
    }

    func nearestStep(toX x: Double, width: Double) -> Double {
        guard width > 0, x.isFinite else { return range.lowerBound }
        return nearestStep(to: ruler.lowerBound + x / width * (ruler.upperBound - ruler.lowerBound))
    }

    /// The step nearest to `value`, inside the range.
    func nearestStep(to value: Double) -> Double {
        let inside = min(max(value, range.lowerBound), range.upperBound)
        let value = range.lowerBound + ((inside - range.lowerBound) / step).rounded() * step
        // Tenths added up are a hair off: 1.3 is one number, however it was reached.
        return (value * 100).rounded() / 100
    }

    /// `steps` steps up or down from `value`, inside the range. From between two steps,
    /// the first goes only as far as the next one: 1.1× goes up to 1.25×. From beyond an
    /// end, the first goes to that end: 4× goes down to 3×. A value beyond the end it is
    /// moved towards stays, so more never makes it less.
    func value(_ value: Double, movedBy steps: Int) -> Double {
        guard steps > 0 ? value < range.upperBound : value > range.lowerBound else { return value }
        let near = min(max(value, range.lowerBound - step), range.upperBound + step)
        let at = (near - range.lowerBound) / step
        let from = steps > 0 ? (at + 1e-6).rounded(.down) : (at - 1e-6).rounded(.up)
        return nearestStep(to: range.lowerBound + (from + Double(steps)) * step)
    }

    // MARK: Text

    /// `12 px`, `1.25×`.
    func text(_ value: Double) -> String {
        isTimes ? "\(Self.number(value))×" : "\(Self.number(value)) px"
    }

    /// As VoiceOver reads it: `12 pixels`, `1.25 times`.
    func spoken(_ value: Double) -> String {
        guard !isTimes else { return "\(Self.number(value)) times" }
        return "\(Self.number(value)) pixel\(value == 1 ? "" : "s")"
    }

    /// The number alone, for typing over: `12`, `1.25`.
    static func number(_ value: Double) -> String {
        let hundredths = (value * 100).rounded() / 100
        return hundredths == hundredths.rounded() ? String(Int(hundredths)) : String(hundredths)
    }

    /// The value typed as `text`, at the nearest step inside the range. The unit may be
    /// typed too, and a comma stands for the point. Nil when it is not a number.
    func value(typed text: String) -> Double? {
        var digits = text.trimmingCharacters(in: .whitespaces).lowercased()
        for unit in isTimes ? ["×", "x"] : ["px"] where digits.hasSuffix(unit) {
            digits = String(digits.dropLast(unit.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        digits = digits.replacingOccurrences(of: ",", with: ".")
        // `Double` also reads `inf`, `nan`, `0x10` and `1e3`, which nobody means here.
        guard digits.allSatisfy({ $0.isASCII && ($0.isNumber || ".+-".contains($0)) }), let value = Double(digits)
        else { return nil }
        return nearestStep(to: value)
    }
}

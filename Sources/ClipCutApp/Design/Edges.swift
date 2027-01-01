import ClipCutDesign
import SwiftUI

extension ColorSchemeContrast {
    /// How wide a hairline is: wider with Increase Contrast.
    var hairline: Double { self == .increased ? Strokes.hairIncreased : Strokes.hair }

    /// What a border or a divider is drawn in: lighter with Increase Contrast. A disabled
    /// control's edge then matches its label, so it still looks disabled.
    func edge(_ color: DesignColor, isEnabled: Bool = true) -> DesignColor {
        guard self == .increased else { return color }
        return isEnabled ? Palette.edgeIncreased : Palette.edgeIncreasedDisabled
    }

    /// The stripes over film that was trimmed off.
    var hatching: DesignColor { self == .increased ? Palette.bench700 : Palette.bench500 }

    /// What the editor's timeline and inspector dim to while they take no input.
    var heldOpacity: Double { self == .increased ? 0.25 : 0.4 }
}

/// The hairline box just inside a control's own edge. Without a colour of its own it is the
/// border's, or the divider's on a disabled control.
struct EdgeBox: View {
    var color: DesignColor?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let usual = color ?? (isEnabled ? Palette.border : Palette.divider)
        Rectangle().strokeBorder(Color(contrast.edge(usual, isEnabled: isEnabled)), lineWidth: contrast.hairline)
    }
}

/// The upright rule between two groups. It takes one point of the row at either width, so
/// Increase Contrast moves nothing.
struct GroupRule: View {
    let height: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color.clear.frame(width: Strokes.hair, height: height)
            .overlay(alignment: .leading) {
                Color(contrast.edge(Palette.divider)).frame(width: contrast.hairline)
            }
            .allowsHitTesting(false)
    }
}

/// The level rule between two rows. As `GroupRule`, it takes one point at either width.
struct RowRule: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color.clear.frame(height: Strokes.hair)
            .overlay(alignment: .top) {
                Color(contrast.edge(Palette.divider)).frame(height: contrast.hairline)
            }
            .allowsHitTesting(false)
    }
}

/// The light edge along the top of a floating surface.
struct FloatTopEdge: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color(contrast.edge(Elevation.floatTopEdge)).frame(height: contrast.hairline)
    }
}

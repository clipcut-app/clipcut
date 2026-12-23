import ClipCutDesign
import SwiftUI

extension ColorSchemeContrast {
    /// How wide a hairline is: wider with Increase Contrast.
    var hairline: Double { self == .increased ? Strokes.hairIncreased : Strokes.hair }

    /// What a border or a divider is drawn in: one lighter colour for all with Increase Contrast.
    func edge(_ color: DesignColor) -> DesignColor { self == .increased ? Palette.edgeIncreased : color }
}

/// The hairline box around a control.
struct EdgeBox: View {
    var color = Palette.border
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle().strokeBorder(Color(contrast.edge(color)), lineWidth: contrast.hairline)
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
    }
}

/// The light edge along the top of a floating surface.
struct FloatTopEdge: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color(contrast.edge(Elevation.floatTopEdge)).frame(height: contrast.hairline)
    }
}

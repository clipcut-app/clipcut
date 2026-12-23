import AppKit
import ClipCutDesign

/// The opaque plate a picker's words sit on, so they read over any desktop.
@MainActor
enum PickerPlate {
    /// Between two lines.
    static let lineGap = Spacing.s1

    static func line(_ text: String, _ style: TypeStyle) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: DesignFonts.appKitFont(for: style), .foregroundColor: NSColor(Palette.text),
                .kern: style.tracking,
            ])
    }

    static func size(for lines: [NSAttributedString]) -> CGSize {
        let sizes = lines.map { $0.size() }
        let height = sizes.map(\.height).reduce(0, +) + lineGap * CGFloat(max(0, lines.count - 1))
        return CGSize(
            width: ((sizes.map(\.width).max() ?? 0) + Spacing.s4 * 2).rounded(.up),
            height: (height + Spacing.s3 * 2).rounded(.up))
    }

    /// Draws the plate and its centred lines, the first at the top. The view is not flipped.
    static func draw(_ lines: [NSAttributedString], in plate: CGRect) {
        NSColor(Palette.bench300).setFill()
        plate.fill()
        // Increase Contrast moves dividers to acetate-400 and widens them.
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let width = contrast ? Strokes.hairIncreased : Strokes.hair
        NSColor(contrast ? Palette.edgeIncreased : Palette.divider).setStroke()
        let edge = NSBezierPath(rect: plate.insetBy(dx: width / 2, dy: width / 2))
        edge.lineWidth = width
        edge.stroke()
        var top = plate.maxY - Spacing.s3
        for line in lines {
            let size = line.size()
            line.draw(at: CGPoint(x: (plate.midX - size.width / 2).rounded(), y: top - size.height))
            top -= size.height + lineGap
        }
    }
}

import ClipCutDesign
import SwiftUI

/// The toolbar's icons and ornaments, drawn from the design system's 24 pt grid with
/// square caps and mitre joins.
struct ToolbarIcon: View {
    enum Glyph { case display, window, area, close, settings, recordDiamond, grip, stop, chevron }

    let glyph: Glyph
    var size: CGFloat = 24

    var body: some View {
        Canvas { context, canvasSize in
            context.scaleBy(x: canvasSize.width / 24, y: canvasSize.height / 24)
            Self.draw(glyph, in: context)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func draw(_ glyph: Glyph, in context: GraphicsContext) {
        func stroke(_ points: [[CGPoint]], color: DesignColor = Palette.acetate800, width: Double = Strokes.icon) {
            var path = Path()
            for line in points { path.addLines(line) }
            context.stroke(
                path, with: .color(Color(color)),
                style: StrokeStyle(lineWidth: width, lineCap: .square, lineJoin: .miter))
        }
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [CGPoint] {
            [p(x, y), p(x + w, y), p(x + w, y + h), p(x, y + h), p(x, y)]
        }

        switch glyph {
        case .display:
            stroke([box(3, 4, 18, 12), [p(12, 16), p(12, 20)], [p(8, 20), p(16, 20)]])
            stroke([[p(3, 7), p(5, 7)], [p(3, 10), p(5, 10)], [p(3, 13), p(5, 13)]], width: 1.25)
        case .window:
            stroke([box(3, 5, 18, 14), [p(3, 9.5), p(21, 9.5)]])
            stroke([[p(6, 7.2), p(7, 7.2)]], width: 1.5)
        case .area:
            stroke([
                [p(3, 8), p(3, 4), p(8, 4)], [p(16, 4), p(21, 4), p(21, 8)],
                [p(21, 16), p(21, 20), p(16, 20)], [p(8, 20), p(3, 20), p(3, 16)],
            ])
            stroke([[p(10, 14), p(14, 10)]], color: Palette.marker)
        case .close:
            stroke([[p(6, 6), p(18, 18)], [p(18, 6), p(6, 18)]])
        case .settings:
            // A cog with six straight teeth.
            var cog = Path()
            cog.addLines([
                p(9.7, 5.49), p(10.3, 2.55), p(13.7, 2.55), p(14.3, 5.49),
                p(16.48, 6.76), p(19.33, 5.8), p(21.03, 8.75), p(18.78, 10.74),
                p(18.78, 13.26), p(21.03, 15.25), p(19.33, 18.2), p(16.48, 17.24),
                p(14.3, 18.51), p(13.7, 21.45), p(10.3, 21.45), p(9.7, 18.51),
                p(7.52, 17.24), p(4.67, 18.2), p(2.97, 15.25), p(5.22, 13.26),
                p(5.22, 10.74), p(2.97, 8.75), p(4.67, 5.8), p(7.52, 6.76),
            ])
            cog.closeSubpath()
            cog.addEllipse(in: CGRect(x: 9.1, y: 9.1, width: 5.8, height: 5.8))
            context.stroke(
                cog, with: .color(Color(Palette.acetate800)),
                style: StrokeStyle(lineWidth: Strokes.icon, lineJoin: .miter))
        case .chevron:
            stroke([[p(7, 10), p(12, 15), p(17, 10)]], color: Palette.acetate600)
        case .recordDiamond:
            // An 8 pt square turned 45° in the design's 14 pt box, scaled to the grid.
            let s = 24.0 / 14
            let diamond = Path {
                $0.addLines([p(7 * s, 1.34 * s), p(12.66 * s, 7 * s), p(7 * s, 12.66 * s), p(1.34 * s, 7 * s)])
            }
            context.fill(diamond, with: .foreground)  // splice-ink on Record, bench-700 when off
        case .stop:
            // A filled 10 pt square, as the design's stop icon, in the button's label colour.
            context.fill(Path(CGRect(x: 7, y: 7, width: 10, height: 10)), with: .foreground)
        case .grip:
            // Six 3 pt squares in an 8 × 22 block, centred on the grid.
            for (x, y) in [(8.0, 1.0), (13, 1), (8, 10.5), (13, 10.5), (8, 20), (13, 20)] {
                context.fill(Path(CGRect(x: x, y: y, width: 3, height: 3)), with: .color(Color(Palette.bench700)))
            }
        }
    }
}

/// The row of perforations along the toolbar's top and bottom edges: 8 pt marks every 20 pt.
struct Perforations: View {
    var body: some View {
        Canvas { context, size in
            var x = 0.0
            while x < size.width {
                context.fill(
                    Path(CGRect(x: x, y: 0, width: 8, height: size.height)), with: .color(Color(Palette.bench500)))
                x += 20
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

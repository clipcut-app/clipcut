import ClipCutDesign
import SwiftUI

/// The editor's own glyphs, drawn from the design system's 24 pt grid with square caps.
struct EditorIcon: View {
    enum Glyph { case undo, save, fullScreen }

    let glyph: Glyph
    var size: CGFloat = 16

    var body: some View {
        Canvas { context, canvasSize in
            context.scaleBy(x: canvasSize.width / 24, y: canvasSize.height / 24)
            let path: Path
            let width: Double
            switch glyph {
            case .undo:
                path = Path {
                    $0.addLines([CGPoint(x: 8, y: 4), CGPoint(x: 3, y: 9), CGPoint(x: 8, y: 14)])
                    $0.move(to: CGPoint(x: 3, y: 9))
                    $0.addLine(to: CGPoint(x: 14, y: 9))
                    // The right half of a circle of radius 5, as two cubic quarters.
                    $0.addCurve(
                        to: CGPoint(x: 19, y: 14), control1: CGPoint(x: 16.76, y: 9),
                        control2: CGPoint(x: 19, y: 11.24))
                    $0.addCurve(
                        to: CGPoint(x: 14, y: 19), control1: CGPoint(x: 19, y: 16.76),
                        control2: CGPoint(x: 16.76, y: 19))
                    $0.addLine(to: CGPoint(x: 10, y: 19))
                }
                width = Strokes.icon
            case .save:
                path = Path {
                    $0.addLines([CGPoint(x: 12, y: 3), CGPoint(x: 12, y: 15)])
                    $0.addLines([CGPoint(x: 7.5, y: 7.5), CGPoint(x: 12, y: 3), CGPoint(x: 16.5, y: 7.5)])
                    $0.addLines([
                        CGPoint(x: 4, y: 13), CGPoint(x: 4, y: 20), CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 13),
                    ])
                }
                width = 2
            case .fullScreen:
                // Two arrows, out to opposite corners.
                path = Path {
                    $0.addLines([CGPoint(x: 14.5, y: 3), CGPoint(x: 21, y: 3), CGPoint(x: 21, y: 9.5)])
                    $0.addLines([CGPoint(x: 9.5, y: 21), CGPoint(x: 3, y: 21), CGPoint(x: 3, y: 14.5)])
                    $0.addLines([CGPoint(x: 21, y: 3), CGPoint(x: 14.5, y: 9.5)])
                    $0.addLines([CGPoint(x: 3, y: 21), CGPoint(x: 9.5, y: 14.5)])
                }
                width = 2.5
            }
            context.stroke(
                path, with: .foreground, style: StrokeStyle(lineWidth: width, lineCap: .square, lineJoin: .miter))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The ClipCut mark: two pieces of film either side of a diagonal splice. Decoration only.
struct EditorMark: View {
    /// The logo keeps its own red; only the interface's splice token moved for contrast.
    static let logoSplice = DesignColor(hex: 0xF2553B)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 64, y: size.height / 64)
            let film = Color(Palette.acetate800)
            for x in [9.0, 21, 38, 50] {
                for y in [6.0, 54] {
                    context.fill(Path(CGRect(x: x, y: y, width: 5, height: 4)), with: .color(film))
                }
            }
            func piece(_ points: [(Double, Double)]) -> Path {
                Path { $0.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }) }
            }
            context.fill(piece([(4, 15), (36, 15), (22, 49), (4, 49)]), with: .color(film))
            context.fill(piece([(42, 12), (60, 12), (60, 46), (28, 46)]), with: .color(film))
            context.stroke(
                piece([(39, 8), (23, 56)]), with: .color(Color(Self.logoSplice)),
                style: StrokeStyle(lineWidth: 3, lineCap: .square))
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}

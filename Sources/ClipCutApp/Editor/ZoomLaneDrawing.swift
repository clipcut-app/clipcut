import ClipCutCore
import ClipCutDesign
import SwiftUI

/// Draws the zooms on their lane under the film. Nothing here takes input. The selected
/// zoom's fill is laid over the lane, so it fades on its own and nothing else is touched.
struct ZoomLaneDrawing: View {
    static let top = 138.0
    static let height = 28.0

    /// The zooms on the film, in order.
    let zooms: [FilmZoom]
    let scale: TimelineScale
    var selected: String?
    /// The zoom that has the keyboard.
    var focused: String?
    /// The film slides under the lane. A box that goes then goes at once, or it would fade
    /// where the film was.
    var isMoving = false

    /// A zoom drawn over the lane. It fades when it comes and when it goes.
    struct Overlay: Identifiable {
        let zoom: FilmZoom
        let isFilled: Bool
        var id: String { "\(zoom.id) \(isFilled ? "filled" : "outlined")" }
    }

    /// The selected zoom, filled, and the one with the keyboard, outlined as it is on the
    /// lane already. ⌫ can remove either, and its box then fades out here.
    var overlays: [Overlay] {
        let focus = zooms.first { $0.id == focused }.map { Overlay(zoom: $0, isFilled: false) }
        let selection = zooms.first { $0.id == selected }.map { Overlay(zoom: $0, isFilled: true) }
        return [focus, selection].compactMap { $0 }
    }

    var body: some View {
        let overlays = overlays
        ZStack {
            ZoomBoxes(zooms: zooms, scale: scale, isFilled: false)
            ForEach(overlays) { overlay in
                ZoomBoxes(zooms: [overlay.zoom], scale: scale, isFilled: overlay.isFilled)
                    .transition(.opacity)
            }
        }
        .animation(isMoving ? nil : .linear(duration: Motion.fade), value: overlays.map(\.id))
        .accessibilityHidden(true)
    }

    /// The left and right edges of a zoom's box. On a long film a short zoom is a bar as
    /// wide as the box's two lines.
    static func box(_ zoom: FilmZoom, scale: TimelineScale) -> (left: Double, right: Double) {
        let left = scale.x(of: zoom.span.start)
        return (left, max(scale.x(of: zoom.span.end), left + 2 * Strokes.mark))
    }

    /// How far the second box round a selected bar reaches past the bar.
    static let ring = 1 + Strokes.mark
    static func hasRing(_ box: (left: Double, right: Double)) -> Bool { box.right - box.left < 12 }

    /// A box at least this wide shows its grips, and its ends can be pressed inside it too.
    static let leastWithGrips = 24.0

    /// The zoom a press at `x` is on, or the nearest one closer than `reach`. Of several
    /// there, the one drawn on top: the selected one, or else the last.
    static func zoom(
        at x: Double, of zooms: [FilmZoom], selected: String?, scale: TimelineScale, within reach: Double
    ) -> FilmZoom? {
        let zooms = zooms.filter { $0.id != selected } + zooms.filter { $0.id == selected }
        let boxes = zooms.map { zoom -> (left: Double, right: Double) in
            let box = box(zoom, scale: scale)
            guard zoom.id == selected, hasRing(box) else { return box }
            return (box.left - ring, box.right + ring)
        }
        return TimelineLayout.box(at: x, in: boxes, within: reach).map { zooms[$0] }
    }

    /// What a press at `x` takes hold of: an end of the nearest zoom, from 5 pt outside its box
    /// to 7 pt inside, or all of it. An end of a narrow box is pressed from outside only, or
    /// there would be nothing left to move it by.
    static func grip(
        at x: Double, of zooms: [FilmZoom], selected: String?, scale: TimelineScale
    ) -> (zoom: FilmZoom, grip: ZoomGrip)? {
        guard let zoom = zoom(at: x, of: zooms, selected: selected, scale: scale, within: 5) else { return nil }
        let box = box(zoom, scale: scale)
        let inside = box.right - box.left < leastWithGrips ? 0.0 : 7
        if x < box.left + inside { return (zoom, .end(.start)) }
        if x > box.right - inside { return (zoom, .end(.end)) }
        return (zoom, .whole)
    }
}

/// A marker box for each zoom with how close it goes, `1.6×`, where it fits. A filled one has
/// a grip at each end, or a second box round it when it is too narrow for its fill to show.
private struct ZoomBoxes: View {
    let zooms: [FilmZoom]
    let scale: TimelineScale
    let isFilled: Bool

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: TimelineDrawing.bleed, y: 0)
            // An edge out of view stays out of view when a box is cut to what shows.
            let view = TimelineDrawing.Shown(
                from: -TimelineDrawing.bleed - 4, to: size.width - TimelineDrawing.bleed + 4)
            draw(&context, view, stripWidth: Double(size.width) - 2 * TimelineDrawing.bleed)
        }
        .padding(.horizontal, -TimelineDrawing.bleed)
    }

    private func draw(_ context: inout GraphicsContext, _ view: TimelineDrawing.Shown, stripWidth: Double) {
        let marker = GraphicsContext.Shading.color(Color(Palette.marker))
        var lastBar = -Double.infinity
        for zoom in zooms {
            let (left, right) = ZoomLaneDrawing.box(zoom, scale: scale)
            let box = CGRect(x: left, y: ZoomLaneDrawing.top, width: right - left, height: ZoomLaneDrawing.height)
            guard let shown = view.part(of: box) else { continue }
            if isFilled {
                if ZoomLaneDrawing.hasRing((left, right)) {
                    let ring = -ZoomLaneDrawing.ring
                    context.fill(Path(shown.insetBy(dx: ring, dy: ring)), with: marker)
                    context.fill(Path(shown.insetBy(dx: -1, dy: -1)), with: .color(Color(Palette.bench200)))
                }
                context.fill(Path(shown), with: marker)
            } else if right - left > 2 * Strokes.mark {
                context.stroke(
                    Path(shown.insetBy(dx: Strokes.mark / 2, dy: Strokes.mark / 2)), with: marker,
                    lineWidth: Strokes.mark)
            } else if left - lastBar >= 1 {
                // A bar closer than a point to the last adds nothing to see.
                context.fill(Path(shown), with: marker)
                lastBar = left
            }
            if isFilled, right - left >= ZoomLaneDrawing.leastWithGrips {
                for x in [left + 4, right - 6] {
                    context.fill(
                        Path(CGRect(x: x, y: box.midY - 6, width: 2, height: 12)),
                        with: .color(Color(Palette.markerInk)))
                }
            }
            // At the right end: the playhead rests near the left one. A box that ends out of view
            // has its label where the strip ends.
            let end = min(right, stripWidth)
            guard end - left >= 50 else { continue }
            let style = TimelineDrawing.removedLabel
            let label = Text("\(InspectorSlider.number(zoom.scale))×").font(Font(style)).tracking(style.tracking)
                .foregroundStyle(Color(isFilled ? Palette.markerInk : Palette.marker))
            context.draw(label, at: CGPoint(x: end - 12, y: box.midY), anchor: .trailing)
        }
    }
}

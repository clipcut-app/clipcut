import ClipCutCore
import ClipCutDesign
import SwiftUI

/// Draws the strip. Nothing here takes input.
struct TimelineDrawing: View {
    static let rulerHeight = 32.0
    static let ticksTop = 14.0
    static let ticksHeight = 8.0
    static let filmTop = 34.0
    static let filmHeight = 76.0
    static let handleTop = 30.0
    static let handleHeight = 84.0
    static let labelsTop = 116.0
    /// Room either side of the strip for the parts that reach past its ends: half a
    /// handle, a splice line, the playhead's head.
    static let bleed = 12.0

    let film: TimelineFilm
    let scale: TimelineScale
    let mark: TimelineMark?
    let selectedSplice: String?
    let frameAspect: Double

    static let rulerLabel = TypeStyle(family: .mono, size: 10, lineHeight: 12, weight: 400)
    static let removedLabel = TypeStyle(family: .mono, size: 10, lineHeight: 12, weight: 600)

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: Self.bleed, y: 0)
            drawRuler(&context, across: size.width - 2 * Self.bleed)
            drawTrimmedEnd(&context, from: scale.x(of: .zero), to: scale.x(of: film.start))
            drawTrimmedEnd(&context, from: scale.x(of: film.end), to: scale.x(of: film.length))
            drawFilm(&context)
            let labels = drawRemovedLabels(&context)
            if let mark { drawMark(&context, mark) }
            for splice in film.splices {
                drawSplice(
                    &context, splice, at: scale.x(of: splice.position), hasLabel: labels.contains(splice.id))
            }
            drawHandle(&context, at: scale.x(of: film.start))
            drawHandle(&context, at: scale.x(of: film.end))
        }
        .padding(.horizontal, -Self.bleed)
        .accessibilityHidden(true)
    }

    private func text(_ string: String, _ style: TypeStyle, _ color: DesignColor) -> Text {
        Text(string).font(Font(style)).tracking(style.tracking).foregroundStyle(Color(color))
    }

    /// Ticks between the handles, and the labels that count the finished video: those
    /// that show in a strip `width` wide, however much film there is either side.
    private func drawRuler(_ context: inout GraphicsContext, across width: Double) {
        let (left, right) = (-Self.bleed, width + Self.bleed)
        var ticks = Path()
        for x in scale.ticks(for: film, from: left, to: right) {
            ticks.addRect(CGRect(x: x.rounded(), y: Self.ticksTop, width: Strokes.hair, height: Self.ticksHeight))
        }
        context.fill(ticks, with: .color(Color(Palette.divider)))
        for label in scale.labels(for: film, from: left, to: right) {
            context.draw(
                text(label.text, Self.rulerLabel, Palette.textMuted), at: CGPoint(x: label.x.rounded(), y: 0),
                anchor: .topLeading)
        }
    }

    /// Film outside a handle: hatching, with an edge so it reads on the timeline's ground.
    private func drawTrimmedEnd(_ context: inout GraphicsContext, from left: Double, to right: Double) {
        guard right - left >= 1 else { return }
        let rect = CGRect(x: left, y: Self.filmTop, width: right - left, height: Self.filmHeight)
        context.fill(Path(rect), with: .color(Color(Palette.bench200)))
        context.drawLayer { layer in
            layer.clip(to: Path(rect))
            // Stripes 4 pt wide, 9 pt apart, leaning like the splice line.
            var stripes = Path()
            let period = 9 * 2.0.squareRoot()
            var x = rect.minX
            while x < rect.maxX + rect.height {
                stripes.move(to: CGPoint(x: x, y: rect.minY))
                stripes.addLine(to: CGPoint(x: x - rect.height, y: rect.maxY))
                x += period
            }
            layer.stroke(stripes, with: .color(Color(Palette.bench500)), lineWidth: 4)
        }
        context.stroke(
            Path(rect.insetBy(dx: Strokes.hair / 2, dy: Strokes.hair / 2)), with: .color(Color(Palette.border)),
            lineWidth: Strokes.hair)
    }

    /// The film between the handles, one piece for each stretch between splices, with
    /// perforations along the top and bottom and the frames' places between them.
    private func drawFilm(_ context: inout GraphicsContext) {
        var edges = [film.start]
        edges += film.splices.map(\.position).filter { $0 > film.start && $0 < film.end }
        edges.append(film.end)
        let tile = (width: 42 * frameAspect, height: 42.0, top: Self.filmTop + 17)
        for (start, end) in zip(edges, edges.dropFirst()) {
            let rect = CGRect(
                x: scale.x(of: start), y: Self.filmTop, width: scale.x(of: end) - scale.x(of: start),
                height: Self.filmHeight)
            guard rect.width > 0 else { continue }
            context.fill(Path(rect), with: .color(Color(Palette.bench400)))
            context.drawLayer { layer in
                layer.clip(to: Path(rect))
                var holes = Path()
                var x = rect.minX
                while x < rect.maxX {
                    holes.addRect(CGRect(x: x, y: rect.minY + 4, width: 7, height: 6))
                    holes.addRect(CGRect(x: x, y: rect.maxY - 10, width: 7, height: 6))
                    x += 16
                }
                layer.fill(holes, with: .color(Color(Palette.bench100)))
                // The frames' places, empty until the frames are read from the recording.
                layer.clip(to: Path(rect.insetBy(dx: 6, dy: 0)))
                var tiles = Path()
                x = rect.minX + 6
                while x < rect.maxX - 6 {
                    tiles.addRect(CGRect(x: x, y: tile.top, width: tile.width - 2, height: tile.height))
                    x += tile.width
                }
                layer.fill(tiles, with: .color(Color(Palette.bench500)))
            }
        }
    }

    /// Where drawing can reach: the strip and the bleed either side of it.
    private var room: (from: Double, to: Double) {
        (scale.x(of: .zero) - Self.bleed, scale.x(of: film.length) + Self.bleed)
    }

    /// What each trim removed, under its end of the film. Returns the splices that have
    /// room for their own labels on the same line.
    private func drawRemovedLabels(_ context: inout GraphicsContext) -> Set<String> {
        func width(_ length: MediaTime) -> Double {
            context.resolve(removed(length)).measure(in: CGSize(width: 200, height: 40)).width
        }
        let least = MediaTime.milliseconds(50)
        let start = film.trimmedFromStart >= least ? film.trimmedFromStart : nil
        let end = film.trimmedFromEnd >= least ? film.trimmedFromEnd : nil
        // A splice's label is centred under it, on a ground 4 pt wider each side. Labels
        // keep 4 pt apart.
        let gap = 4.0
        let labels = TimelineLayout.labels(
            splices: film.splices.map { ($0.id, scale.x(of: $0.position), width($0.removed.duration) + 8) },
            chosen: selectedSplice, gap: gap,
            clearFrom: start.map { scale.x(of: .zero) + width($0) + gap } ?? -.infinity,
            clearTo: end.map { scale.x(of: film.length) - width($0) - gap } ?? .infinity)
        if let start, labels.startTrim {
            context.draw(removed(start), at: CGPoint(x: scale.x(of: .zero), y: Self.labelsTop), anchor: .topLeading)
        }
        if let end, labels.endTrim {
            context.draw(
                removed(end), at: CGPoint(x: scale.x(of: film.length), y: Self.labelsTop), anchor: .topTrailing)
        }
        return labels.splices
    }

    /// `−4.2 s`: what a trim or a cut removed.
    private func removed(_ length: MediaTime) -> Text {
        text("\u{2212}\(TimelineText.length(length))", Self.removedLabel, Palette.splice)
    }

    /// The marker box over the marked span, with its length on a tag at the top left.
    private func drawMark(_ context: inout GraphicsContext, _ mark: TimelineMark) {
        let rect = CGRect(
            x: scale.x(of: mark.start), y: Self.filmTop - 2, width: scale.x(of: mark.end) - scale.x(of: mark.start),
            height: Self.filmHeight + 4)
        if rect.width > Strokes.mark * 2 {
            context.fill(Path(rect), with: .color(Color(Palette.marker, opacity: 0.12)))
            context.stroke(
                Path(rect.insetBy(dx: Strokes.mark / 2, dy: Strokes.mark / 2)), with: .color(Color(Palette.marker)),
                lineWidth: Strokes.mark)
        } else {
            // A mark too narrow for a box, on a long recording fitted to the window: a bar.
            let bar = rect.insetBy(dx: (rect.width - Strokes.mark * 2) / 2, dy: 0)
            context.fill(Path(bar), with: .color(Color(Palette.marker)))
        }
        let tag = context.resolve(text(TimelineText.length(mark.length), Typography.tag, Palette.markerInk))
        let size = tag.measure(in: CGSize(width: 200, height: 40))
        // The tag starts at the mark's left edge, and moves left where the strip ends.
        let ground = CGRect(
            x: TimelineLayout.leftEdge(rect.minX, width: size.width + 12, from: room.from, to: room.to),
            y: rect.minY - size.height - 2, width: size.width + 12, height: size.height + 2)
        context.fill(Path(ground), with: .color(Color(Palette.marker)))
        context.draw(tag, at: CGPoint(x: ground.minX + 6, y: ground.minY + 1), anchor: .topLeading)
    }

    /// A splice: a line on the diagonal across the film, running past it top and bottom,
    /// with what was removed under it. The selected one's label carries the marker box.
    private func drawSplice(
        _ context: inout GraphicsContext, _ splice: TimelineFilm.Splice, at x: Double, hasLabel: Bool
    ) {
        var line = Path()
        line.move(to: CGPoint(x: x + 6, y: Self.filmTop - 6))
        line.addLine(to: CGPoint(x: x - 6, y: Self.filmTop + Self.filmHeight + 6))
        context.stroke(
            line, with: .color(Color(Palette.splice)), style: StrokeStyle(lineWidth: Strokes.mark, lineCap: .square))
        guard hasLabel else { return }
        let label = context.resolve(removed(splice.removed.duration))
        let size = label.measure(in: CGSize(width: 200, height: 40))
        // Centred under the splice, and moved in where the strip ends, box and all.
        let edge = 1 + Strokes.mark
        let ground = CGRect(
            x: TimelineLayout.leftEdge(
                x - size.width / 2 - 4, width: size.width + 8, from: room.from + edge, to: room.to - edge),
            y: Self.labelsTop - 2, width: size.width + 8, height: size.height + 4)
        context.fill(Path(ground), with: .color(Color(Palette.bench200)))
        context.draw(label, at: CGPoint(x: ground.minX + 4, y: ground.minY + 2), anchor: .topLeading)
        if splice.id == selectedSplice {
            let box = ground.insetBy(dx: -(1 + Strokes.mark / 2), dy: -(1 + Strokes.mark / 2))
            context.stroke(Path(box), with: .color(Color(Palette.marker)), lineWidth: Strokes.mark)
        }
    }

    private func drawHandle(_ context: inout GraphicsContext, at x: Double) {
        let bar = CGRect(x: x - 4, y: Self.handleTop, width: 8, height: Self.handleHeight)
        context.fill(Path(bar), with: .color(Color(Palette.acetate800)))
    }
}

/// The playhead: a splice-red line through the ruler, the film and the zoom lane, with a
/// diamond head in the ruler and a dark keyline each side so it reads on the film. It is
/// a view of its own, so the film is not drawn again for every frame of playback.
struct TimelinePlayhead: View {
    let timeline: TimelineModel
    let scale: TimelineScale

    var body: some View {
        let x = scale.x(of: timeline.playhead).rounded()
        Canvas { context, _ in
            context.translateBy(x: TimelineDrawing.bleed, y: 0)
            let line = CGRect(x: x - 1, y: 20, width: 2, height: 150)
            context.fill(Path(line.insetBy(dx: -1, dy: 0)), with: .color(Color(Palette.bench000)))
            context.fill(Path(line), with: .color(Color(Palette.splice)))
            var head = Path()
            head.addLines([
                CGPoint(x: x, y: 13), CGPoint(x: x + 6, y: 19), CGPoint(x: x, y: 25), CGPoint(x: x - 6, y: 19),
            ])
            head.closeSubpath()
            context.fill(head, with: .color(Color(Palette.splice)))
        }
        .padding(.horizontal, -TimelineDrawing.bleed)
        .accessibilityHidden(true)
    }
}

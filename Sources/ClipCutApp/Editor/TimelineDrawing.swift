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
    /// The selected piece.
    var piece: TimelineMark?
    let selectedSplice: String?
    var selectedSplit: String?
    /// The split whose line is being drawn in, and how much of it shows, from 0 to 1.
    var newSplit: String?
    var newSplitLength = 1.0
    let frameAspect: Double
    /// Splices whose lines and labels wait: the film there is still sliding.
    var movingSplices: Set<String> = []
    /// How the film's runs are counted while it slides, so what is on them travels along.
    var movingRuns: [TimelineFilm.Run]?
    /// The frames read from the recording so far, by the moment each shows.
    var frames: [MediaTime: FilmPicture] = [:]
    @Environment(\.colorSchemeContrast) private var contrast

    static let rulerLabel = TypeStyle(family: .mono, size: 10, lineHeight: 12, weight: 400)
    static let removedLabel = TypeStyle(family: .mono, size: 10, lineHeight: 12, weight: 600)

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: Self.bleed, y: 0)
            // What shows: the strip and the bleed either side of it. Film can run on a long
            // way past both, and a project can hold thousands of cuts, so every part is
            // drawn only where it shows.
            let view = Shown(from: -Self.bleed, to: size.width - Self.bleed)
            drawRuler(&context, view)
            drawTrimmedEnd(&context, from: scale.x(of: .zero), to: scale.x(of: film.start), view)
            drawTrimmedEnd(&context, from: scale.x(of: film.end), to: scale.x(of: film.length), view)
            drawFilm(&context, view)
            let labelRoom = room(in: view)
            // A splice's line leans 6 pt either side of its place.
            let splices = film.splices.map { (splice: $0, x: scale.x(of: $0.position)) }
                .filter { $0.x >= view.from - 8 && $0.x <= view.to + 8 && !movingSplices.contains($0.splice.id) }
            let labelled = drawRemovedLabels(&context, splices.filter { $0.x >= view.from && $0.x <= view.to })
            if let mark { drawMark(&context, mark, labelRoom) }
            // The lines at a narrow piece's ends would leave only slivers of its box.
            let isNarrow = piece.map { scale.x(of: $0.end) - scale.x(of: $0.start) < 16 } ?? false
            if let piece, !isNarrow { drawBox(&context, over: piece, labelRoom) }
            drawSplits(&context, view)
            context.stroke(Self.lines(at: splices.map(\.x)), with: .color(Color(Palette.splice)), style: Self.line)
            if let piece, isNarrow { drawBox(&context, over: piece, labelRoom) }
            for (splice, x) in splices where labelled.contains(splice.id) {
                drawSpliceLabel(&context, splice, at: x, labelRoom)
            }
            drawHandle(&context, at: scale.x(of: film.start))
            drawHandle(&context, at: scale.x(of: film.end))
        }
        .padding(.horizontal, -Self.bleed)
        .accessibilityHidden(true)
    }

    /// The part of the canvas that shows, in the strip's points.
    struct Shown {
        let from: Double
        let to: Double

        /// The part of `rect` that shows, or nil when none of it does.
        func part(of rect: CGRect) -> CGRect? {
            let (left, right) = (max(rect.minX, from), min(rect.maxX, to))
            guard right > left else { return nil }
            return CGRect(x: left, y: rect.minY, width: right - left, height: rect.height)
        }
    }

    private func text(_ string: String, _ style: TypeStyle, _ color: DesignColor) -> Text {
        Text(string).font(Font(style)).tracking(style.tracking).foregroundStyle(Color(color))
    }

    /// Ticks between the handles, and the labels that count the finished video: those
    /// that show, however much film there is either side.
    private func drawRuler(_ context: inout GraphicsContext, _ view: Shown) {
        let (left, right) = (view.from, view.to)
        var ticks = Path()
        for x in scale.ticks(for: film, from: left, to: right) {
            ticks.addRect(CGRect(x: x.rounded(), y: Self.ticksTop, width: contrast.hairline, height: Self.ticksHeight))
        }
        context.fill(ticks, with: .color(Color(contrast.edge(Palette.divider))))
        for label in scale.labels(for: film, from: left, to: right) {
            context.draw(
                text(label.text, Self.rulerLabel, Palette.textMuted), at: CGPoint(x: label.x.rounded(), y: 0),
                anchor: .topLeading)
        }
    }

    /// Film outside a handle: hatching, with an edge so it reads on the timeline's ground.
    private func drawTrimmedEnd(_ context: inout GraphicsContext, from left: Double, to right: Double, _ view: Shown) {
        guard right - left >= 1 else { return }
        let rect = CGRect(x: left, y: Self.filmTop, width: right - left, height: Self.filmHeight)
        guard let shown = view.part(of: rect) else { return }
        context.fill(Path(shown), with: .color(Color(Palette.bench200)))
        context.drawLayer { layer in
            layer.clip(to: Path(shown))
            // Stripes 4 pt wide, 9 pt apart, leaning like the splice line: each runs from
            // its place at the top of the film back to the film's height before it.
            var stripes = Path()
            let period = 9 * 2.0.squareRoot()
            let numbers = TimelineLayout.repeats(
                from: rect.minX, every: period, reach: -(rect.height + 3)...3, showingFrom: shown.minX,
                to: shown.maxX)
            for number in numbers {
                let x = rect.minX + Double(number) * period
                stripes.move(to: CGPoint(x: x, y: rect.minY))
                stripes.addLine(to: CGPoint(x: x - rect.height, y: rect.maxY))
            }
            layer.stroke(stripes, with: .color(Color(contrast.hatching)), lineWidth: 4)
        }
        context.stroke(
            Path(rect.insetBy(dx: contrast.hairline / 2, dy: contrast.hairline / 2)),
            with: .color(Color(contrast.edge(Palette.border))), lineWidth: contrast.hairline)
    }

    /// The film between the handles, one piece for each stretch between splices, with
    /// perforations along the top and bottom and the frames' places between them. Each
    /// piece starts its own run of both, and both are cut off where the piece ends.
    private func drawFilm(_ context: inout GraphicsContext, _ view: Shown) {
        let whole = CGRect(
            x: scale.x(of: film.start), y: Self.filmTop, width: scale.x(of: film.end) - scale.x(of: film.start),
            height: Self.filmHeight)
        guard let shown = view.part(of: whole) else { return }
        context.fill(Path(shown), with: .color(Color(Palette.bench400)))

        let runs = movingRuns ?? film.runs
        var holes = Path()
        for run in runs {
            let rect = CGRect(
                x: scale.x(of: run.start), y: Self.filmTop, width: scale.x(of: run.end) - scale.x(of: run.start),
                height: Self.filmHeight)
            // A piece under a point wide, on a film with cuts by the thousand, is plain film.
            guard rect.width >= 1, let shown = view.part(of: rect) else { continue }
            let origin = scale.x(of: run.origin)
            let perforations = TimelineLayout.repeats(
                from: origin, every: 16, reach: 0...7, showingFrom: shown.minX, to: shown.maxX)
            for number in perforations {
                let hole = origin + Double(number) * 16
                let x = max(hole, rect.minX)
                let width = min(hole + 7, rect.maxX) - x
                guard width > 0 else { continue }
                holes.addRect(CGRect(x: x, y: rect.minY + 4, width: width, height: 6))
                holes.addRect(CGRect(x: x, y: rect.maxY - 10, width: width, height: 6))
            }
        }
        context.fill(holes, with: .color(Color(Palette.bench100)))

        // The frames' places, empty until the frames are read from the recording.
        let tile = CGSize(width: FilmFrameLayout.height * frameAspect, height: FilmFrameLayout.height)
        let top = Self.filmTop + 17
        let places = FilmFrameLayout.places(
            on: film, runs: runs, scale: scale, frameWidth: tile.width, from: view.from, to: view.to)
        var tiles = Path()
        for place in places {
            tiles.addRect(CGRect(x: place.x, y: top, width: place.width, height: tile.height))
        }
        context.fill(tiles, with: .color(Color(Palette.bench500)))
        guard !frames.isEmpty else { return }
        var inOrder: [MediaTime]?
        let full = tile.width - FilmFrameLayout.gap
        for place in places {
            guard let image = FilmPicture.shown(at: place, of: frames, inOrder: &inOrder)?.image else { continue }
            // Each picture is cut to its own place: the last one of a piece would otherwise
            // run on past the splice, into the next piece.
            var part = context
            part.clip(to: Path(CGRect(x: place.x, y: top, width: place.width, height: tile.height)))
            let whole = CGRect(x: place.x - place.hidden, y: top, width: full, height: tile.height)
            part.draw(Image(decorative: image, scale: 1), in: Self.covering(whole, image))
        }
    }

    /// Where `image` is drawn to cover `place` without being squeezed: a recording far wider
    /// or taller than a place shows the middle of its frame there.
    private static func covering(_ place: CGRect, _ image: CGImage) -> CGRect {
        guard image.width > 0, image.height > 0 else { return place }
        let scale = max(place.width / Double(image.width), place.height / Double(image.height))
        let (width, height) = (Double(image.width) * scale, Double(image.height) * scale)
        return CGRect(x: place.midX - width / 2, y: place.midY - height / 2, width: width, height: height)
    }

    /// Where a label can go: the film that shows and the bleed either side of it.
    private func room(in view: Shown) -> Shown {
        Shown(
            from: max(scale.x(of: .zero) - Self.bleed, view.from),
            to: min(scale.x(of: film.length) + Self.bleed, view.to))
    }

    /// What each trim removed, under its end of the film. Returns which of `splices`, the
    /// ones that show, have room for their own labels on the same line.
    private func drawRemovedLabels(
        _ context: inout GraphicsContext, _ splices: [(splice: TimelineFilm.Splice, x: Double)]
    ) -> Set<String> {
        // Many cuts are the same length to a tenth of a second, so each text is measured once.
        var widths: [String: Double] = [:]
        func width(_ length: MediaTime) -> Double {
            let text = TimelineText.length(length)
            if let width = widths[text] { return width }
            let width = context.resolve(removed(length)).measure(in: CGSize(width: 200, height: 40)).width
            widths[text] = width
            return width
        }
        let least = MediaTime.milliseconds(50)
        let start = film.trimmedFromStart >= least ? film.trimmedFromStart : nil
        let end = film.trimmedFromEnd >= least ? film.trimmedFromEnd : nil
        // A splice's label is centred under it, on a ground 4 pt wider each side. Labels
        // keep 4 pt apart. The shortest, `−1:05`, is five characters of 7 pt, 43 pt with
        // its ground, so none is under 32 pt, and only those with that much room are measured.
        let gap = 4.0
        let labels = TimelineLayout.labels(
            splices: splices.map { ($0.splice.id, $0.x) }, leastWidth: 32,
            width: { width(splices[$0].splice.removed.duration) + 8 }, chosen: selectedSplice, gap: gap,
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

    private static let line = StrokeStyle(lineWidth: Strokes.mark, lineCap: .square)

    /// The lines of splices or splits at `places`, in order, leaning 6 pt either side of
    /// each, and as much of them from the top as `length` says. A line is 2.5 pt wide, so one
    /// within a point of the last adds nothing to see.
    private static func lines(at places: [Double], length: Double = 1) -> Path {
        var lines = Path()
        var last = -Double.infinity
        for x in places where x - last >= 1 {
            lines.move(to: CGPoint(x: x + 6, y: filmTop - 6))
            lines.addLine(to: CGPoint(x: x + 6 - 12 * length, y: filmTop - 6 + (filmHeight + 12) * length))
            last = x
        }
        return lines
    }

    /// A white line where the film is cut and nothing is gone, dark on both sides, and the
    /// selected one in marker.
    private func drawSplits(_ context: inout GraphicsContext, _ view: Shown) {
        let splits = film.splits.map { (id: $0.id, x: scale.x(of: $0.position)) }
            .filter { $0.x >= view.from - 8 && $0.x <= view.to + 8 }
        func draw(_ lines: Path, _ color: DesignColor) {
            let keyline = StrokeStyle(lineWidth: Strokes.mark + 4, lineCap: .square)
            context.stroke(lines, with: .color(Color(Palette.bench000)), style: keyline)
            context.stroke(lines, with: .color(Color(color)), style: Self.line)
        }
        let apart = [selectedSplit, newSplit].compactMap { $0 }
        draw(Self.lines(at: splits.filter { !apart.contains($0.id) }.map(\.x)), Palette.acetate800)
        for split in splits where apart.contains(split.id) {
            let length = split.id == newSplit ? min(max(newSplitLength, 0), 1) : 1
            guard length > 0 else { continue }
            draw(
                Self.lines(at: [split.x], length: length),
                split.id == selectedSplit ? Palette.marker : Palette.acetate800)
        }
    }

    /// The marker box over the marked span, tinted, with its length on a tag at the top left.
    private func drawMark(_ context: inout GraphicsContext, _ mark: TimelineMark, _ room: Shown) {
        guard let rect = drawBox(&context, over: mark, tint: 0.12, room) else { return }
        let tag = context.resolve(text(TimelineText.length(mark.length), Typography.tag, Palette.markerInk))
        let size = tag.measure(in: CGSize(width: 200, height: 40))
        // The tag starts at the mark's left edge, and moves left where the strip ends.
        let ground = CGRect(
            x: TimelineLayout.leftEdge(rect.minX, width: size.width + 12, from: room.from, to: room.to),
            y: rect.minY - size.height - 2, width: size.width + 12, height: size.height + 2)
        context.fill(Path(ground), with: .color(Color(Palette.marker)))
        context.draw(tag, at: CGPoint(x: ground.minX + 6, y: ground.minY + 1), anchor: .topLeading)
    }

    /// The marker box over a span of the film. Returns where it is, or nil out of view.
    @discardableResult private func drawBox(
        _ context: inout GraphicsContext, over span: TimelineMark, tint: Double = 0, _ room: Shown
    ) -> CGRect? {
        let rect = CGRect(
            x: scale.x(of: span.start), y: Self.filmTop - 2, width: scale.x(of: span.end) - scale.x(of: span.start),
            height: Self.filmHeight + 4)
        guard rect.maxX >= room.from, rect.minX <= room.to else { return nil }
        if rect.width > Strokes.mark * 2 {
            if tint > 0 { context.fill(Path(rect), with: .color(Color(Palette.marker, opacity: tint))) }
            // Dark on both sides of the yellow, which is lost on a white page without it.
            let box = Path(rect.insetBy(dx: Strokes.mark / 2, dy: Strokes.mark / 2))
            context.stroke(
                box, with: .color(Color(Palette.markerInk)), lineWidth: Strokes.mark + 2 * Strokes.hair)
            context.stroke(box, with: .color(Color(Palette.marker)), lineWidth: Strokes.mark)
        } else {
            // Too narrow for a box, on a long recording fitted to the window: a bar.
            let bar = rect.insetBy(dx: (rect.width - Strokes.mark * 2) / 2, dy: 0)
            context.fill(
                Path(bar.insetBy(dx: -Strokes.hair, dy: -Strokes.hair)), with: .color(Color(Palette.markerInk)))
            context.fill(Path(bar), with: .color(Color(Palette.marker)))
        }
        return rect
    }

    /// What a splice removed, under its line. The selected one's label carries the marker box.
    private func drawSpliceLabel(
        _ context: inout GraphicsContext, _ splice: TimelineFilm.Splice, at x: Double, _ room: Shown
    ) {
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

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
    /// Splices whose lines and labels wait: the film there is still sliding.
    var movingSplices: Set<String> = []
    /// The frames read from the recording so far, by the moment each shows.
    var frames: [MediaTime: CGImage] = [:]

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
            // A line is 2.5 pt wide, so one within a point of the last adds nothing to see.
            var lines = Path()
            var lastLine = -Double.infinity
            for (_, x) in splices where x - lastLine >= 1 {
                lines.move(to: CGPoint(x: x + 6, y: Self.filmTop - 6))
                lines.addLine(to: CGPoint(x: x - 6, y: Self.filmTop + Self.filmHeight + 6))
                lastLine = x
            }
            context.stroke(
                lines, with: .color(Color(Palette.splice)),
                style: StrokeStyle(lineWidth: Strokes.mark, lineCap: .square))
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
    private struct Shown {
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
            layer.stroke(stripes, with: .color(Color(Palette.bench500)), lineWidth: 4)
        }
        context.stroke(
            Path(rect.insetBy(dx: Strokes.hair / 2, dy: Strokes.hair / 2)), with: .color(Color(Palette.border)),
            lineWidth: Strokes.hair)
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

        var edges = [film.start]
        edges += film.splices.map(\.position).filter { $0 > film.start && $0 < film.end }
        edges.append(film.end)
        var holes = Path()
        for (start, end) in zip(edges, edges.dropFirst()) {
            let rect = CGRect(
                x: scale.x(of: start), y: Self.filmTop, width: scale.x(of: end) - scale.x(of: start),
                height: Self.filmHeight)
            // A piece under a point wide, on a film with cuts by the thousand, is plain film.
            guard rect.width >= 1, let shown = view.part(of: rect) else { continue }
            let perforations = TimelineLayout.repeats(
                from: rect.minX, every: 16, reach: 0...7, showingFrom: shown.minX, to: shown.maxX)
            for number in perforations {
                let x = rect.minX + Double(number) * 16
                let width = min(x + 7, rect.maxX) - x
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
            on: film, scale: scale, frameWidth: tile.width, from: view.from, to: view.to)
        var tiles = Path()
        for place in places {
            tiles.addRect(CGRect(x: place.x, y: top, width: place.width, height: tile.height))
        }
        context.fill(tiles, with: .color(Color(Palette.bench500)))
        guard !frames.isEmpty else { return }
        // A place whose own frame is not read shows one read for a moment nearby, so the
        // frames stay while the film slides or is scrolled.
        var inOrder: [MediaTime]?
        var read: [(x: Double, image: CGImage)] = []
        for place in places {
            var image = frames[place.moment]
            if image == nil {
                let moments = inOrder ?? frames.keys.sorted()
                inOrder = moments
                image = FilmFrameLayout.standIn(for: place, among: moments).flatMap { frames[$0] }
            }
            if let image { read.append((place.x, image)) }
        }
        guard !read.isEmpty else { return }
        // One layer, cut to the places, so the last frame of a piece ends where its place does.
        let full = CGSize(width: tile.width - FilmFrameLayout.gap, height: tile.height)
        context.drawLayer { layer in
            layer.clip(to: tiles)
            for (x, image) in read {
                let picture = Image(decorative: Self.middle(of: image, shaped: full), scale: 1)
                layer.draw(picture, in: CGRect(origin: CGPoint(x: x, y: top), size: full))
            }
        }
    }

    /// The middle of `image` in the shape of a frame's place. A recording over four times
    /// as wide as it is tall, or as tall as it is wide, has places less long than its
    /// frames, and loses the ends of each rather than being squeezed.
    private static func middle(of image: CGImage, shaped place: CGSize) -> CGImage {
        let (width, height) = (Double(image.width), Double(image.height))
        let kept = CGSize(
            width: min(width, (height * place.width / place.height).rounded()),
            height: min(height, (width * place.height / place.width).rounded()))
        guard kept.width >= 1, kept.height >= 1, width - kept.width >= 2 || height - kept.height >= 2 else {
            return image
        }
        let part = CGRect(
            x: ((width - kept.width) / 2).rounded(.down), y: ((height - kept.height) / 2).rounded(.down),
            width: kept.width, height: kept.height)
        return image.cropping(to: part) ?? image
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

    /// The marker box over the marked span, with its length on a tag at the top left.
    private func drawMark(_ context: inout GraphicsContext, _ mark: TimelineMark, _ room: Shown) {
        let rect = CGRect(
            x: scale.x(of: mark.start), y: Self.filmTop - 2, width: scale.x(of: mark.end) - scale.x(of: mark.start),
            height: Self.filmHeight + 4)
        guard rect.maxX >= room.from, rect.minX <= room.to else { return }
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

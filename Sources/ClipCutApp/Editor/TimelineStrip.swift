import AppKit
import ClipCutCore
import ClipCutDesign
import SwiftUI

/// The ruler, the film, and what sits on the film: the trimmed ends, splices, the mark,
/// the trim handles and the playhead. Everything is placed from the top of the strip.
struct TimelineStrip: View {
    let timeline: TimelineModel

    /// What a press on the film turned into. Until the pointer has moved far enough not
    /// to be a click, nothing changes.
    private enum FilmDrag {
        /// A new mark.
        case mark(moved: Bool)
        /// An edge of the mark that is already there.
        case edge(TimelineRules.End, moved: Bool)

        var moved: Bool {
            switch self {
            case .mark(let moved), .edge(_, let moved): moved
            }
        }
    }

    /// The pointer is over an edge of the mark, where a press takes hold of it.
    @State private var isOverMarkEdge = false

    /// A click this close to a splice's line chooses it: half the 24 pt the line takes up.
    private static let spliceReach = 12.0

    /// The press on the film in progress, with where it began. A gesture that is cancelled
    /// never ends, so the next press is told from a stale one by its starting point.
    @State private var filmDrag: (kind: FilmDrag, start: CGPoint)?
    /// True while a trim handle is held. It falls back when the drag ends and also when it
    /// is cancelled, which `onEnded` is not told about.
    @GestureState private var isHandleHeld = false

    private static let space = "timeline-strip"

    var body: some View {
        GeometryReader { geometry in
            let film = timeline.film
            let scale = TimelineScale(fitting: film, in: geometry.size.width)
            ZStack(alignment: .topLeading) {
                TimelineDrawing(
                    film: film, scale: scale, mark: timeline.mark, selectedSplice: timeline.selectedSplice?.id,
                    frameAspect: timeline.frameAspect)

                // A click or drag anywhere in the ruler moves the playhead.
                Color.clear
                    .frame(height: TimelineDrawing.rulerHeight)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                            .onChanged { timeline.movePlayhead(to: scale.position(atX: $0.location.x)) })

                // A drag across the film marks a span. A click chooses the splice it is on,
                // or else moves the playhead.
                Color.clear
                    .frame(height: TimelineDrawing.filmHeight)
                    .contentShape(Rectangle())
                    .offset(y: TimelineDrawing.filmTop)
                    // The pointer says what a press will do: a crosshair to mark, and the
                    // resize pointer over an edge of the mark.
                    .pointerStyle(isOverMarkEdge ? .columnResize : .rectSelection)
                    .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                        var isOver = false
                        if case .active(let point) = phase, case .edge = pressed(atX: point.x, scale: scale) {
                            isOver = true
                        }
                        if isOver != isOverMarkEdge { isOverMarkEdge = isOver }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                            .onChanged { filmDragged($0, scale: scale) }
                            .onEnded { filmReleased($0, scale: scale) })

                // Under the film, a click on a splice's label chooses it too.
                Color.clear
                    .frame(height: Self.labelsBottom - Self.filmBottom)
                    .contentShape(Rectangle())
                    .offset(y: Self.filmBottom)
                    .gesture(
                        SpatialTapGesture(coordinateSpace: .named(Self.space))
                            .onEnded { tap in
                                if let splice = splice(nearX: tap.location.x, scale: scale) {
                                    timeline.selectSplice(splice.id)
                                }
                            })

                // Splices are chosen with the pointer through the film, so a drag that starts
                // on one still marks. These are for the keyboard and VoiceOver.
                ForEach(pressable(film.splices, scale: scale, width: geometry.size.width)) { splice in
                    Button {
                        timeline.selectSplice(splice.id)
                    } label: {
                        Color.clear
                    }
                    .buttonStyle(TimelinePartStyle())
                    .frame(width: 24, height: 108)
                    .position(x: scale.x(of: splice.position), y: 24 + 54)
                    .allowsHitTesting(false)
                    .accessibilityLabel(spliceLabel(splice, in: film))
                }

                handle(.start, at: scale.x(of: film.start), film: film, scale: scale)
                handle(.end, at: scale.x(of: film.end), film: film, scale: scale)

                TimelinePlayhead(timeline: timeline, scale: scale)
                    .allowsHitTesting(false)
            }
            .coordinateSpace(.named(Self.space))
        }
        .onChange(of: isHandleHeld) { _, held in
            if !held { timeline.endTrim() }
        }
        .padding(.horizontal, Spacing.s5)
    }

    /// A trim handle: an 8 pt bar with a 20 pt wide place to press. Dragging trims,
    /// a double-click gives that end back.
    private func handle(
        _ end: TimelineRules.End, at x: Double, film: TimelineFilm, scale: TimelineScale
    ) -> some View {
        let removed = end == .start ? film.trimmedFromStart : film.trimmedFromEnd
        return Color.clear
            .frame(width: 20, height: TimelineDrawing.handleHeight)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .onTapGesture(count: 2) { timeline.resetTrim(end) }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .updating($isHandleHeld) { _, held, _ in held = true }
                    .onChanged {
                        if timeline.trimming != end { timeline.beginTrim(end) }
                        timeline.dragTrim(to: snapped(scale.position(atX: $0.location.x), scale: scale))
                    }
                    .onEnded { _ in timeline.endTrim() }
            )
            .position(x: x, y: TimelineDrawing.handleTop + TimelineDrawing.handleHeight / 2)
            .accessibilityElement()
            .accessibilityLabel(end == .start ? "Trim start" : "Trim end")
            .accessibilityValue("\(PreviewPlayback.spoken(removed)) removed")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: timeline.nudgeTrim(end, frames: 1)
                case .decrement: timeline.nudgeTrim(end, frames: -1)
                @unknown default: break
                }
            }
    }

    private func spliceLabel(_ splice: TimelineFilm.Splice, in film: TimelineFilm) -> String {
        let place = PreviewPlayback.spoken(film.outputTime(at: splice.position))
        let removed = PreviewPlayback.spoken(splice.removed.duration)
        return "Splice at \(place), \(removed) removed."
    }

    /// The splices that get a place to press: of several within 4 pt only the first, and
    /// on a film with hundreds only those that show. The selected one is always among them.
    private func pressable(_ splices: [TimelineFilm.Splice], scale: TimelineScale, width: Double)
        -> [TimelineFilm.Splice]
    {
        TimelineLayout.pressable(
            splices.map { scale.x(of: $0.position) }, from: -TimelineDrawing.bleed, to: width + TimelineDrawing.bleed,
            apart: 4, keeping: Set([splices.firstIndex { $0.id == timeline.selectedSplice?.id }].compactMap { $0 })
        ).map { splices[$0] }
    }

    /// An edge snaps to the playhead and to splices within 6 pt, unless ⌘ is held.
    private func snapped(_ position: MediaTime, scale: TimelineScale) -> MediaTime {
        guard !NSEvent.modifierFlags.contains(.command) else { return position }
        return timeline.snapped(position, within: scale.time(forPoints: TimelineRules.snapDistance))
    }

    private func filmDragged(_ value: DragGesture.Value, scale: TimelineScale) {
        let drag = held(by: value) ?? pressed(atX: value.startLocation.x, scale: scale)
        // A drag shorter than 3 pt is a click.
        let moved = drag.moved || abs(value.translation.width) >= TimelineRules.clickDistance
        let position = snapped(scale.position(atX: value.location.x), scale: scale)
        switch drag {
        case .mark:
            filmDrag = (.mark(moved: moved), value.startLocation)
            // Both edges of a new mark snap.
            let start = snapped(scale.position(atX: value.startLocation.x), scale: scale)
            if moved { timeline.markSpan(from: start, to: position) }
        case .edge(let end, _):
            filmDrag = (.edge(end, moved: moved), value.startLocation)
            if moved { timeline.moveMark(end, to: position) }
        }
    }

    /// What this press has turned into so far, or nil for a press that has just begun.
    private func held(by value: DragGesture.Value) -> FilmDrag? {
        filmDrag?.start == value.startLocation ? filmDrag?.kind : nil
    }

    private func filmReleased(_ value: DragGesture.Value, scale: TimelineScale) {
        if !(held(by: value)?.moved ?? false) {
            if let splice = splice(nearX: value.startLocation.x, scale: scale) {
                timeline.selectSplice(splice.id)
            } else {
                timeline.clickFilm(at: scale.position(atX: value.startLocation.x))
            }
        }
        filmDrag = nil
    }

    /// A press within 6 pt of an edge of the mark takes hold of that edge.
    private func pressed(atX x: Double, scale: TimelineScale) -> FilmDrag {
        guard let mark = timeline.mark else { return .mark(moved: false) }
        if abs(x - scale.x(of: mark.start)) < TimelineRules.snapDistance { return .edge(.start, moved: false) }
        if abs(x - scale.x(of: mark.end)) < TimelineRules.snapDistance { return .edge(.end, moved: false) }
        return .mark(moved: false)
    }

    /// The splice whose line is nearest `x`, if it is within reach of a click.
    private func splice(nearX x: Double, scale: TimelineScale) -> TimelineFilm.Splice? {
        let film = timeline.film
        let place = TimelineLayout.nearest(
            film.splices.map { scale.x(of: $0.position) }, to: x, within: Self.spliceReach)
        return place.map { film.splices[$0] }
    }

    private static let filmBottom = TimelineDrawing.filmTop + TimelineDrawing.filmHeight
    /// The splice labels' row ends here.
    private static let labelsBottom = TimelineDrawing.labelsTop + 16
}

/// A part of the timeline that is pressed where it is drawn: no look of its own, apart
/// from the focus box.
private struct TimelinePartStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .overlay {
                    if isFocused {
                        Rectangle()
                            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                            .padding(-(Strokes.focus + Strokes.focusOffset))
                    }
                }
        }
    }
}

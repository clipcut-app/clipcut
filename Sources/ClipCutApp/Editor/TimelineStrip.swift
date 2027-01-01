import AppKit
import ClipCutCore
import ClipCutDesign
import SwiftUI

/// The ruler, the film, and what sits on the film: the trimmed ends, splices, the mark,
/// the trim handles and the playhead. Under the film, the zooms.
/// Everything is placed from the top of the strip.
struct TimelineStrip: View {
    let timeline: TimelineModel

    /// A move or a split made before the strip was there has landed.
    init(timeline: TimelineModel) {
        self.timeline = timeline
        _setOff = State(initialValue: timeline.motion?.number ?? 0)
        _drawnIn = State(initialValue: timeline.lastSplit?.edits ?? 0)
    }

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

    /// The press on the zooms' lane in progress: where it began, there and on the film, the
    /// zoom it is on, and whether it has become a drag. Told from a stale one as above.
    @State private var laneDrag: (start: CGPoint, place: MediaTime, zoom: (id: String, grip: ZoomGrip)?, moved: Bool)?
    /// True while the lane is pressed.
    @GestureState private var isLaneHeld = false
    /// What the pointer over the lane would take hold of.
    @State private var gripUnderPointer: ZoomGrip?

    /// The press on the film in progress, with where it began in the strip and on the
    /// film. A gesture that is cancelled never ends, so the next press is told from a stale
    /// one by its starting point. The place on the film is kept from the press: the film
    /// can move under a drag, when it plays on a page or is scrolled. The mark from before
    /// the press tells whether the drag changed it.
    @State private var filmDrag: (kind: FilmDrag, start: CGPoint, place: MediaTime, markBefore: TimelineMark?)?
    /// True while a trim handle is held. It falls back when the drag ends and also when it
    /// is cancelled, which `onEnded` is not told about.
    @GestureState private var isHandleHeld = false
    /// True while the film is pressed, for the same reason.
    @GestureState private var isFilmHeld = false
    /// The number of the last move of the film that was set off. A newer one is drawn
    /// from its start, as the film was, and slides once this takes its number. Each move
    /// starts from its own beginning, also when the one before has not landed.
    @State private var setOff: Int
    /// The same for the last split made at the playhead: its line is drawn in from the top.
    @State private var drawnIn: Int
    /// The frames read from the recording for the film. They are kept while the window is open.
    @State private var frames = FilmFrames()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The trim handle that has the keyboard, for its focus box.
    @FocusState private var focusedHandle: TimelineRules.End?
    /// The splice, split or piece that has the keyboard: it keeps its place to press when it
    /// is scrolled out of view, and is brought into view when the keyboard reaches it.
    @FocusState private var focusedPart: String?
    /// The same for the zoom that has the keyboard.
    @FocusState private var focusedZoom: String?
    /// The part and the zoom VoiceOver is on, which need not have the keyboard.
    @AccessibilityFocusState private var spokenPart: String?
    @AccessibilityFocusState private var spokenZoom: String?

    private static let space = "timeline-strip"

    var body: some View {
        GeometryReader { geometry in
            let film = timeline.film
            let scale = timeline.viewport.scale(for: film, in: geometry.size.width)
            ZStack(alignment: .topLeading) {
                FilmInMotion(
                    progress: timeline.motion.map { $0.number == setOff ? 1 : 0 } ?? 1,
                    lineProgress: timeline.lastSplit.map { $0.edits == drawnIn ? 1 : 0 } ?? 1,
                    motion: timeline.motion?.motion, film: film, scale: scale, viewport: timeline.viewport,
                    width: geometry.size.width, mark: timeline.mark, piece: timeline.selectedPiece,
                    selectedSplice: timeline.selectedSplice?.id, selectedSplit: timeline.selectedSplit?.id,
                    newSplit: timeline.lastSplit?.id,
                    zooms: (timeline.zoomSettings, timeline.playingZooms), hasZoomLane: timeline.hasZoomLane,
                    selectedZoom: timeline.selectedZoom?.id, focusedZoom: focusedZoom,
                    frameAspect: timeline.frameAspect, editor: timeline.editor, frames: frames
                )
                // After a cut the film closes up, and after a put back it opens, over the
                // clamp's time. With Reduce Motion it is there at once.
                .animation(reduceMotion ? nil : .clamp(), value: setOff)
                .animation(reduceMotion ? nil : .linear(duration: Motion.fade), value: drawnIn)

                TimelineRuler(timeline: timeline, space: Self.space)

                // A drag across the film marks a span. A click chooses the line it is on, or
                // else moves the playhead and chooses the piece.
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
                            .updating($isFilmHeld) { _, held, _ in held = true }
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

                // In Tab order: the left handle, the pieces and the lines between them, the
                // right handle. The handles stay on top, so one with a splice under it can
                // still be dragged.
                handle(.start, at: scale.x(of: film.start), scale: scale)
                    .zIndex(1)

                // They are chosen with the pointer through the film, so a drag that starts on
                // one still marks. These are for the keyboard and VoiceOver.
                TimelineButtons(
                    kind: .film, timeline: timeline, viewport: timeline.restingViewport, width: geometry.size.width,
                    selected: timeline.selectedFilmPart, near: [focusedPart, spokenPart], focused: $focusedPart,
                    spoken: $spokenPart
                )
                .equatable()
                if let part = part(focusedPart) {
                    focusBox(TimelineButtons.place(of: part, scale: scale, width: geometry.size.width))
                }
                handle(.end, at: scale.x(of: film.end), scale: scale)
                    .zIndex(1)

                if timeline.hasZoomLane { zoomLane(scale: scale, width: geometry.size.width) }

                TimelinePlayhead(timeline: timeline, scale: scale)
                    .allowsHitTesting(false)
                    .zIndex(2)
            }
            .coordinateSpace(.named(Self.space))
            // Scrolls and pinches are taken anywhere across the timeline, also in the
            // margins either side of the strip.
            .background {
                TimelineScrollCatcher { timeline.scrolled($0, atX: $1 - Spacing.s5) }
                    .padding(.horizontal, -Spacing.s5)
            }
            .background { PlayheadFollower(timeline: timeline) }
        }
        .onGeometryChange(for: Double.self) { geometry in
            geometry.size.width
        } action: { width in
            timeline.stripResized(to: width)
        }
        .onChange(of: isHandleHeld) { _, held in
            if !held { timeline.endTrim() }
        }
        // A new move has been drawn at its start: now it is set off.
        .onChange(of: timeline.motion?.number) { _, number in
            if let number { setOff = number }
        }
        .onChange(of: timeline.lastSplit?.edits) { _, number in
            if let number { drawnIn = number }
        }
        .onChange(of: isLaneHeld) { _, held in
            if !held { timeline.endZoomDrag() }
        }
        .onChange(of: isFilmHeld) { _, held in
            if !held { timeline.markReleased() }
        }
        // The keyboard on a handle or a part that is scrolled out of view brings it in.
        .onChange(of: focusedHandle) { _, end in
            if let end { timeline.reveal(end == .start ? timeline.film.start : timeline.film.end) }
        }
        .onChange(of: focusedPart) { _, id in
            guard let part = part(id) else { return }
            timeline.keyboardReached(part.selection)
            timeline.reveal(part.span.start)
        }
        // Something else is selected, with the pointer or by I and O: ⌫ is for that now, and
        // no longer for the part or the zoom that has the keyboard.
        .onChange(of: timeline.selection) { _, selection in
            guard let selection else { return }
            if let part = part(focusedPart), selection != part.selection { focusedPart = nil }
            if let id = focusedZoom, selection != .zoom(id) { focusedZoom = nil }
        }
        .onChange(of: focusedZoom) { _, id in
            guard let zoom = timeline.zooms.first(where: { $0.id == id }) else { return }
            timeline.keyboardReached(.zoom(zoom.id))
            timeline.reveal(zoom.span.start)
        }
        .onChange(of: spokenPart) { _, id in
            if let part = part(id) { timeline.reveal(part.span.start) }
        }
        .onChange(of: spokenZoom) { _, id in
            guard let zoom = timeline.zooms.first(where: { $0.id == id }) else { return }
            timeline.reveal(zoom.span.start)
        }
        .padding(.horizontal, Spacing.s5)
    }

    /// Where the zooms are pressed: a drag moves the one it is on, or an end of it, and a click
    /// selects it. A click beside them does what one on the film does. Last in Tab order, in
    /// the order they play.
    @ViewBuilder private func zoomLane(scale: TimelineScale, width: Double) -> some View {
        Color.clear
            .frame(height: ZoomLaneDrawing.height)
            .contentShape(Rectangle())
            .offset(y: ZoomLaneDrawing.top)
            .pointerStyle(lanePointer)
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                var grip: ZoomGrip?
                if case .active(let point) = phase { grip = zoom(atX: point.x, scale: scale)?.grip }
                if grip != gripUnderPointer { gripUnderPointer = grip }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .updating($isLaneHeld) { _, held, _ in held = true }
                    .onChanged { laneDragged($0, scale: scale) }
                    .onEnded { laneReleased($0, scale: scale) })

        TimelineButtons(
            kind: .zooms, timeline: timeline, viewport: timeline.restingViewport, width: width,
            selected: timeline.selectedZoom?.id, near: [focusedZoom, spokenZoom], focused: $focusedZoom,
            spoken: $spokenZoom
        )
        .equatable()
        if let zoom = timeline.zooms.first(where: { $0.id == focusedZoom }) {
            // Outside the second box of a selected bar, or it would hide it.
            let hasRing =
                zoom.id == timeline.selectedZoom?.id && ZoomLaneDrawing.hasRing(ZoomLaneDrawing.box(zoom, scale: scale))
            focusBox(
                TimelineButtons.place(of: zoom, scale: scale, width: width),
                reach: hasRing ? ZoomLaneDrawing.ring : 0)
        }
    }

    /// A hand over a zoom, which can be moved, and the resize pointer over an end of it.
    private var lanePointer: PointerStyle? {
        switch timeline.zoomDrag?.grip ?? gripUnderPointer {
        case .whole: timeline.zoomDrag == nil ? .grabIdle : .grabActive
        case .end: .columnResize
        case nil: nil
        }
    }

    private func zoom(atX x: Double, scale: TimelineScale) -> (id: String, grip: ZoomGrip)? {
        ZoomLaneDrawing.grip(at: x, of: timeline.zooms, selected: timeline.selectedZoom?.id, scale: scale)
            .map { ($0.zoom.id, $0.grip) }
    }

    private func laneDragged(_ value: DragGesture.Value, scale: TimelineScale) {
        let x = value.startLocation.x
        var press =
            laneDrag.flatMap { $0.start == value.startLocation ? $0 : nil }
            ?? (
                start: value.startLocation, place: timeline.place(atX: x), zoom: zoom(atX: x, scale: scale),
                moved: false
            )
        defer { laneDrag = press }
        guard press.moved || abs(value.translation.width) >= TimelineRules.clickDistance else { return }
        if !press.moved, let zoom = press.zoom { timeline.beginZoomDrag(zoom.id, zoom.grip) }
        press.moved = true
        let isFree = NSEvent.modifierFlags.contains(.command)
        timeline.dragZoom(
            by: timeline.place(atX: value.location.x) - press.place,
            snappingWithin: isFree ? .zero : scale.time(forPoints: TimelineRules.snapDistance))
    }

    private func laneReleased(_ value: DragGesture.Value, scale: TimelineScale) {
        laneDragged(value, scale: scale)
        if let press = laneDrag, !press.moved {
            if let zoom = press.zoom { timeline.selectZoom(zoom.id) } else { timeline.clickFilm(at: press.place) }
        }
        laneDrag = nil
        timeline.endZoomDrag()
    }

    private func part(_ id: String?) -> FilmPart? {
        id.flatMap { id in timeline.filmParts.first { $0.id == id } }
    }

    /// The box round the part or the zoom that has the keyboard. It is drawn here and not
    /// by the button, which stays behind while the film moves.
    private func focusBox(_ place: CGRect, reach: Double = 0) -> some View {
        TimelineFocusBox(reach: reach)
            .frame(width: place.width, height: place.height)
            .position(x: place.midX, y: place.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// A trim handle: an 8 pt bar with a 20 pt wide place to press. Dragging trims,
    /// a double-click gives that end back, and with the keyboard on it ← and → move it a
    /// frame, or a second with Shift.
    private func handle(_ end: TimelineRules.End, at x: Double, scale: TimelineScale) -> some View {
        Color.clear
            .frame(width: 20, height: TimelineDrawing.handleHeight)
            .contentShape(Rectangle())
            .overlay {
                if focusedHandle == end {
                    Rectangle()
                        .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                        .padding(.horizontal, 6 - (Strokes.focus + Strokes.focusOffset))
                        .padding(.vertical, -(Strokes.focus + Strokes.focusOffset))
                }
            }
            .focusable(interactions: .activate)
            .focused($focusedHandle, equals: end)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                timeline.pressArrow(
                    on: end, forward: press.key == .rightArrow, wholeSecond: press.modifiers.contains(.shift),
                    isRepeat: press.phase == .repeat)
                return .handled
            }
            .pointerStyle(.columnResize)
            // Scrolled out of view, a handle is not pressed in the margin beside the strip.
            .allowsHitTesting(x >= -TimelineDrawing.bleed && x <= timeline.stripWidth + TimelineDrawing.bleed)
            .onTapGesture(count: 2) { timeline.resetTrim(end) }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .updating($isHandleHeld) { _, held, _ in held = true }
                    .onChanged {
                        if timeline.trimming != end { timeline.beginTrim(end) }
                        timeline.dragTrim(to: snapped(timeline.place(atX: $0.location.x), scale: scale))
                    }
                    .onEnded { _ in timeline.endTrim() }
            )
            .position(x: x, y: TimelineDrawing.handleTop + TimelineDrawing.handleHeight / 2)
            .accessibilityElement()
            .accessibilityLabel(end == .start ? "Trim start" : "Trim end")
            .accessibilityValue(timeline.spokenTrim(end))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: timeline.nudgeTrim(end, frames: 1)
                case .decrement: timeline.nudgeTrim(end, frames: -1)
                @unknown default: break
                }
            }
    }

    /// An edge snaps to the playhead and to lines within 6 pt, unless ⌘ is held.
    private func snapped(_ position: MediaTime, scale: TimelineScale) -> MediaTime {
        guard !NSEvent.modifierFlags.contains(.command) else { return position }
        return timeline.snapped(position, within: scale.time(forPoints: TimelineRules.snapDistance))
    }

    private func filmDragged(_ value: DragGesture.Value, scale: TimelineScale) {
        let press = held(by: value, scale: scale)
        // A drag shorter than 3 pt is a click.
        let moved = press.kind.moved || abs(value.translation.width) >= TimelineRules.clickDistance
        let position = snapped(timeline.place(atX: value.location.x), scale: scale)
        switch press.kind {
        case .mark:
            filmDrag = (.mark(moved: moved), value.startLocation, press.place, press.markBefore)
            // Both edges of a new mark snap.
            if moved { timeline.markSpan(from: snapped(press.place, scale: scale), to: position) }
        case .edge(let end, _):
            filmDrag = (.edge(end, moved: moved), value.startLocation, press.place, press.markBefore)
            if moved { timeline.moveMark(end, to: position) }
        }
    }

    /// What this press has turned into so far and where on the film it began. For a press
    /// that has just begun, what it is on.
    private func held(
        by value: DragGesture.Value, scale: TimelineScale
    ) -> (kind: FilmDrag, place: MediaTime, markBefore: TimelineMark?) {
        if let filmDrag, filmDrag.start == value.startLocation {
            return (filmDrag.kind, filmDrag.place, filmDrag.markBefore)
        }
        let x = value.startLocation.x
        return (pressed(atX: x, scale: scale), timeline.place(atX: x), timeline.mark)
    }

    private func filmReleased(_ value: DragGesture.Value, scale: TimelineScale) {
        let press = held(by: value, scale: scale)
        if !press.kind.moved {
            // The film may have moved under a press that did not: the line is looked for
            // where the press began on the film, not on the screen.
            switch timeline.line(atX: scale.x(of: press.place), scale: scale) {
            case .splice(let id): timeline.selectSplice(id)
            case .split(let id): timeline.selectSplit(id)
            default: timeline.clickFilm(at: press.place)
            }
        } else if timeline.mark != press.markBefore {
            // A drag that marked a span or moved an edge: VoiceOver hears where it ended.
            // One that changed nothing, as while an MP4 saves, says nothing.
            timeline.markSettled()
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
            film.splices.map { scale.x(of: $0.position) }, to: x, within: TimelineModel.lineReach)
        return place.map { film.splices[$0] }
    }

    private static let filmBottom = TimelineDrawing.filmTop + TimelineDrawing.filmHeight
    /// The splice labels' row ends here.
    private static let labelsBottom = TimelineDrawing.labelsTop + 16
}

/// A click or drag anywhere in the ruler moves the playhead. VoiceOver reads the ruler as
/// the playhead's slider and moves it a second at a time. A view of its own, so that only
/// it is redrawn as the playhead moves, not the whole strip.
private struct TimelineRuler: View {
    let timeline: TimelineModel
    let space: String
    /// True while the pointer holds the playhead. It falls back on a cancelled drag too.
    @GestureState private var isHeld = false

    var body: some View {
        Color.clear
            .frame(height: TimelineDrawing.rulerHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                    .updating($isHeld) { _, held, _ in held = true }
                    .onChanged { timeline.movePlayhead(to: timeline.place(atX: $0.location.x)) }
            )
            .onChange(of: isHeld) { _, held in timeline.isPlayheadHeld = held }
            .accessibilityElement()
            .accessibilityLabel("Playhead")
            .accessibilityValue(timeline.spokenPlayhead)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: timeline.stepPlayhead(seconds: 1)
                case .decrement: timeline.stepPlayhead(seconds: -1)
                @unknown default: break
                }
            }
    }
}

/// The buttons of the film's parts or of the zooms, for the keyboard and VoiceOver: what
/// shows and what the pointer presses don't use them. They are laid out for `viewport`, where
/// the film last stood still, so a scroll or a drag leaves them as they are.
private struct TimelineButtons: View, Equatable {
    enum Kind { case film, zooms }

    let kind: Kind
    let timeline: TimelineModel
    let viewport: TimelineViewport
    let width: Double
    /// Handed over, because reading it here would lay the buttons out again at each step of
    /// marking a span.
    let selected: String?
    /// The one that has the keyboard, and the one VoiceOver is on. Those around them get a
    /// button too.
    let near: [String?]
    let focused: FocusState<String?>.Binding
    let spoken: AccessibilityFocusState<String?>.Binding

    /// The film and the zooms are observed in the body.
    nonisolated static func == (one: TimelineButtons, other: TimelineButtons) -> Bool {
        one.kind == other.kind && one.timeline === other.timeline && one.viewport == other.viewport
            && one.width == other.width && one.selected == other.selected && one.near == other.near
    }

    var body: some View {
        let film = timeline.film
        let scale = viewport.scale(for: film, in: width)
        ZStack(alignment: .topLeading) {
            switch kind {
            case .film:
                // A piece too narrow to have a place of its own between its lines is left out.
                let parts = timeline.filmParts.filter {
                    !$0.isPiece || $0.span.length.seconds * scale.pointsPerSecond >= 8 || $0.id == selected
                        || near.contains($0.id)
                }
                ForEach(inReach(parts, at: \.middle, scale: scale)) { part in
                    button(part.id, at: Self.place(of: part, scale: scale, width: width)) {
                        timeline.select(part: part)
                    } delete: {
                        timeline.delete(part: part)
                    }
                    .accessibilityLabel(timeline.spoken(part))
                    .accessibilityAddTraits(part.id == selected ? .isSelected : [])
                }
            case .zooms:
                ForEach(inReach(timeline.zooms, at: \.span.start, scale: scale)) { zoom in
                    button(zoom.id, at: Self.place(of: zoom, scale: scale, width: width)) {
                        timeline.selectZoom(zoom.id)
                    } delete: {
                        timeline.remove(zoom: zoom.id)
                    }
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                        let arrow: ZoomArrow =
                            switch press.key {
                            case .leftArrow: .left
                            case .rightArrow: .right
                            case .upArrow: .up
                            default: .down
                            }
                        let isTaken = timeline.press(
                            arrow, onZoom: zoom.id, shift: press.modifiers.contains(.shift),
                            command: press.modifiers.contains(.command), isRepeat: press.phase == .repeat)
                        return isTaken ? .handled : .ignored
                    }
                    .accessibilityLabel(timeline.spokenZoom(zoom))
                    .accessibilityAddTraits(zoom.id == selected ? .isSelected : [])
                    .accessibilityAction(named: "Remove") { timeline.remove(zoom: zoom.id) }
                    .accessibilityAction(named: "Whole video") { timeline.zoomWholeVideo(with: zoom.id) }
                }
            }
        }
    }

    private func button(
        _ id: String, at place: CGRect, press: @escaping () -> Void, delete: @escaping () -> Void
    ) -> some View {
        Button(action: press) { Color.clear }
            .buttonStyle(TimelinePartStyle())
            .focused(focused, equals: id)
            .accessibilityFocused(spoken, equals: id)
            .frame(width: place.width, height: place.height)
            .onKeyPress(keys: [.delete, .deleteForward]) { press in
                // Once for each press: the next piece has the keyboard then, and would go too.
                if press.phase == .down { delete() }
                return .handled
            }
            .position(x: place.midX, y: place.midY)
            .allowsHitTesting(false)
    }

    /// Where a part's button is: a piece's is the part of it that shows, and a line's is
    /// 24 pt round it. One scrolled out of view waits at the edge it is past, still in reach
    /// of Tab and VoiceOver; taking the keyboard brings it into view.
    static func place(of part: FilmPart, scale: TimelineScale, width: Double) -> CGRect {
        let left = min(max(scale.x(of: part.span.start), 0), width)
        guard part.isPiece else { return CGRect(x: left - 12, y: 24, width: 24, height: 108) }
        let shown = max(min(max(scale.x(of: part.span.end), 0), width) - left, 2 * Strokes.mark)
        return CGRect(
            x: min(left, width - shown), y: TimelineDrawing.filmTop - 2, width: shown,
            height: TimelineDrawing.filmHeight + 4)
    }

    /// Where a zoom's button is: the part of its box that shows, or the edge it is past.
    static func place(of zoom: FilmZoom, scale: TimelineScale, width: Double) -> CGRect {
        let box = ZoomLaneDrawing.box(zoom, scale: scale)
        let (left, right) = (min(max(box.left, 0), width), min(max(box.right, 0), width))
        let shown = max(right - left, 2 * Strokes.mark)
        return CGRect(
            x: (left + right - shown) / 2, y: ZoomLaneDrawing.top, width: shown, height: ZoomLaneDrawing.height)
    }

    /// Those that get a button, by their places on the film. A long film can have hundreds
    /// of cuts and zooms, and then only some near the view, or near the one that has the
    /// keyboard or VoiceOver.
    private func inReach<Part: Identifiable>(
        _ parts: [Part], at place: (Part) -> MediaTime, scale: TimelineScale
    ) -> [Part] where Part.ID == String {
        func numbers(of ids: [String?]) -> Set<Int> {
            Set(ids.compactMap { id in parts.firstIndex { $0.id == id } })
        }
        return TimelineLayout.inReach(
            partsAt: parts.map(place), scale: scale, fit: viewport.fit(for: timeline.film, in: width), width: width,
            selected: numbers(of: [selected]), near: numbers(of: near)
        ).map { parts[$0] }
    }
}

/// A part of the timeline that is pressed where it is drawn: no look of its own. The strip
/// draws the focus box.
private struct TimelinePartStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
    }
}

/// The focus box round a part of the timeline, 2 pt outside what is drawn of it.
struct TimelineFocusBox: View {
    /// How far what is drawn reaches past the part, on every side.
    var reach = 0.0

    var body: some View {
        Rectangle()
            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
            .padding(-(reach + Strokes.focus + Strokes.focusOffset))
    }
}

/// The strip's drawing, with the film on its way while a cut closes or a put back opens.
/// `progress` is animated, so this is drawn again for each step and the rest of the strip
/// is not. What is pressed is where it will be when the film lands.
private struct FilmInMotion: View, Animatable {
    /// How far the move has come, from 0, as the film was, to 1, where it lands.
    var progress: Double
    /// How far down the film the line of `newSplit` has come, from 0 to 1.
    var lineProgress: Double
    let motion: TimelineMotion?
    let film: TimelineFilm
    let scale: TimelineScale
    let viewport: TimelineViewport
    let width: Double
    let mark: TimelineMark?
    let piece: TimelineMark?
    let selectedSplice: String?
    let selectedSplit: String?
    let newSplit: String?
    /// The project's zooms, and those that play once the film has landed.
    let zooms: (settings: ZoomSettings, playing: [ZoomRegion])
    let hasZoomLane: Bool
    let selectedZoom: String?
    let focusedZoom: String?
    let frameAspect: Double
    let editor: EditorModel
    let frames: FilmFrames

    // SwiftUI may read and set this off the main actor.
    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, lineProgress) }
        set { (progress, lineProgress) = (newValue.first, newValue.second) }
    }

    var body: some View {
        // The frames for the film where it lands, read from left to right as they come
        // into view. Each one read draws this again, and not the rest of the strip.
        let places = FilmFrameLayout.places(
            on: film, scale: scale, frameWidth: FilmFrameLayout.height * frameAspect, from: -TimelineDrawing.bleed,
            to: width + TimelineDrawing.bleed, isPlaying: editor.playback?.isPlaying ?? false)
        let motion = progress < 1 ? motion : nil
        let moving = motion?.timeline(at: progress)
        let shown = moving.map(TimelineFilm.init) ?? film
        // A zoom whose footage goes gets narrower with it.
        let playing = moving.map { zooms.settings.playing(in: $0.keptSegments) } ?? zooms.playing
        let shownScale = motion == nil ? scale : viewport.scale(for: shown, in: width)
        TimelineDrawing(
            film: shown, scale: shownScale, mark: mark, piece: piece, selectedSplice: selectedSplice,
            selectedSplit: selectedSplit, newSplit: newSplit, newSplitLength: lineProgress, frameAspect: frameAspect,
            movingSplices: motion?.moving ?? [], movingRuns: motion?.runs(of: shown), frames: frames.pictures
        )
        .overlay {
            // The lane fades in and out in its place. Its row is there either way.
            ZStack {
                if hasZoomLane {
                    ZoomLaneDrawing(
                        zooms: shown.zooms(playing), scale: shownScale, selected: selectedZoom, focused: focusedZoom,
                        isMoving: motion != nil
                    )
                    .transition(.opacity)
                }
            }
            .animation(.clamp(), value: hasZoomLane)
        }
        // Also when only the earliest moment allowed changes (a splice or a trim moved within
        // a grid step), so a frame from footage now cut is read again. So is one from a while
        // before its moment, read while the video played, once it is paused.
        .onChange(of: places.map { [$0.moment, $0.earliest] }, initial: true) {
            frames.show(places) { [editor] in
                try PreviewMovie.file(editor.project.recording.video, in: editor.package.currentURL)
            }
        }
    }
}

/// Keeps a playing playhead in view on a zoomed film. It is a view of its own, like the
/// playhead, so the strip is not laid out again for every frame of playback.
private struct PlayheadFollower: View {
    let timeline: TimelineModel

    var body: some View {
        Color.clear
            .onChange(of: timeline.playhead) { old, _ in timeline.playheadPlayed(from: old) }
            // However playing starts (Space, the bar's Play, a click on the preview), the
            // playhead comes into view.
            .onChange(of: timeline.editor.playback?.isPlaying ?? false) { _, playing in
                timeline.playingChanged(playing)
            }
            .accessibilityHidden(true)
    }
}

/// Hears scrolls and pinches over the timeline. SwiftUI has no gesture for a scroll on
/// macOS, so a view behind the strip watches the scroll and magnify events that come to
/// ClipCut's own windows and takes those over its frame.
private struct TimelineScrollCatcher: NSViewRepresentable {
    /// What was asked for, and how far across the view the pointer is. False hands the
    /// event on, as when the film has nowhere further to go.
    let onScroll: (TimelineScroll, Double) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.onScroll = onScroll
    }

    static func dismantleNSView(_ view: Catcher, coordinator: ()) {
        view.stopWatching()
    }

    final class Catcher: NSView {
        var onScroll: ((TimelineScroll, Double) -> Bool)?
        private var monitor: Any?
        /// Whether the trackpad gesture under way began with ⌘ held, as a zoom. Its
        /// momentum after the fingers lift neither zooms nor moves the film.
        private var isZoomGesture = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                let (window, place) = (event.windowNumber, event.locationInWindow)
                if event.type == .scrollWheel, !event.momentumPhase.isEmpty {
                    // AppKit calls a local monitor on the main thread.
                    let isZoom = MainActor.assumeIsolated { self?.isZoomGesture ?? false }
                    if isZoom { return MainActor.assumeIsolated { self?.isOver(window, place) ?? false } ? nil : event }
                } else if event.type == .scrollWheel, event.phase.contains(.began) {
                    let command = event.modifierFlags.contains(.command)
                    MainActor.assumeIsolated { self?.isZoomGesture = command }
                }
                let scroll =
                    event.type == .magnify
                    ? TimelineScroll(magnification: event.magnification)
                    : TimelineScroll(
                        deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                        isPrecise: event.hasPreciseScrollingDeltas, command: event.modifierFlags.contains(.command))
                let taken = MainActor.assumeIsolated { self?.take(scroll, inWindow: window, at: place) ?? false }
                return taken ? nil : event
            }
        }

        /// Never the target of a click: the strip's own parts are in front.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// A view freed without being dismantled still stops watching.
        isolated deinit {
            stopWatching()
        }

        private func take(_ scroll: TimelineScroll?, inWindow number: Int, at place: NSPoint) -> Bool {
            guard let scroll, isOver(number, place) else { return false }
            return onScroll?(scroll, convert(place, from: nil).x) ?? false
        }

        /// Whether a point in the window numbered `number` is over this view.
        private func isOver(_ number: Int, _ place: NSPoint) -> Bool {
            guard let window, window.windowNumber == number else { return false }
            return bounds.contains(convert(place, from: nil))
        }
    }
}

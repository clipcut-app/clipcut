import ClipCutCore

/// What a press on a zoom's box takes hold of.
enum ZoomGrip: Equatable, Sendable {
    case whole
    case end(TimelineRules.End)
}

/// A zoom being dragged, as it was when it was pressed. Each step of the drag is worked out
/// from there, so a zoom that was stopped or snapped goes back to where the pointer has it.
struct ZoomDrag {
    let grip: ZoomGrip
    let zoom: FilmZoom
    let range: TimeRange
    let room: ZoomRoom
    /// Where the playhead was on the film.
    let playhead: MediaTime
    /// The editor's count of edits after the drag's last change, nil before its first. Another
    /// edit since then is not joined.
    var edits: Int?
}

/// A key that changes the selected zoom. Its repeats are one step for Undo.
enum ZoomNudge: Equatable, Sendable {
    case move(id: String)
    case resize(id: String)
    case level(id: String)
    case picture(id: String)
}

enum ZoomArrow: Sendable {
    case left, right, up, down

    var isUpOrDown: Bool { self == .up || self == .down }
}

extension TimelineModel {
    /// The selected zoom as the project has it.
    var selectedRegion: ZoomRegion? {
        guard let id = selectedZoom?.id else { return nil }
        return playingZooms.first { $0.id == id }
    }

    private var frame: MediaTime {
        MediaTime(nanoseconds: 1_000_000_000 / Int64(max(editor.playback?.plan.framesPerSecond ?? 60, 1)))
    }

    // MARK: Add

    /// Where a new zoom goes: over the marked span or the selected piece, or else at the
    /// playhead.
    private var newZoom: ZoomRules.NewZoom {
        if let span = mark ?? selectedPiece { return ZoomRules.newZoom(over: span, in: zoomSettings, on: film) }
        return ZoomRules.newZoom(at: playhead, in: zoomSettings, playing: playingZooms, on: film)
    }

    /// Add zoom is on. While the video plays it stays on, and does not blink at each zoom
    /// that goes by.
    var canAddZoom: Bool {
        guard editor.takesEdits, let playback = editor.playback else { return false }
        if playback.isPlaying, mark == nil, selectedPiece == nil { return true }
        if case .range = newZoom { return true }
        return false
    }

    /// What the Add zoom button says when the pointer rests on it: what it does, or why it is
    /// off.
    var addZoomTip: String {
        let isSpan = mark != nil || selectedPiece != nil
        let tip = isSpan ? "Zoom in on the marked span (A)" : "Zoom in here (A)"
        guard editor.takesEdits, !canAddZoom else { return tip }
        switch newZoom {
        case .range: return tip
        case .hereAlready: return "There is a zoom here already."
        case .noRoom: return "No room between these two zooms."
        case .tooShort: return "A zoom needs at least 1 s."
        }
    }

    /// A, or the Add zoom button: a zoom over the marked span, or one that has just closed in
    /// at the playhead. It is selected. Without the pointer to follow it is held still.
    func addZoom() {
        guard editor.takesEdits, let playback = editor.playback else { return }
        playback.pause()
        guard case .range(let range) = newZoom else { return }
        let focus = editor.hasPointerData ? nil : NormalizedPoint(x: 0.5, y: 0.5)
        guard applyToZooms(.addZoom(range: range, scale: ZoomRules.standardLevel, focus: focus)),
            let id = editor.project.zoom.regions.last?.id
        else { return }
        select(.zoom(id))
        showClose()
        if let zoom = selectedZoom { say(.zoomAdded(from: output(zoom.span.start), to: output(zoom.span.end))) }
    }

    // MARK: Select

    /// A click on a zoom selects it and shows it fully close. A second click lets go.
    func selectZoom(_ id: String) {
        guard editor.takesEdits, zooms.contains(where: { $0.id == id }) else { return }
        guard selection != .zoom(id) else { return clearSelection() }
        select(.zoom(id))
        showClose()
    }

    /// Puts the playhead where the selected zoom is fully close, unless it is there already:
    /// at the zoom's start the picture is still whole, and a new level would not show.
    func showClose() {
        guard let zoom = selectedZoom, let region = selectedRegion else { return }
        let close = ZoomRules.closePlace(of: region.range, at: zoom.span, frame: frame, on: film)
        // A frame's time is rounded down to a nanosecond.
        if playhead + MediaTime(nanoseconds: 1) < close || playhead >= zoom.span.end {
            editor.playback?.seek(atOrAfter: output(close))
        }
        revealPlayhead()
    }

    private func output(_ place: MediaTime) -> MediaTime { film.outputTime(at: place) }

    private var changed: TimelineSpeech? {
        selectedZoom.map { .zoomChanged(from: output($0.span.start), to: output($0.span.end)) }
    }

    // MARK: Drag

    /// A zoom is taken hold of, once the pointer has moved far enough not to be a click. It is
    /// selected. Until `endZoomDrag`, its moves are one step for Undo.
    func beginZoomDrag(_ id: String, _ grip: ZoomGrip) {
        guard editor.takesEdits, let zoom = zooms.first(where: { $0.id == id }),
            let region = playingZooms.first(where: { $0.id == id })
        else { return }
        editor.playback?.pause()
        select(.zoom(id))
        zoomDrag = ZoomDrag(grip: grip, zoom: zoom, range: region.range, room: room(of: region), playhead: playhead)
    }

    /// The zoom follows the pointer, which is `distance` along the film from where it was
    /// pressed. Its ends snap to the playhead, to lines and to the handles within `reach`.
    func dragZoom(by distance: MediaTime, snappingWithin reach: MediaTime) {
        guard editor.takesEdits, let drag = zoomDrag, selection == .zoom(drag.zoom.id), let region = selectedRegion
        else { return }
        let places = [drag.playhead, film.start, film.end] + film.lines
        let span = drag.zoom.span
        let moved: TimeRange?
        switch drag.grip {
        case .whole:
            let distance = ZoomRules.snap(span, movedBy: distance, to: places, within: reach)
            moved = ZoomRules.move(drag.zoom, by: distance, in: drag.room)
        case .end(let end):
            let place = TimelineRules.snap(
                (end == .start ? span.start : span.end) + distance, to: places, within: reach)
            moved = ZoomRules.resize(drag.zoom, end, to: place, from: drag.range, in: drag.room)
        }
        let range = moved ?? drag.range
        if range != region.range,
            applyToZooms(.setZoomRange(id: region.id, range: range), mergingWithLast: drag.edits == editor.edits)
        {
            zoomDrag?.edits = editor.edits
        }
        holdZoom(drag.grip)
    }

    /// The preview shows the frame under a dragged end, or how the zoom looks while all of it
    /// moves.
    private func holdZoom(_ grip: ZoomGrip) {
        guard let zoom = selectedZoom, let region = selectedRegion else { return }
        let place =
            switch grip {
            case .whole: ZoomRules.closePlace(of: region.range, at: zoom.span, frame: frame, on: film)
            case .end(.start): zoom.span.start
            case .end(.end): zoom.span.end
            }
        editor.playback?.hold(.frame(output(place)))
    }

    /// The zoom is let go.
    func endZoomDrag() {
        guard let drag = zoomDrag else { return }
        zoomDrag = nil
        editor.playback?.hold(nil)
        showClose()
        if drag.edits != nil, let changed { say(changed) }
    }

    private func room(of region: ZoomRegion) -> ZoomRoom {
        ZoomRoom(
            around: region.range.start, leavingOut: region.id, in: zoomSettings, playing: playingZooms, on: film)
    }

    // MARK: Keys

    /// An arrow key moves the selected zoom by frames of the video, or only its right end. A
    /// key held down repeats, and its repeats join the first press as one step for Undo.
    func nudgeZoom(frames: Int, rightEndOnly: Bool = false, isRepeat: Bool = false) {
        guard editor.takesEdits, zoomDrag == nil, let zoom = selectedZoom, let region = selectedRegion,
            let rate = editor.playback?.plan.framesPerSecond, rate > 0
        else { return }
        let frames = Int64(min(max(frames, -600), 600))
        let distance = MediaTime(nanoseconds: frames * 1_000_000_000 / Int64(rate))
        let room = room(of: region)
        let range =
            rightEndOnly
            ? ZoomRules.resize(zoom, .end, to: zoom.span.end + distance, from: region.range, in: room)
            : ZoomRules.move(zoom, by: distance, in: room)
        let press: ZoomNudge = rightEndOnly ? .resize(id: zoom.id) : .move(id: zoom.id)
        guard let range, nudge(press, .setZoomRange(id: zoom.id, range: range), isRepeat: isRepeat) else { return }
        showClose()
        if let changed { zoomMoved(say: changed) }
    }

    /// ↑ and ↓ change the selected zoom's level by a tenth.
    private func nudgeLevel(by steps: Int, isRepeat: Bool) {
        guard let region = selectedRegion else { return }
        let level = InspectorSlider.level.value(region.scale, movedBy: steps)
        guard level != region.scale,
            nudge(.level(id: region.id), .setZoomScale(id: region.id, scale: level), isRepeat: isRepeat)
        else { return }
        showClose()
        zoomMoved(say: .zoomLevel(level))
    }

    /// An arrow on the zoom that has the keyboard, which is selected first: ← and → move it by
    /// a frame, or a second with Shift, and with ⌘ only its right end. Returns false for a key
    /// that has no meaning here.
    func press(_ arrow: ZoomArrow, onZoom id: String, shift: Bool, command: Bool, isRepeat: Bool) -> Bool {
        guard editor.takesEdits, zooms.contains(where: { $0.id == id }) else { return false }
        if arrow.isUpOrDown, command { return false }
        if selection != .zoom(id) { selectZoom(id) }
        let frames = shift ? editor.playback?.plan.framesPerSecond ?? 0 : 1
        switch arrow {
        case .left: nudgeZoom(frames: -frames, rightEndOnly: command, isRepeat: isRepeat)
        case .right: nudgeZoom(frames: frames, rightEndOnly: command, isRepeat: isRepeat)
        case .up: nudgeLevel(by: 1, isRepeat: isRepeat)
        case .down: nudgeLevel(by: -1, isRepeat: isRepeat)
        }
        return true
    }

    func nudge(_ press: ZoomNudge, _ command: EditCommand, isRepeat: Bool) -> Bool {
        let joins = isRepeat && nudgedZoom.map { $0 == (press, editor.edits) } ?? false
        guard applyToZooms(command, mergingWithLast: joins) else { return false }
        nudgedZoom = (press, editor.edits)
        return true
    }

    // MARK: What it shows

    /// The selected zoom follows the pointer. Otherwise it is held still.
    var followsPointer: Bool {
        guard let region = selectedRegion else { return false }
        return region.focus == nil
    }

    /// Follow the pointer needs the recording's pointer to be turned on. It can always be
    /// turned off.
    var canSetFollowing: Bool { editor.takesEdits && (editor.hasPointerData || followsPointer) }

    /// Held still, the zoom keeps what it shows now.
    func setFollowsPointer(_ follows: Bool) {
        guard canSetFollowing, follows != followsPointer, let id = selectedZoom?.id else { return }
        showClose()
        let focus = follows ? nil : editor.view(atOutput: editor.playback?.playhead ?? .zero).center
        _ = applyToZooms(.setZoomFocus(id: id, focus: focus))
    }

    /// What the selected zoom shows can be chosen on the picture: it is held still.
    var canMovePicture: Bool { editor.takesEdits && selectedRegion?.focus != nil }

    /// The picture is taken hold of. The zoom shows fully close, so what moves is what it shows.
    func beginPictureDrag() {
        guard canMovePicture, let region = selectedRegion, let focus = region.focus else { return }
        editor.playback?.pause()
        showClose()
        pictureDrag = (region.id, Self.shown(focus, at: region.scale), nil)
    }

    /// The picture follows the pointer, which has gone this far to the right and down, as a
    /// share of the recording's size on screen. All of a drag is one step for Undo.
    func dragPicture(byX x: Double, y: Double) {
        guard let drag = pictureDrag, canMovePicture, let region = selectedRegion, region.id == drag.id,
            x.isFinite, y.isFinite
        else { return }
        let focus = NormalizedPoint(x: drag.from.x - x / region.scale, y: drag.from.y - y / region.scale)
        let command = EditCommand.setZoomFocus(id: region.id, focus: Self.shown(focus, at: region.scale))
        if applyToZooms(command, mergingWithLast: drag.edits == editor.edits) { pictureDrag?.edits = editor.edits }
    }

    /// ⌥ with an arrow: the zoom looks this way by 1% of the recording, or by 10% with Shift.
    func nudgePicture(x: Double, y: Double, isFar: Bool, isRepeat: Bool) {
        guard canMovePicture, let region = selectedRegion, let focus = region.focus else { return }
        showClose()
        let step = isFar ? 0.1 : 0.01
        let from = Self.shown(focus, at: region.scale)
        let next = Self.shown(NormalizedPoint(x: from.x + x * step, y: from.y + y * step), at: region.scale)
        // What shows, not the stored focus: that may be past what this level reaches.
        guard next != from else { return }
        _ = nudge(.picture(id: region.id), .setZoomFocus(id: region.id, focus: next), isRepeat: isRepeat)
    }

    /// The middle of what a zoom on `focus` shows: it never looks past the recording's edge.
    private static func shown(_ focus: NormalizedPoint, at scale: Double) -> NormalizedPoint {
        let margin = 0.5 / max(scale, 1)
        func inside(_ value: Double) -> Double { min(max(value, margin), 1 - margin) }
        return NormalizedPoint(x: inside(focus.x), y: inside(focus.y))
    }

    // MARK: All of it

    /// VoiceOver's Whole video on a zoom, chosen or not.
    func zoomWholeVideo(with id: String) {
        if selection != .zoom(id) { selectZoom(id) }
        if selection == .zoom(id) { zoomWholeVideo() }
    }

    /// Whole video is on: the selected zoom doesn't cover the whole recording yet.
    var canZoomWholeVideo: Bool {
        guard editor.takesEdits, let region = selectedRegion else { return false }
        return region.range != TimeRange(start: .zero, end: film.sourceDuration)
    }

    /// The Whole video button: the selected zoom plays from end to end, in place of the others.
    func zoomWholeVideo() {
        guard canZoomWholeVideo, let id = selectedZoom?.id, applyToZooms(.zoomWholeRecording(id: id)) else { return }
        showClose()
        if let changed { say(changed) }
    }

    /// The level "Use 2× for every zoom" gives them all: the selected zoom's, while another
    /// that shows has a different one.
    var levelForEveryZoom: Double? {
        guard editor.takesEdits, let level = selectedZoom?.scale, zooms.contains(where: { $0.scale != level })
        else { return nil }
        return level
    }

    /// Gives every zoom the selected one's level, also those that don't show.
    func levelEveryZoom() {
        guard let level = levelForEveryZoom else { return }
        _ = applyToZooms(.setEveryZoomScale(level))
    }
}

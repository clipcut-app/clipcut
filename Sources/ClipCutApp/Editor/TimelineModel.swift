import ClipCutCore
import Foundation
import Observation

/// A zoom as it shows on the film.
struct FilmZoom: Equatable, Identifiable, Sendable {
    let id: String
    /// Where it is on the film, between the handles.
    let span: TimeRange
    let scale: Double
}

extension TimelineFilm {
    /// Where `playing`, the zooms that play, are on the film, in order.
    func zooms(_ playing: [ZoomRegion]) -> [FilmZoom] {
        playing.compactMap { region in
            stretch(ofSource: region.range).map { FilmZoom(id: region.id, span: $0, scale: region.scale) }
        }
    }
}

/// What the timeline shows and does in one editor window: the film, what is selected on
/// it, and the trims, cuts and put backs. Every edit goes through the editor's model, so
/// each is one step for Undo.
@MainActor @Observable
final class TimelineModel {
    let editor: EditorModel

    /// One thing is selected at a time.
    enum Selection: Equatable {
        case mark(TimelineMark)
        case splice(String)
        /// A piece between two lines. C still cuts it at the playhead, as it would with
        /// nothing selected, so a piece is not a mark.
        case piece(TimelineMark)
        case split(String)
        case zoom(String)
    }

    /// The selection, the change to the trim or cuts it was made at, and the number of
    /// saves started by then. A later change lets go of it; an edit to the look does not.
    /// A zoom stays selected through its own edits and is let go once it no longer plays.
    private var chosen: (selection: Selection, change: Int, save: Int)?
    /// The handle being dragged, the editor's count of edits after the drag's last change
    /// (nil before its first), and where the playhead was on the film when the handle was
    /// pressed. Another edit since then (a key pressed during the drag) is not joined.
    private var dragged: (end: TimelineRules.End, edits: Int?, place: MediaTime)?
    /// The handle an arrow key last moved, and the editor's count of edits after it.
    private var nudged: (end: TimelineRules.End, edits: Int)?
    /// The zoom being dragged on its lane, if any.
    var zoomDrag: ZoomDrag?
    /// The zoom whose picture is being dragged, where it looked when it was pressed, and the
    /// editor's count of edits after the drag's last change, as in `zoomDrag`.
    @ObservationIgnored var pictureDrag: (id: String, from: NormalizedPoint, edits: Int?)?
    /// The zoom that a key last moved or resized, and the editor's count of edits after it.
    @ObservationIgnored var nudgedZoom: (press: ZoomNudge, edits: Int)?
    @ObservationIgnored private var zoomMoves = 0
    /// The last thing VoiceOver was told, and its number: the same words twice are two.
    private(set) var said: (speech: TimelineSpeech, number: Int)?
    /// The last cut or put back as a move of the film, its number, and the count of
    /// timeline changes it left.
    private var moved: (motion: TimelineMotion, number: Int, change: Int)?
    /// The last split made at the playhead, and the editor's count of edits after it, which
    /// numbers it: the strip draws in each new one.
    private(set) var lastSplit: (id: String, edits: Int)?
    /// The last few splits made at the playhead, and the project as each left it. While it is
    /// still so, or is again after Undo, the next one selects the piece between the two. A
    /// split made after another edit drops the ones before that edit, also for Undo.
    @ObservationIgnored private var recentSplits: [(time: MediaTime, project: Project)] = []
    /// What the readout says for a few seconds after a cut or a removed zoom.
    private var notice: (readout: TimelineReadout, number: Int, change: Int, zoomChange: Int)?
    /// How far the film is zoomed in and where along it the strip is scrolled.
    private(set) var viewport = TimelineViewport() {
        didSet { if viewport != oldValue { viewMoved() } }
    }
    /// The same, as it was when the film last stood still. The buttons of the splices and the
    /// zooms go by it: there can be many, and moving them at every step of a scroll would
    /// slow it down.
    private(set) var restingViewport = TimelineViewport()
    /// How wide the strip is on screen, in points. Zero until it is.
    private(set) var stripWidth = 0.0
    /// True while the pointer holds the playhead in the ruler. A playing playhead is not
    /// followed then: the pointer says where it is.
    @ObservationIgnored var isPlayheadHeld = false
    @ObservationIgnored private var notices = 0
    @ObservationIgnored private var viewMoves = 0
    @ObservationIgnored private var cache: (change: Int, film: TimelineFilm)?
    @ObservationIgnored private var zoomCache:
        (change: Int, zoomChange: Int, shown: (playing: [ZoomRegion], zooms: [FilmZoom]))?
    @ObservationIgnored var partsCache: (change: Int, parts: [FilmPart])?
    @ObservationIgnored private var zoomSettingsCache: (zoomChange: Int, settings: ZoomSettings)?
    @ObservationIgnored private let noticeTime: Duration

    /// Width over height of the recording, for the frames' places on the film. It is read
    /// once, since a recording keeps its size, so the strip that draws with it is not drawn
    /// again for every edit to the look.
    let frameAspect: Double

    init(editor: EditorModel, noticeTime: Duration = .seconds(4)) {
        self.editor = editor
        self.noticeTime = noticeTime
        let recording = editor.project.recording
        let hasSize = recording.pixelWidth > 0 && recording.pixelHeight > 0
        frameAspect =
            hasSize ? min(max(Double(recording.pixelWidth) / Double(recording.pixelHeight), 0.25), 4) : 16.0 / 9
        editor.onZoomsChange = { [weak self] in self?.letGoOfLostZoom() }
    }

    // MARK: What shows

    /// The project's timeline as a strip of film.
    var film: TimelineFilm {
        let change = editor.timelineChanges
        if let cache, cache.change == change { return cache.film }
        let film = TimelineFilm(editor.project.timeline)
        cache = (change, film)
        return film
    }

    var selection: Selection? {
        guard let chosen, chosen.change == editor.timelineChanges else { return nil }
        return chosen.selection
    }

    var mark: TimelineMark? {
        if case .mark(let mark) = selection { mark } else { nil }
    }

    var selectedSplice: TimelineFilm.Splice? {
        guard case .splice(let id) = selection else { return nil }
        return film.splices.first { $0.id == id }
    }

    var selectedPiece: TimelineMark? {
        if case .piece(let piece) = selection { piece } else { nil }
    }

    var selectedSplit: TimelineFilm.Split? {
        guard case .split(let id) = selection else { return nil }
        return film.splits.first { $0.id == id }
    }

    /// The zooms that show on the film, in order: those that play in the finished video.
    var zooms: [FilmZoom] { zoomsShown.zooms }

    /// The same as the project has them.
    var playingZooms: [ZoomRegion] { zoomsShown.playing }

    /// Kept until the timeline or the zooms change: with the most zooms a project can hold,
    /// finding out which play takes longer than a step of the playhead should.
    private var zoomsShown: (playing: [ZoomRegion], zooms: [FilmZoom]) {
        let (change, zoomChange) = (editor.timelineChanges, editor.zoomChanges)
        if let zoomCache, zoomCache.change == change, zoomCache.zoomChange == zoomChange { return zoomCache.shown }
        let playing = editor.project.playingZooms
        let shown = (playing, film.zooms(playing))
        zoomCache = (change, zoomChange, shown)
        return shown
    }

    /// The zooms have a lane while there is one to show, or while clicks are zoomed in on.
    var hasZoomLane: Bool { zoomSettings.isEnabled || !zooms.isEmpty }

    /// The project's zooms. Kept until they change, so the strip that draws them is not
    /// drawn again for every edit to the look.
    var zoomSettings: ZoomSettings {
        let change = editor.zoomChanges
        if let zoomSettingsCache, zoomSettingsCache.zoomChange == change { return zoomSettingsCache.settings }
        let settings = editor.project.zoom
        zoomSettingsCache = (change, settings)
        return settings
    }

    var selectedZoom: FilmZoom? {
        guard case .zoom(let id) = selection else { return nil }
        return zooms.first { $0.id == id }
    }

    /// Where the playhead is on the film.
    var playhead: MediaTime {
        film.position(ofOutput: editor.playback?.playhead ?? .zero)
    }

    /// `00:12.40`, the playhead's time in the finished video.
    var timecode: String { TimelineText.timecode(editor.playback?.playhead ?? .zero) }
    /// `00:31.00`, the finished video's length.
    var total: String { TimelineText.timecode(film.finished) }

    /// The timeline takes trims, marks and cuts: not while an MP4 saves, and not for a
    /// recording too short to trim or cut.
    var takesEdits: Bool { editor.takesEdits && !TimelineRules.isTooShort(film) }

    /// The handle being dragged, if any.
    var trimming: TimelineRules.End? { dragged?.end }

    var readout: TimelineReadout {
        let film = film
        if let dragged {
            let length = dragged.end == .start ? film.trimmedFromStart : film.trimmedFromEnd
            // A trim that would read "0.0 s" says nothing yet.
            if length >= .milliseconds(50) { return .trimmed(dragged.end, length: length) }
        }
        if let mark {
            return .marked(length: mark.length, from: mark.start - film.start, to: mark.end - film.start)
        }
        if let selectedSplice { return .splice(removed: selectedSplice.removed.duration) }
        if let piece = selectedPiece {
            return .piece(length: piece.length, from: piece.start - film.start, to: piece.end - film.start)
        }
        if selectedSplit != nil { return .split }
        if let selectedZoom {
            return .zoom(from: selectedZoom.span.start - film.start, to: selectedZoom.span.end - film.start)
        }
        if let notice, notice.change == editor.timelineChanges {
            // Undo brings a removed zoom back, and the line about it goes.
            guard case .zoomRemoved = notice.readout, notice.zoomChange != editor.zoomChanges else {
                return notice.readout
            }
        }
        return TimelineRules.isTooShort(film) ? .tooShort : .hint
    }

    /// Cut is on: a span is marked and cutting it leaves enough film, or nothing is marked
    /// and the film can be cut at the playhead. While the video plays it stays on, and does
    /// not blink at each line that goes by.
    var canCut: Bool {
        guard takesEdits else { return false }
        if let mark { return TimelineRules.cut(mark, on: film) != nil }
        return editor.playback?.isPlaying == true || !isLineAtPlayhead
    }

    /// The film is cut already, or ends, less than a frame from the playhead. The last frame
    /// counts as the right handle.
    var isLineAtPlayhead: Bool { isLineAtPlayhead(countingEnds: true) }

    private func isLineAtPlayhead(countingEnds: Bool) -> Bool {
        guard let playback = editor.playback else { return true }
        let frame = MediaTime(nanoseconds: 1_000_000_000 / Int64(max(playback.plan.framesPerSecond, 1)))
        return TimelineRules.isLine(
            near: playheadPlace(for: .end), frame: frame, on: film, countingEnds: countingEnds)
    }

    /// Delete is on: a piece is selected and deleting it leaves enough film.
    var canDeletePiece: Bool {
        guard takesEdits, let selectedPiece else { return false }
        return TimelineRules.delete(selectedPiece, on: film) != nil
    }

    /// Join is there: a split is selected.
    var canJoin: Bool { editor.takesEdits && selectedSplit != nil }

    /// Cut is off although a span is marked, or Delete although a piece is selected: taking
    /// it out would leave too little film. The status line says so until an MP4 is saved,
    /// which has news of its own; selecting again brings it back.
    var cutLeavesTooLittle: Bool {
        guard takesEdits, let chosen, chosen.save == editor.saver.saveNumber, let span = mark ?? selectedPiece
        else { return false }
        return TimelineRules.leavesTooLittle(span, on: film)
    }

    /// The message under the preview: edits that could not be kept, then why Cut is off,
    /// then a rename that failed, then what the last save said.
    var status: EditorStatus? {
        editor.status ?? (cutLeavesTooLittle ? .tooLittleLeft : nil) ?? editor.renameStatus
            ?? editor.saver.status ?? editor.cutShort
    }

    /// What the last save said, on a line over the one about edits that can't be kept or a
    /// rename that failed. What stops the edits, such as a full disk, often stops the save too.
    /// A rename that failed takes the place of a save that went well.
    var statusOfSave: EditorStatus? {
        if editor.status != nil { return editor.saver.status }
        guard editor.renameStatus != nil, let save = editor.saver.status, !save.isSaved else { return nil }
        return save
    }

    /// What the Cut button says when the pointer rests on it.
    var cutTip: String {
        let isOff = takesEdits && !canCut
        if mark != nil { return isOff ? EditorStatus.tooLittleLeft.text : "Cut out the marked span (C)" }
        guard isOff else { return "Cut at the playhead (C)" }
        // At an end there is nothing to cut off.
        return isLineAtPlayhead(countingEnds: false)
            ? "The film is already cut here." : "Move the playhead to where you want to cut."
    }

    /// Put back is there: a splice is selected.
    var canPutBack: Bool { editor.takesEdits && selectedSplice != nil }

    /// Remove zoom is there: a zoom is selected.
    var canRemoveZoom: Bool { editor.takesEdits && selectedZoom != nil }

    // MARK: Closer and further

    /// The scale the strip is drawn with: the whole film, or closer once it is zoomed.
    var scale: TimelineScale { viewport.scale(for: film, in: stripWidth) }

    /// Zoom In is on until the film is as close as it gets.
    var canZoomIn: Bool { stripWidth > 0 && scale.pointsPerSecond < TimelineScale.mostPointsPerSecond }

    /// Zoom Out and Fit Timeline are on while the film is closer than the fit.
    var canZoomOut: Bool {
        stripWidth > 0 && scale.pointsPerSecond > TimelineScale(fitting: film, in: stripWidth).pointsPerSecond
    }

    /// The strip was laid out `width` points wide.
    func stripResized(to width: Double) {
        stripWidth = width.isFinite ? max(width, 0) : 0
    }

    /// ⌘= and ⌘−: twice or half as close, around the playhead.
    func zoomIn() { viewport.zoomIn(around: playhead, film: film, in: stripWidth) }
    func zoomOut() { viewport.zoomOut(around: playhead, film: film, in: stripWidth) }

    /// ⌘0: the whole film again.
    func fitTimeline() { viewport.fit() }

    /// A scroll or a pinch with the pointer `x` points across the strip. A pinch, or a
    /// scroll with ⌘, zooms around the pointer; a plain scroll moves along a zoomed film.
    /// False when the film had nowhere to go, so the event can carry on.
    func scrolled(_ scroll: TimelineScroll, atX x: Double) -> Bool {
        let before = viewport
        switch scroll {
        case .zoom(let factor): viewport.zoom(by: factor, around: x, film: film, in: stripWidth)
        case .move(let points): viewport.scroll(by: points, film: film, in: stripWidth)
        }
        return viewport != before
    }

    private func viewMoved() {
        viewMoves += 1
        let number = viewMoves
        Task { [weak self] in
            // Longer than the pause between two notches of a mouse wheel turned slowly.
            try? await Task.sleep(for: .milliseconds(500))
            self?.viewStoodStill(number)
        }
    }

    /// The film has not been scrolled or zoomed for a moment, unless it was again since.
    func viewStoodStill(_ number: Int) {
        if viewMoves == number { restingViewport = viewport }
    }

    /// Brings a place on the film into view, as when the keyboard goes to a handle or
    /// VoiceOver to a zoom. The buttons follow at once: that is where VoiceOver's outline is.
    func reveal(_ place: MediaTime) {
        viewport.reveal(place, film: film, in: stripWidth, isPlaying: false)
        restingViewport = viewport
    }

    /// The playhead jumped by a key, a cut or a put back: if that took it out of view, it
    /// is brought to the middle. A pointer in the strip moves the playhead without this,
    /// and so does an edit that only shifts it by part of a frame.
    func revealPlayhead() {
        viewport.reveal(playhead, film: film, in: stripWidth, isPlaying: false)
    }

    /// Playing started: the playhead is brought into view, wherever the film was scrolled.
    func playingChanged(_ isPlaying: Bool) {
        if isPlaying { revealPlayhead() }
    }

    /// The playhead moved on from `old` while playing: the view turns a page when it runs
    /// off the right edge. A playhead that was already out of view is left there, since
    /// the film was scrolled away from it and stays where it was put.
    /// Nor is one the pointer moves, in the ruler or with a trim handle that carries it.
    func playheadPlayed(from old: MediaTime) {
        guard editor.playback?.isPlaying == true, !isPlayheadHeld, trimming == nil else { return }
        let x = scale.x(of: old)
        guard x >= -0.5, x < stripWidth else { return }
        viewport.reveal(playhead, film: film, in: stripWidth, isPlaying: true)
    }

    /// The place on the film under a pointer `x` points across the strip. A pointer past
    /// either end of the strip counts as on that end, so a drag never asks for film that
    /// is out of view.
    func place(atX x: Double) -> MediaTime {
        scale.position(atX: min(max(x, 0), stripWidth))
    }

    // MARK: Playhead

    /// Moves the playhead to a place on the film, as a click or drag in the ruler does.
    func movePlayhead(to position: MediaTime) {
        guard editor.canPlay else { return }
        editor.playback?.seek(to: film.outputTime(at: position))
    }

    /// What a click at `x` on the film chooses in place of a piece: the splice or the split
    /// whose line is there.
    func line(atX x: Double, scale: TimelineScale) -> Selection? {
        let film = film
        let lines =
            (film.splices.map { ($0.position, Selection.splice($0.id)) }
            + film.splits.map { ($0.position, Selection.split($0.id)) }).sorted { $0.0 < $1.0 }
        let index = TimelineLayout.line(
            at: x, of: lines.map { scale.x(of: $0.0) }, from: scale.x(of: film.start), to: scale.x(of: film.end),
            within: Self.lineReach)
        return index.map { lines[$0].1 }
    }

    /// A click this close to a line chooses it: half the 24 pt the line takes up.
    static let lineReach = 12.0

    /// A click on the film lets go of the selection, moves the playhead there and selects
    /// the piece it is in. A film in one piece has none to select.
    func clickFilm(at position: MediaTime) {
        clearSelection()
        movePlayhead(to: position)
        let pieces = film.playedPieces
        guard takesEdits, pieces.count > 1, position >= film.start, position <= film.end else { return }
        select((pieces.first { position < $0.end } ?? pieces.last).map(Selection.piece))
    }

    /// ↑ and ↓: the playhead goes to the previous or next line or handle.
    func stepToStop(forward: Bool) {
        guard editor.canPlay, let playback = editor.playback else { return }
        let frame = MediaTime(nanoseconds: 1_000_000_000 / Int64(max(playback.plan.framesPerSecond, 1)))
        let stop =
            forward
            ? TimelineRules.stop(after: playback.playhead, frame: frame, on: film)
            : TimelineRules.stop(before: playback.playhead, on: film)
        if let stop { playback.seek(to: stop) }
        revealPlayhead()
    }

    /// `position` moved onto the playhead or a line closer than `distance`. While a
    /// handle is dragged it is the playhead's place at the press: a handle that passes
    /// the playhead carries it, and would otherwise snap to the playhead on itself.
    func snapped(_ position: MediaTime, within distance: MediaTime) -> MediaTime {
        let film = film
        let playhead = dragged?.place ?? playhead
        return TimelineRules.snap(
            position, to: [playhead] + film.splices.map(\.position) + film.splits.map(\.position), within: distance)
    }

    // MARK: Mark

    /// A drag across the film marks the span between its two ends.
    func markSpan(from one: MediaTime, to other: MediaTime) {
        guard takesEdits else { return }
        select(TimelineRules.mark(from: one, to: other, on: film).map(Selection.mark))
        holdMarkEdge(at: other)
    }

    /// A drag on an edge of the mark moves that edge.
    func moveMark(_ end: TimelineRules.End, to position: MediaTime) {
        guard takesEdits, let mark else { return }
        let moved = TimelineRules.mark(mark, moving: end, to: position, on: film)
        select(.mark(moved))
        holdMarkEdge(at: end == .start ? moved.start : moved.end)
    }

    /// While an end of the mark is dragged the preview shows the frame under it, unless
    /// the video is playing. A span too short to be a mark shows the playhead.
    private func holdMarkEdge(at place: MediaTime) {
        guard let playback = editor.playback, !playback.isPlaying else { return }
        playback.hold(mark == nil ? nil : .frame(film.outputTime(at: place)))
    }

    /// The drag on the film ended or was cancelled: the preview shows the playhead again.
    func markReleased() {
        guard dragged == nil else { return }
        editor.playback?.hold(nil)
    }

    /// I and O: starts or ends the mark at the playhead.
    func markAtPlayhead(_ end: TimelineRules.End) {
        guard takesEdits else { return }
        let place = playheadPlace(for: end)
        if let mark = TimelineRules.mark(mark, setting: end, at: place, on: film) {
            select(.mark(mark))
            markSettled()
        }
    }

    /// A drag that marked a span, or moved an edge of the mark, was let go: VoiceOver is
    /// told the span as it is now, not at every step on the way.
    func markSettled() {
        guard let mark else { return }
        let film = film
        say(.marked(length: mark.length, from: mark.start - film.start, to: mark.end - film.start, canCut: canCut))
    }

    func say(_ speech: TimelineSpeech) {
        said = (speech, (said?.number ?? 0) + 1)
    }

    /// The playhead's place for O and `]`. It rests on the last frame, a frame short of
    /// the right handle; there it counts as the handle, so neither takes a frame off the
    /// end of the video.
    private func playheadPlace(for end: TimelineRules.End) -> MediaTime {
        guard end == .end, let playback = editor.playback, playback.playhead >= playback.lastFrameTime else {
            return playhead
        }
        return film.end
    }

    /// Esc: lets go of what is selected. Nothing was changed.
    func clearSelection() {
        chosen = nil
    }

    /// The keyboard is on a part of the film or a zoom, where ⌫ is for that one. Anything
    /// else that is selected is let go, so the bar never names one thing while ⌫ takes
    /// another.
    func keyboardReached(_ part: Selection) {
        if let selection, selection != part { clearSelection() }
    }

    /// Chooses `selection` in place of what was selected, or nothing.
    func select(_ selection: Selection?) {
        chosen = selection.map { ($0, editor.timelineChanges, editor.saver.saveNumber) }
    }

    // MARK: Cut and put back

    /// C, or the Cut button: removes the marked span. The film closes up, a splice marks
    /// the join and the playhead lands on the first frame after it, the one that plays
    /// from there. With nothing marked, the film is cut in two at the playhead.
    func cut() {
        guard takesEdits else { return }
        guard let mark else { return cutAtPlayhead() }
        takeOut(mark, by: TimelineRules.cut(mark, on: film).map(EditCommand.cut))
    }

    /// The Delete button: removes the selected piece, as a cut does. The first and the last
    /// piece become trimmed ends.
    func deletePiece() {
        guard takesEdits, let piece = selectedPiece else { return }
        takeOut(piece, by: TimelineRules.delete(piece, on: film))
    }

    private func takeOut(_ span: TimelineMark, by edit: EditCommand?) {
        let before = film
        let was = editor.project.timeline
        guard let edit, apply(edit) else { return }
        move(from: was)
        editor.playback?.seek(atOrAfter: span.start - before.start)
        revealPlayhead()
        let after = film
        say(.cut(length: before.finished - after.finished, left: after.finished))
        note(.cutDone(length: before.finished - after.finished, left: after.finished))
    }

    /// Cuts the film in two at the start of the frame shown and removes nothing. The video
    /// plays on. The second of two in a row selects the piece between them, unless there is
    /// another line in it.
    func cutAtPlayhead() {
        guard takesEdits, !isLineAtPlayhead else { return }
        let time = film.sourceTime(at: playhead, side: .latest)
        let before = editor.project
        guard apply(.split(at: time)) else { return }
        while let last = recentSplits.last, last.project != before { recentSplits.removeLast() }
        let last = recentSplits.last?.time
        recentSplits.append((time, editor.project))
        if recentSplits.count > 10 { recentSplits.removeFirst() }
        lastSplit = editor.project.timeline.splits.last.map { ($0.id, editor.edits) }
        let film = film
        let place = film.position(ofSource: time)
        note(.splitDone(at: film.outputTime(at: place)))
        if let last {
            let ends = [film.position(ofSource: last), place].sorted()
            select(film.playedPieces.first { [$0.start, $0.end] == ends }.map(Selection.piece))
        }
        say(.split(at: film.outputTime(at: place), selected: selectedPiece?.length, canDelete: canDeletePiece))
    }

    /// A click on a split selects it and moves the playhead there. A second click lets go.
    func selectSplit(_ id: String) {
        guard editor.takesEdits, let split = film.splits.first(where: { $0.id == id }) else { return }
        guard selection != .split(id) else { return clearSelection() }
        select(.split(id))
        movePlayhead(to: split.position)
    }

    /// Selects a piece with the keyboard or VoiceOver. The playhead goes to its first frame,
    /// unless it is in the piece already. Again lets go.
    func selectPiece(_ piece: TimelineMark) {
        guard takesEdits else { return }
        guard selection != .piece(piece) else { return clearSelection() }
        select(.piece(piece))
        guard playhead < piece.start || playhead >= piece.end else { return }
        editor.playback?.seek(atOrAfter: film.outputTime(at: piece.start))
        revealPlayhead()
    }

    /// The Join button: the film is whole again at the selected split.
    func join() {
        guard editor.takesEdits, let split = selectedSplit, apply(.removeSplit(id: split.id)) else { return }
        say(.joined(at: film.outputTime(at: split.position)))
    }

    /// Shows a line in the bar for a few seconds.
    private func note(_ line: TimelineReadout) {
        notices += 1
        let number = notices
        notice = (line, number, editor.timelineChanges, editor.zoomChanges)
        Task { [weak self, noticeTime] in
            try? await Task.sleep(for: noticeTime)
            self?.noticeEnded(number)
        }
    }

    /// The line goes after a few seconds, unless a later one replaced it.
    func noticeEnded(_ number: Int) {
        if notice?.number == number { notice = nil }
    }

    /// A click on a splice selects it and moves the playhead there. A second click lets go.
    func selectSplice(_ id: String) {
        guard editor.takesEdits, let splice = film.splices.first(where: { $0.id == id }) else { return }
        guard selection != .splice(id) else { return clearSelection() }
        select(.splice(id))
        movePlayhead(to: splice.position)
    }

    /// The Put back button: the footage returns, the film opens up and the playhead sits
    /// at the start of what came back. One step for Undo, however many cuts made the splice.
    func putBack() {
        guard editor.takesEdits, let splice = selectedSplice else { return }
        var changed = false
        let was = editor.project.timeline
        for cut in splice.cuts {
            if apply(.removeCut(id: cut), mergingWithLast: changed) { changed = true }
        }
        guard changed else { return }
        move(from: was)
        say(.putBack(length: splice.removed.duration))
        let film = film
        editor.playback?.seek(to: film.outputTime(at: film.position(ofSource: splice.removed.start)))
        revealPlayhead()
    }

    // MARK: Zooms

    /// A zoom that was removed, hidden or covered is let go, also if it comes back later.
    private func letGoOfLostZoom() {
        if case .zoom(let id) = chosen?.selection, !zooms.contains(where: { $0.id == id }) { chosen = nil }
    }

    /// The Remove zoom button: the picture stays whole there. Only Undo brings it back.
    func removeZoom() {
        guard canRemoveZoom, let zoom = selectedZoom, applyToZooms(.removeZoom(id: zoom.id)) else { return }
        say(.zoomRemoved(left: zooms.count))
        note(.zoomRemoved(left: zooms.count))
    }

    /// Whether the edit changed the zooms.
    func applyToZooms(_ command: EditCommand, mergingWithLast: Bool = false) -> Bool {
        let change = editor.zoomChanges
        try? editor.apply(command, mergingWithLast: mergingWithLast)
        return editor.zoomChanges != change
    }

    /// A key moved, resized or levelled the selected zoom. VoiceOver is told once the key has
    /// been let go for a moment, and not at each repeat.
    func zoomMoved(say speech: TimelineSpeech) {
        zoomMoves += 1
        let number = zoomMoves
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.zoomStoodStill(number, say: speech)
        }
    }

    /// The selected zoom has not been moved by a key for a moment, unless it was again since.
    func zoomStoodStill(_ number: Int, say speech: TimelineSpeech) {
        if zoomMoves == number { say(speech) }
    }

    // MARK: The film's moves

    /// The film slides from how it was to how it is, when footage went or came.
    private func move(from old: Timeline) {
        guard let motion = TimelineMotion(from: old, to: editor.project.timeline) else { return }
        moved = (motion, (moved?.number ?? 0) + 1, editor.timelineChanges)
    }

    /// The film closing up after the last cut or opening after the last put back, with a
    /// number: two moves the same are two. The strip slides the film once for each. Nil
    /// once the timeline has changed again in another way, an Undo or a trim: the film is
    /// then drawn where it is, also if it was still sliding.
    var motion: (motion: TimelineMotion, number: Int)? {
        guard let moved, moved.change == editor.timelineChanges else { return nil }
        return (moved.motion, moved.number)
    }

    /// ⌫: cuts the marked span, deletes the selected piece, joins the film at the selected
    /// split, puts back the selected splice, or removes the selected zoom.
    func delete() {
        switch selection {
        case .mark: cut()
        case .piece: deletePiece()
        case .split: join()
        case .splice: putBack()
        case .zoom: removeZoom()
        case nil: break
        }
    }

    // MARK: Trim

    /// A handle is pressed. Until `endTrim`, its moves are one step for Undo.
    func beginTrim(_ end: TimelineRules.End) {
        guard takesEdits else { return }
        clearSelection()
        editor.playback?.pause()
        dragged = (end, nil, playhead)
        // The preview shows the frame under the edge until the handle is let go.
        editor.playback?.hold(end == .start ? .firstFrame : .lastFrame)
    }

    /// The pressed handle follows the pointer to `position`. A handle that passes the
    /// playhead takes it along, and lets it go back to its place when it returns.
    func dragTrim(to position: MediaTime) {
        guard takesEdits, let dragged else { return }
        let joins = dragged.edits == editor.edits
        guard trim(TimelineRules.trim(dragged.end, movedTo: position, on: film), mergingWithLast: joins)
        else { return }
        self.dragged?.edits = editor.edits
        editor.playback?.seek(nearest: film.outputTime(at: dragged.place))
    }

    /// The handle is let go. VoiceOver is told what the drag trimmed, if it moved.
    func endTrim() {
        if let dragged, dragged.edits != nil { sayTrimmed(dragged.end) }
        dragged = nil
        editor.playback?.hold(nil)
    }

    private func sayTrimmed(_ end: TimelineRules.End) {
        let film = film
        say(.trimmed(end, length: end == .start ? film.trimmedFromStart : film.trimmedFromEnd))
    }

    /// `[` and `]`: the handle jumps to the playhead.
    func trimToPlayhead(_ end: TimelineRules.End) {
        guard takesEdits else { return }
        if trim(TimelineRules.trim(end, movedTo: playheadPlace(for: end), on: film)) { sayTrimmed(end) }
    }

    /// A double-click on a handle: that end returns to the edge of the recording.
    func resetTrim(_ end: TimelineRules.End) {
        guard editor.takesEdits else { return }
        if trim(TimelineRules.trimReset(end, on: film)) { sayTrimmed(end) }
    }

    /// ← and → on a focused handle: one frame, or one second with Shift, for which the
    /// caller passes the frame rate. A key held down repeats, and its repeats join the first
    /// press as one step for Undo, unless something else was edited in between.
    func nudgeTrim(_ end: TimelineRules.End, frames: Int, isRepeat: Bool = false) {
        // A press that can't move the handle, while an MP4 saves, still ends the hold before it.
        if !isRepeat { nudged = nil }
        guard takesEdits, let rate = editor.playback?.plan.framesPerSecond, rate > 0 else { return }
        let frames = Int64(min(max(frames, -600), 600))
        let step = MediaTime(nanoseconds: frames * 1_000_000_000 / Int64(rate))
        let film = film
        let joins = isRepeat && nudged.map { $0 == (end, editor.edits) } ?? false
        let range = TimelineRules.trim(end, movedTo: (end == .start ? film.start : film.end) + step, on: film)
        if trim(range, mergingWithLast: joins) { nudged = (end, editor.edits) }
        // A handle moved by the keyboard stays in sight.
        reveal(end == .start ? self.film.start : self.film.end)
    }

    /// Applies a trim. The editor keeps the playhead on its frame of the recording; when
    /// the trim passes it, it moves to the handle, since it cannot be in a trimmed end.
    @discardableResult
    private func trim(_ range: TimeRange?, mergingWithLast: Bool = false) -> Bool {
        guard let range else { return false }
        return apply(.trim(range), mergingWithLast: mergingWithLast)
    }

    /// Whether the edit changed the project. An edit the project refuses changes nothing.
    private func apply(_ command: EditCommand, mergingWithLast: Bool = false) -> Bool {
        let change = editor.timelineChanges
        try? editor.apply(command, mergingWithLast: mergingWithLast)
        return editor.timelineChanges != change
    }
}

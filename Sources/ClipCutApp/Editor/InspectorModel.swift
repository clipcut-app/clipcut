import ClipCutCore
import Observation

/// What the inspector shows and does in one editor window, and the settings of the selected
/// zoom, which take its place. Every change goes through the
/// editor's model, and one drag of a slider is one step for Undo.
@MainActor @Observable
final class InspectorModel {
    let editor: EditorModel
    /// Where the zoom that the level is for is selected.
    @ObservationIgnored private weak var timeline: TimelineModel?

    /// The slider being dragged, and what it held when it was pressed.
    private struct Drag {
        let slider: InspectorSlider
        let stored: Double
        let value: Double
        /// How far from the thumb's middle it was pressed. Nil for a press beside it.
        let grip: Double?
        /// Where the thumb was pressed, until the pointer moves.
        var pressedAt: Double?
        /// The editor's count of edits after the drag's last change. Another edit since
        /// then (a key pressed during the drag) is not joined.
        var edits: Int?
    }
    @ObservationIgnored private var drag: Drag?

    /// The slider whose value is being typed, and the zoom that was selected when its field
    /// opened.
    private var field: (slider: InspectorSlider, zoom: String?)?
    /// The slider whose value is being typed. Nil once another zoom is selected, or none: the
    /// field is not for that one.
    var typing: InspectorSlider? {
        guard let field, field.zoom == timeline?.selectedZoom?.id else { return nil }
        return field.slider
    }
    /// The text in that slider's field.
    var typed = ""
    /// The text the field opened with.
    @ObservationIgnored private var typedFrom = ""

    /// The scales of the click zooms that play, kept until the timeline or the zooms change.
    @ObservationIgnored private var scales: (change: [Int], scales: [Double])?

    static let thumbWidth = 10.0

    init(editor: EditorModel, timeline: TimelineModel? = nil) {
        self.editor = editor
        self.timeline = timeline
        editor.applyTyping = { [weak self] in self?.endTyping() }
    }

    // MARK: Background

    var swatch: BackgroundSwatch? { BackgroundSwatch(editor.project.style.background) }

    /// The chosen swatch's name, or `Custom` for a background set outside the app.
    var swatchName: String { swatch?.name ?? "Custom" }

    func choose(_ swatch: BackgroundSwatch, isRepeat: Bool = false) {
        apply(.setBackground(.solid(swatch.color)), isRepeat: isRepeat)
    }

    /// An arrow key in the swatches moves and chooses in one press.
    func chooseNextSwatch(forward: Bool, isRepeat: Bool = false) {
        choose(.next(from: swatch, forward: forward), isRepeat: isRepeat)
    }

    /// The editor's count of edits after the last change made here outside a drag.
    @ObservationIgnored private var lastEdit: Int?

    /// One step for Undo. A key held down repeats, and its repeats join the first press:
    /// Padding from end to end would else take 64 of the 100 steps Undo keeps.
    private func apply(_ command: EditCommand, isRepeat: Bool) {
        let before = editor.edits
        try? editor.apply(command, mergingWithLast: isRepeat && lastEdit == before)
        lastEdit = editor.edits == before ? nil : editor.edits
    }

    // MARK: Zoom in on clicks

    var isZoomOn: Bool { editor.project.zoom.isEnabled }

    /// It needs the recording's pointer to be turned on. A project that has it on already
    /// may still zoom without one, so it can always be turned off.
    var canSetZoom: Bool { editor.hasPointerData || isZoomOn }

    /// Turning it off keeps the zooms, so turning it on again brings back the same set.
    func setZoom(_ isOn: Bool) {
        guard canSetZoom, isOn != isZoomOn else { return }
        try? editor.apply(.setZoomEnabled(isOn))
    }

    /// What it found, while it is on: `6 zooms · 1.6×`. Only zooms made from clicks are
    /// counted, and of those the ones that play. Nil until it is known whether there were clicks.
    var zoomLine: String? {
        guard editor.hasPointerData, isZoomOn, let hasClicks = editor.hasClicks else { return nil }
        guard hasClicks else { return "No clicks in this recording, so nothing zooms." }
        let change = [editor.timelineChanges, editor.zoomChanges]
        if scales?.change != change {
            scales = (change, editor.project.playingZooms.filter { !$0.isAdded }.map(\.scale))
        }
        guard let scales = scales?.scales, let least = scales.min(), let most = scales.max() else { return "No zooms" }
        let ends = [least, most].map { "\(InspectorSlider.number($0))×" }
        let scale = ends[0] == ends[1] ? ends[0] : "\(ends[0]) to \(ends[1])"
        return "\(scales.count) zoom\(scales.count == 1 ? "" : "s") · \(scale)"
    }

    // MARK: Sliders

    private func stored(_ slider: InspectorSlider) -> Double {
        slider.stored(in: editor.project, zoom: slider == .level ? timeline?.selectedRegion : nil)
    }

    private func command(_ slider: InspectorSlider, stored: Double) -> EditCommand {
        slider.command(stored: stored, zoom: slider == .level ? timeline?.selectedRegion : nil)
    }

    func value(of slider: InspectorSlider) -> Double { slider.value(ofStored: stored(slider)) }

    /// The cursor's controls need the recording's pointer, and the level a zoom.
    func isEnabled(_ slider: InspectorSlider) -> Bool {
        switch slider {
        case .padding, .corners: true
        case .cursorSize: editor.hasPointerData
        case .level: timeline?.selectedZoom != nil
        }
    }

    /// A new level shows where the zoom is fully close.
    private func changed(_ slider: InspectorSlider) {
        if slider == .level { timeline?.showClose() }
    }

    /// The pointer is at `x` on a ruler `width` points wide, for the first time in a drag
    /// or again. A press on the thumb holds it where it was taken, and one beside it
    /// brings the thumb there. The rest of the drag joins the first change as one step.
    func drag(_ slider: InspectorSlider, toX x: Double, width: Double) {
        guard editor.takesEdits, isEnabled(slider), width > 0 else { return }
        if drag?.slider != slider {
            let stored = stored(slider)
            let value = slider.value(ofStored: stored)
            let offset = x - slider.fraction(of: value) * width
            let isOnThumb = abs(offset) <= Self.thumbWidth / 2
            drag = Drag(
                slider: slider, stored: stored, value: value, grip: isOnThumb ? offset : nil,
                pressedAt: isOnThumb ? x : nil)
        }
        // A press on the thumb changes nothing until the pointer moves along the ruler.
        guard let held = drag, x != held.pressedAt else { return }
        drag?.pressedAt = nil
        let place = x - (held.grip ?? 0)
        let target = isWhereItBegan(held, at: place, width: width) ? held.value : slider.value(atX: place, width: width)
        guard target != value(of: slider) else { return }
        // Back where it began is the number the project had, which may not be a whole pixel.
        let stored = target == held.value ? held.stored : slider.stored(ofValue: target)
        try? editor.apply(command(slider, stored: stored), mergingWithLast: held.edits == editor.edits)
        changed(slider)
        drag?.edits = editor.edits
    }

    /// Whether the thumb, held at `place`, is still nearer to the value it was taken at than
    /// to any step. A hand that shakes then doesn't move it: not off 11 to the default's
    /// tick beside it, nor off a 1.9× set outside the app.
    private func isWhereItBegan(_ held: Drag, at place: Double, width: Double) -> Bool {
        let slider = held.slider
        guard held.grip != nil, slider.range.contains(held.value) else { return false }
        let step = slider.nearestStep(toX: place, width: width)
        func distance(to value: Double) -> Double { abs(place - slider.fraction(of: value) * width) }
        return step == held.value || distance(to: held.value) < distance(to: step)
    }

    func endDrag() {
        drag = nil
    }

    /// An arrow key: one step, or ten with Shift.
    func step(_ slider: InspectorSlider, by steps: Int, isRepeat: Bool = false) {
        set(slider, to: slider.value(value(of: slider), movedBy: steps), isRepeat: isRepeat)
    }

    /// Home and End.
    func jump(_ slider: InspectorSlider, toEnd: Bool) {
        set(slider, to: toEnd ? slider.range.upperBound : slider.range.lowerBound)
    }

    /// A double-click on a slider's value puts a field in its place.
    func beginTyping(_ slider: InspectorSlider) {
        guard editor.takesEdits, isEnabled(slider) else { return }
        typedFrom = InspectorSlider.number(value(of: slider))
        typed = typedFrom
        field = (slider, timeline?.selectedZoom?.id)
    }

    /// Return, or leaving the field any other way but Esc, applies the text. Text that is
    /// no number changes nothing, and neither does the text it began with, which a slider
    /// can't always be set to: 1.1×.
    ///
    /// It is dropped once another zoom is selected. `movingPlayhead` is false before a command
    /// that works at the playhead, such as Add Zoom.
    func endTyping(movingPlayhead: Bool = true) {
        let slider = typing
        field = nil
        guard let slider, typed != typedFrom, let value = slider.value(typed: typed) else { return }
        set(slider, to: value, movingPlayhead: movingPlayhead)
    }

    /// Esc leaves the value as it was.
    func cancelTyping() {
        field = nil
    }

    /// Sets the slider in one step. The value it already shows is no edit.
    private func set(
        _ slider: InspectorSlider, to value: Double, isRepeat: Bool = false, movingPlayhead: Bool = true
    ) {
        guard isEnabled(slider), value != self.value(of: slider) else { return }
        apply(command(slider, stored: slider.stored(ofValue: value)), isRepeat: isRepeat)
        if movingPlayhead { changed(slider) }
    }
}

extension Recording {
    /// Whether the pointer is over the recorded area at any of `events`. A recording
    /// starts with where the pointer was, which can be outside it.
    func showsPointer(in events: [InputEvent]) -> Bool {
        events.contains { event in
            guard event.isValid else { return false }
            switch event.kind {
            case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y):
                return x >= 0 && x < Double(pixelWidth) && y >= 0 && y < Double(pixelHeight)
            case .scroll, .cursorShape:
                return false
            }
        }
    }
}

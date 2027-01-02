import Foundation
import Observation

/// The zoom of one editor's preview, and what the control, the keys, the menu and the pointer
/// do to it. It works while an MP4 saves too, since it changes nothing in the video.
///
/// At Fit there is nowhere to look, and a drag or ⌥ with an arrow goes to the selected zoom on
/// the timeline instead, if that is held still: it chooses what the video shows.
@MainActor @Observable
final class PreviewZoomModel {
    /// How far ⌥ with an arrow moves the picture, in points.
    static let keyDistance = 80.0
    /// A drag shorter than this is a click.
    static let clickDistance = 3.0

    let editor: EditorModel
    @ObservationIgnored private weak var timeline: TimelineModel?
    private(set) var zoom = PreviewZoom() {
        didSet { if zoom.isZoomed != isZoomed { isZoomed = zoom.isZoomed } }
    }
    /// Set only when it changes. The menus read it, and would be worked out again at each step of
    /// a pinch if they read `zoom`.
    private(set) var isZoomed = false
    /// Whether the last change takes the clamp's time. A pinch, a scroll and a drag follow the
    /// fingers.
    private(set) var glides = false
    /// The picture is being dragged.
    private(set) var isDragging = false

    /// The room for the picture, once it is laid out.
    @ObservationIgnored var fit: PreviewFit?
    /// Where the pointer is in the view, if it is over the picture.
    @ObservationIgnored var pointer: () -> CGPoint? = { nil }
    /// Where the picture was pressed, and the part of it that is there.
    @ObservationIgnored private var press: (place: CGPoint, part: CGPoint)?
    /// How large the recording is in the picture that was pressed, in points, when the drag is
    /// for the video.
    @ObservationIgnored private var pressedRecording: CGSize?
    /// What a pinch or a scroll keeps under the pointer, for as long as nothing else changes.
    @ObservationIgnored private var anchor: (place: CGPoint, part: CGPoint, zoom: PreviewZoom, fit: PreviewFit)?
    /// The scroll under way zooms.
    @ObservationIgnored private var scrollZooms = false
    @ObservationIgnored private var wheelTurnsBack = false

    init(editor: EditorModel, timeline: TimelineModel? = nil) {
        self.editor = editor
        self.timeline = timeline
    }

    /// Off while there is no picture to look at.
    var canZoom: Bool { editor.playback != nil && editor.canEdit && !editor.hasPreviewFailed }
    var canZoomIn: Bool { canZoom && zoom.canZoomIn }
    var canZoomOut: Bool { canZoom && zoom.canZoomOut }

    /// The control's minus and plus.
    func step(closer: Bool) {
        change(gliding: true) { $0.step(closer: closer, in: $1) }
    }

    /// The control's amount, the View menu and Z. Z zooms in on what the pointer is over.
    func toggle(atPointer: Bool = false) {
        let place = atPointer ? pointer() : nil
        change(gliding: true) { $0.toggle(around: place, in: $1) }
    }

    /// A drag on the picture, or ⌥ with an arrow, changes what the video shows.
    var movesVideo: Bool { canZoom && !isZoomed && timeline?.canMovePicture == true }

    /// Returns false where the key does nothing, so it goes on as usual. In the full-screen
    /// preview no key changes the video.
    func press(_ key: PreviewZoomKey, isRepeat: Bool, isFullScreen: Bool = false) -> Bool {
        guard canZoom else { return false }
        switch key {
        case .toggle:
            if !isRepeat { toggle(atPointer: true) }
        case .look(let x, let y, let isFar):
            guard zoom.isZoomed else {
                guard movesVideo, !isFullScreen else { return false }
                timeline?.nudgePicture(x: x, y: y, isFar: isFar, isRepeat: isRepeat)
                return true
            }
            // With Shift it has no meaning here, and nothing else may take it for its own.
            guard !isFar else { return true }
            // The view goes the arrow's way, so the picture goes the other.
            let distance = CGSize(width: -x * Self.keyDistance, height: -y * Self.keyDistance)
            change(gliding: true) { $0.move(by: distance, in: $1) }
        }
        return true
    }

    /// The fingers were put down for a pinch.
    func pinchBegan() {
        zoom.remember()
    }

    /// A pinch at `place`. `magnification` is as in `TimelineScroll`.
    func pinched(_ magnification: Double, at place: CGPoint) {
        guard case .zoom(let factor)? = TimelineScroll(magnification: magnification) else { return }
        zoom(by: factor, around: place)
    }

    private func zoom(by factor: Double, around place: CGPoint) {
        guard let fit else { return }
        var part = zoom.part(at: place, in: fit)
        if let anchor, anchor.place == place, anchor.zoom == zoom, anchor.fit == fit { part = anchor.part }
        change(gliding: false) { $0.zoom(by: factor, keeping: part, at: place, in: $1) }
        anchor = (place, part, zoom, fit)
    }

    /// Where a scroll event is in its gesture.
    enum ScrollPhase {
        case began, moved
        /// Sent by the trackpad after the fingers have lifted.
        case momentum
        /// A turn of a mouse wheel, which is no part of a gesture.
        case wheel
    }

    /// A scroll at `place`. With ⌘ held as it begins it zooms, as on the timeline, and its
    /// momentum does nothing. Without, it moves a picture that is zoomed in. Returns false for a
    /// scroll that is not for the preview.
    func scrolled(
        deltaX: Double, deltaY: Double, isPrecise: Bool, command: Bool, phase: ScrollPhase, at place: CGPoint
    ) -> Bool {
        guard canZoom, deltaX.isFinite, deltaY.isFinite else { return false }
        switch phase {
        case .began:
            scrollZooms = command
            zoom.remember()
        case .wheel:
            scrollZooms = command
            // Turned back, it leaves the amount it had come to.
            if !wheelTurnsBack, deltaY < 0 { zoom.remember() }
            wheelTurnsBack = deltaY < 0
        case .moved, .momentum: break
        }
        if scrollZooms {
            let scroll = TimelineScroll(deltaX: 0, deltaY: deltaY, isPrecise: isPrecise, command: true)
            guard phase != .momentum, case .zoom(let factor)? = scroll else { return true }
            zoom(by: factor, around: place)
            return true
        }
        guard zoom.isZoomed else { return false }
        // A wheel counts in lines, 10 pt each.
        let unit = isPrecise ? 1.0 : 10
        change(gliding: false) { $0.move(by: CGSize(width: deltaX * unit, height: deltaY * unit), in: $1) }
        return true
    }

    /// `recording` is how large the recording is in the picture, or nil where a drag may not
    /// change the video.
    func pressed(at place: CGPoint, recording: CGSize? = nil) {
        guard let fit else { return }
        pressedRecording = movesVideo ? recording : nil
        // The end of a drag can be lost, when the picture goes while it is held.
        isDragging = false
        press = (place, zoom.part(at: place, in: fit))
    }

    /// What was pressed stays under the pointer.
    func dragged(to place: CGPoint) {
        guard canZoom, zoom.isZoomed || pressedRecording != nil, let press else { return }
        if !isDragging {
            guard hypot(place.x - press.place.x, place.y - press.place.y) >= Self.clickDistance else { return }
            isDragging = true
            if pressedRecording != nil { timeline?.beginPictureDrag() }
        }
        if let size = pressedRecording {
            guard size.width > 0, size.height > 0 else { return }
            timeline?.dragPicture(
                byX: Double(place.x - press.place.x) / Double(size.width),
                y: Double(place.y - press.place.y) / Double(size.height))
            return
        }
        change(gliding: false) { $0.put(press.part, at: place, in: $1) }
    }

    /// Returns true for a click.
    func released() -> Bool {
        let isClick = press != nil && !isDragging
        press = nil
        pressedRecording = nil
        isDragging = false
        return isClick
    }

    private func change(gliding: Bool, _ change: (inout PreviewZoom, PreviewFit) -> Void) {
        guard canZoom, let fit else { return }
        var next = zoom
        change(&next, fit)
        guard next != zoom else { return }
        glides = gliding
        zoom = next
    }
}

/// The keys for a closer look at the preview. They work whenever the editor window is in front
/// and nothing is typed. Nothing focused takes ⌥ with an arrow first: see `EditorWindow`.
enum PreviewZoomKey: Equatable, Sendable {
    /// Z: zoom in, or fit.
    case toggle
    /// ⌥ with an arrow: look this way, right and down counted as 1. With Shift, further.
    case look(x: Double, y: Double, isFar: Bool = false)

    /// Z goes by what the key types, and by its place on a US keyboard on layouts without
    /// Latin letters, as the timeline's I, O and C do.
    init?(keyCode: UInt16, characters: String?, option: Bool, shift: Bool = false) {
        switch (keyCode, option) {
        case (123, true): self = .look(x: -1, y: 0, isFar: shift)
        case (124, true): self = .look(x: 1, y: 0, isFar: shift)
        case (125, true): self = .look(x: 0, y: 1, isFar: shift)
        case (126, true): self = .look(x: 0, y: -1, isFar: shift)
        case (_, true): return nil
        case (_, false) where shift: return nil
        default:
            guard characters?.lowercased() == "z" || keyCode == 6 && TimelineKey.standsInForKey(characters) else {
                return nil
            }
            self = .toggle
        }
    }
}

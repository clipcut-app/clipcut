import Foundation

/// The room the window leaves for the preview, and where the whole frame sits in it.
struct PreviewFit: Equatable, Sendable {
    /// Bench-000 kept clear around the frame, in points.
    static let margin = 32.0

    /// The part of the stage the picture is seen in once it is zoomed in: from edge to edge,
    /// down to the row under it.
    let view: CGSize
    /// What is left of that inside the margins.
    let room: CGRect
    /// The whole frame, as large as the room allows, in its middle. Every edge lands on a whole
    /// screen pixel.
    let frame: CGRect
    /// The saved frame's size in pixels.
    let saved: CGSize
    /// Screen pixels per point.
    let scale: Double

    /// `bottomMargin` is what the row under the frame takes up, with the gap above it.
    init(stage: CGSize, savedWidth: Int, savedHeight: Int, scale: Double, bottomMargin: Double = margin) {
        let margin = Self.margin
        let view = CGSize(width: stage.width, height: max(stage.height - max(bottomMargin, margin), 0))
        let room = CGRect(
            x: margin, y: margin, width: max(view.width - 2 * margin, 0), height: max(view.height - margin, 0))
        self.init(
            view: view, room: room, middle: room.height > 0 ? room.midY : stage.height / 2,
            savedWidth: savedWidth, savedHeight: savedHeight, scale: scale)
    }

    /// A whole display. `housing` is how far the camera reaches down into it, if it has one: the
    /// frame is in the middle of the display, or as near as that allows.
    init(display: CGSize, housing: Double, savedWidth: Int, savedHeight: Int, scale: Double) {
        let top = min(max(housing, 0), display.height)
        self.init(
            view: display, room: CGRect(x: 0, y: top, width: display.width, height: display.height - top),
            middle: display.height / 2, savedWidth: savedWidth, savedHeight: savedHeight, scale: scale)
    }

    private init(view: CGSize, room: CGRect, middle: Double, savedWidth: Int, savedHeight: Int, scale: Double) {
        let scale = max(scale, 1)
        self.view = view
        self.room = room
        saved = CGSize(width: max(savedWidth, 1), height: max(savedHeight, 1))
        self.scale = scale
        let factor = min(room.width / saved.width, room.height / saved.height)
        func pixels(_ points: Double) -> Double { (points * scale).rounded(.down) / scale }
        let size = CGSize(width: pixels(saved.width * factor), height: pixels(saved.height * factor))
        // The room is even on the left and right, so centring on the view is the same.
        let x = (view.width - size.width) / 2
        let y = room.height > 0 ? max(middle - size.height / 2, room.minY) : middle
        frame = CGRect(
            x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale, width: size.width,
            height: size.height)
    }

    /// The pixels to draw the frame at when it is `width` points wide on screen. Never more
    /// than are saved, so the preview is never sharper than the MP4: what is larger on screen
    /// is that picture enlarged. Zoomed in it is always the saved size, so a pinch or a move
    /// needs no new frame. Fitted into less room, it is drawn at the size it is shown.
    func drawnSize(atWidth width: Double) -> CGSize {
        let isFitted = width < frame.width + 0.5 / scale
        guard isFitted, frame.width * scale < saved.width else { return saved }
        return CGSize(width: frame.width * scale, height: frame.height * scale)
    }

    /// The part of a picture at `place` that is not cut off at the edge of the view.
    func seen(of place: CGRect) -> CGRect {
        let part = place.intersection(CGRect(origin: .zero, size: view))
        return part.isNull ? CGRect(origin: place.origin, size: .zero) : part
    }
}

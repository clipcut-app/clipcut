import Foundation

/// Where the frame sits on the preview stage.
enum PreviewFit {
    /// Bench-000 kept clear around the frame, in points.
    static let margin = 32.0

    /// The frame's rectangle on a stage of `stage` points: the saved frame's proportions,
    /// at least `margin` from every edge and `bottomMargin` from the bottom, centred in the
    /// room that leaves, and never larger than the saved size shown one saved pixel to one
    /// screen pixel. `scale` is screen pixels per point; every edge lands on a whole pixel.
    static func frame(
        stage: CGSize, savedWidth: Int, savedHeight: Int, scale: Double, bottomMargin: Double = margin
    ) -> CGRect {
        let scale = max(scale, 1)
        let bottom = max(bottomMargin, margin)
        let room = CGRect(
            x: margin, y: margin, width: max(stage.width - 2 * margin, 0),
            height: max(stage.height - margin - bottom, 0))
        let saved = CGSize(width: Double(max(savedWidth, 1)) / scale, height: Double(max(savedHeight, 1)) / scale)
        let factor = min(room.width / saved.width, room.height / saved.height, 1)
        func pixels(_ points: Double) -> Double { (points * scale).rounded(.down) / scale }
        let size = CGSize(width: pixels(saved.width * factor), height: pixels(saved.height * factor))
        // The room is even on the left and right, so centring on the stage is the same.
        let x = (stage.width - size.width) / 2
        let y = room.height > 0 ? room.minY + (room.height - size.height) / 2 : stage.height / 2
        return CGRect(
            x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale, width: size.width,
            height: size.height)
    }
}

import Foundation

/// Where the frame sits on the preview stage.
enum PreviewFit {
    /// Bench-000 kept clear around the frame, in points.
    static let margin = 32.0

    /// The frame's rectangle on a stage of `stage` points: the saved frame's proportions,
    /// centred, at least `margin` from every edge, and never larger than the saved size
    /// shown one saved pixel to one screen pixel. `scale` is screen pixels per point.
    static func frame(stage: CGSize, savedWidth: Int, savedHeight: Int, scale: Double) -> CGRect {
        let room = CGSize(width: max(stage.width - 2 * margin, 0), height: max(stage.height - 2 * margin, 0))
        let saved = CGSize(
            width: Double(max(savedWidth, 1)) / max(scale, 1), height: Double(max(savedHeight, 1)) / max(scale, 1))
        let factor = min(room.width / saved.width, room.height / saved.height, 1)
        let size = CGSize(width: saved.width * factor, height: saved.height * factor)
        return CGRect(
            x: (stage.width - size.width) / 2, y: (stage.height - size.height) / 2,
            width: size.width, height: size.height)
    }
}

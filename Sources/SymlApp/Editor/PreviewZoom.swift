import Foundation

/// How closely the preview is looked at, and which part of it. This is a way of looking, not
/// an edit: it is not in the project and has no Undo.
struct PreviewZoom: Equatable, Sendable {
    /// Times the fitted size. The first is Fit.
    static let steps = [1, 1.5, 2, 3, 4]
    static let most = 4.0
    /// Closer than Fit by less than this is Fit.
    static let least = 1.04

    /// What was asked for, from 1. A slow pinch starts out below `least`, so that is kept.
    private var asked = 1.0
    /// The part of the picture in the middle of the view, as a share of its width and height.
    private var middle = CGPoint(x: 0.5, y: 0.5)
    /// Where the amount button goes from Fit.
    private var last = 2.0

    var amount: Double { asked < Self.least ? 1 : asked }
    var isZoomed: Bool { amount > 1 }

    /// The amount in tenths, as it is written. A picture that is zoomed in never says 1×.
    private var tenths: Double { isZoomed ? max((amount * 10).rounded() / 10, 1.1) : 1 }
    /// `Fit`, `1.5×`, `2×`.
    var text: String { isZoomed ? "\(number)×" : "Fit" }
    /// For VoiceOver, after “Preview zoom”.
    var spoken: String { isZoomed ? "\(number) times" : "fit" }
    private var number: String { tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths) }

    var canZoomIn: Bool { tenths < Self.most }
    var canZoomOut: Bool { isZoomed }

    /// Where the whole picture is, with the view's top left corner at zero. Every edge lands on
    /// a whole screen pixel.
    func frame(in fit: PreviewFit) -> CGRect {
        guard isZoomed else { return fit.frame }
        let place = place(in: fit)
        func pixels(_ points: Double) -> Double { (points * fit.scale).rounded() / fit.scale }
        return CGRect(
            x: pixels(place.minX), y: pixels(place.minY), width: pixels(place.width), height: pixels(place.height))
    }

    /// The part of the picture under `place` in the view, as a share of its width and height.
    func part(at place: CGPoint, in fit: PreviewFit) -> CGPoint {
        let picture = self.place(in: fit)
        guard picture.width > 0, picture.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (place.x - picture.minX) / picture.width, y: (place.y - picture.minY) / picture.height)
    }

    /// Moves the picture so that `part` of it is at `place`, or as near as its limits allow.
    mutating func put(_ part: CGPoint, at place: CGPoint, in fit: PreviewFit) {
        let size = size(in: fit)
        guard isZoomed, size.width > 0, size.height > 0 else { return }
        let corner = limited(
            CGPoint(x: place.x - part.x * size.width, y: place.y - part.y * size.height), size: size, in: fit)
        middle = CGPoint(
            x: (fit.view.width / 2 - corner.x) / size.width, y: (fit.view.height / 2 - corner.y) / size.height)
    }

    /// Moves the picture this far to the right and down.
    mutating func move(by distance: CGSize, in fit: PreviewFit) {
        let centre = CGPoint(x: fit.view.width / 2, y: fit.view.height / 2)
        put(
            part(at: centre, in: fit), at: CGPoint(x: centre.x + distance.width, y: centre.y + distance.height),
            in: fit)
    }

    /// A step of a pinch or a scroll that keeps `part` at `place`. The part is the one that was
    /// there as it began: near Fit a side can stay in the middle, and then it is not there for
    /// a while.
    mutating func zoom(by factor: Double, keeping part: CGPoint, at place: CGPoint, in fit: PreviewFit) {
        guard factor.isFinite, factor > 0 else { return }
        asked = min(max(asked * factor, 1), Self.most)
        put(part, at: place, in: fit)
    }

    /// The next step closer or further, around the middle of what is shown.
    mutating func step(closer: Bool, in fit: PreviewFit) {
        let next = closer ? Self.steps.first { $0 > tenths } : Self.steps.last { $0 < tenths }
        guard let next else { return }
        remember()
        set(next, around: CGPoint(x: fit.view.width / 2, y: fit.view.height / 2), in: fit)
        remember()
    }

    /// To Fit, or from there to the last amount used. Around `place`, or the middle.
    mutating func toggle(around place: CGPoint?, in fit: PreviewFit) {
        remember()
        let middle = CGPoint(x: fit.view.width / 2, y: fit.view.height / 2)
        set(isZoomed ? 1 : last, around: place ?? middle, in: fit)
    }

    /// Keeps the amount as the last one used. A pinch that ends at Fit passes by every amount
    /// on its way, so only where it began counts.
    mutating func remember() {
        if isZoomed { last = amount }
    }

    private mutating func set(_ amount: Double, around place: CGPoint, in fit: PreviewFit) {
        let part = part(at: place, in: fit)
        asked = min(max(amount, 1), Self.most)
        put(part, at: place, in: fit)
    }

    private func size(in fit: PreviewFit) -> CGSize {
        CGSize(width: fit.frame.width * amount, height: fit.frame.height * amount)
    }

    private func place(in fit: PreviewFit) -> CGRect {
        guard isZoomed else { return fit.frame }
        let size = size(in: fit)
        let corner = CGPoint(
            x: fit.view.width / 2 - middle.x * size.width, y: fit.view.height / 2 - middle.y * size.height)
        return CGRect(origin: limited(corner, size: size, in: fit), size: size)
    }

    /// A picture larger than the room can be moved until an edge of it meets the room's. A
    /// side that is not stays in the middle.
    private func limited(_ corner: CGPoint, size: CGSize, in fit: PreviewFit) -> CGPoint {
        func limited(_ start: Double, _ length: Double, _ room: ClosedRange<Double>, _ middle: Double) -> Double {
            guard length > room.upperBound - room.lowerBound else { return middle - length / 2 }
            return min(max(start, room.upperBound - length), room.lowerBound)
        }
        return CGPoint(
            x: limited(corner.x, size.width, fit.room.minX...fit.room.maxX, fit.frame.midX),
            y: limited(corner.y, size.height, fit.room.minY...fit.room.maxY, fit.frame.midY))
    }
}

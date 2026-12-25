import ClipCutCore
import Foundation

/// How far the timeline is zoomed in and where along the film it is scrolled. The whole
/// film fits the width until it is zoomed, and again whenever zooming out reaches the fit.
struct TimelineViewport: Equatable, Sendable {
    /// Nil while the film fits the width.
    private var pointsPerSecond: Double?
    /// Where the film's left end is, in points. Never above zero.
    private var origin = 0.0

    var isZoomed: Bool { pointsPerSecond != nil }

    /// The scale to draw with in a view `width` points wide. The film never leaves empty
    /// room at either side: a window grown past the zoom shows the fit.
    func scale(for film: TimelineFilm, in width: Double) -> TimelineScale {
        let fitted = TimelineScale(fitting: film, in: width)
        guard let pointsPerSecond, width.isFinite, width > 0, pointsPerSecond > fitted.pointsPerSecond else {
            return fitted
        }
        let least = width - film.length.seconds * pointsPerSecond
        return TimelineScale(pointsPerSecond: pointsPerSecond, origin: min(max(origin, least), 0))
    }

    /// The scale at which the whole film shows, if the film is zoomed in from it.
    func fit(for film: TimelineFilm, in width: Double) -> TimelineScale? {
        isZoomed ? TimelineScale(fitting: film, in: width) : nil
    }

    /// ⌘0: the whole film again.
    mutating func fit() {
        self = TimelineViewport()
    }

    /// A pinch, or a scroll with ⌘ held: the film under the pointer at `x` stays there.
    mutating func zoom(by factor: Double, around x: Double, film: TimelineFilm, in width: Double) {
        guard factor.isFinite, factor > 0, x.isFinite, width.isFinite, width > 0 else { return }
        let current = scale(for: film, in: width)
        let x = min(max(x, 0), width)
        let seconds = (x - current.origin) / current.pointsPerSecond
        set(current.pointsPerSecond * factor, keeping: seconds, at: x, film: film, in: width)
    }

    /// ⌘=: twice as close, around a place on the film, usually the playhead.
    mutating func zoomIn(around place: MediaTime, film: TimelineFilm, in width: Double) {
        zoom(by: 2, at: place, film: film, in: width)
    }

    /// ⌘−: half as close.
    mutating func zoomOut(around place: MediaTime, film: TimelineFilm, in width: Double) {
        zoom(by: 0.5, at: place, film: film, in: width)
    }

    /// A two-finger scroll moves along a zoomed film, and stops at its ends.
    mutating func scroll(by points: Double, film: TimelineFilm, in width: Double) {
        guard isZoomed, points.isFinite else { return }
        origin = scale(for: film, in: width).origin + points
        origin = scale(for: film, in: width).origin
    }

    /// Keeps a place on the film in view, usually the playhead. While playing, the view
    /// jumps one page when it reaches the right edge; after a jump to somewhere out of
    /// view the place sits in the middle.
    mutating func reveal(_ place: MediaTime, film: TimelineFilm, in width: Double, isPlaying: Bool) {
        guard isZoomed, width.isFinite, width > 0 else { return }
        let current = scale(for: film, in: width)
        let x = current.x(of: place)
        // Playing turns the page at the right edge. Paused, a place on either edge is in
        // view, so a playhead dragged to an edge does not move the film under the pointer.
        let isPastTheRight = isPlaying ? x >= width : x > width + 0.5
        guard x < -0.5 || isPastTheRight else { return }
        let ranOffTheRight = isPlaying && x >= width && x < 2 * width
        origin = ranOffTheRight ? current.origin - width : width / 2 - place.seconds * current.pointsPerSecond
        origin = scale(for: film, in: width).origin
    }

    private mutating func zoom(by factor: Double, at place: MediaTime, film: TimelineFilm, in width: Double) {
        guard width.isFinite, width > 0 else { return }
        let current = scale(for: film, in: width)
        let x = current.x(of: place)
        // A place that is out of view comes to the middle.
        let anchor = x >= 0 && x <= width ? x : width / 2
        set(current.pointsPerSecond * factor, keeping: place.seconds, at: anchor, film: film, in: width)
    }

    /// Zooms to `wanted` points a second, between the fit and the closest zoom, with
    /// `seconds` of film at `x`.
    private mutating func set(
        _ wanted: Double, keeping seconds: Double, at x: Double, film: TimelineFilm, in width: Double
    ) {
        let next = min(wanted, TimelineScale.mostPointsPerSecond)
        guard next > TimelineScale(fitting: film, in: width).pointsPerSecond else { return fit() }
        pointsPerSecond = next
        origin = x - seconds * next
        origin = scale(for: film, in: width).origin
    }
}

/// What a scroll or a pinch over the timeline asks for.
enum TimelineScroll: Equatable, Sendable {
    /// Closer or further by this factor, around the pointer.
    case zoom(by: Double)
    /// Along the film by this many points: positive brings earlier film into view.
    case move(by: Double)

    /// A scroll. With ⌘ held it zooms: up for closer, and 100 pt of scrolling doubles.
    /// Without, it moves along the film by whichever of the two directions is the larger,
    /// so a mouse wheel works as well as two fingers. A wheel counts in lines, 10 pt each.
    init?(deltaX: Double, deltaY: Double, isPrecise: Bool, command: Bool) {
        guard deltaX.isFinite, deltaY.isFinite else { return nil }
        let unit = isPrecise ? 1.0 : 10
        if command {
            guard deltaY != 0 else { return nil }
            // One event never zooms past four times: a wheel can report a large jump.
            self = .zoom(by: pow(2, min(max(deltaY * unit, -200), 200) / 100))
        } else {
            let delta = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
            guard delta != 0 else { return nil }
            self = .move(by: delta * unit)
        }
    }

    /// A pinch: `magnification` is how far the fingers moved since the last event, as a
    /// share of the size, so 0.1 is a tenth closer.
    init?(magnification: Double) {
        guard magnification.isFinite, magnification != 0 else { return nil }
        self = .zoom(by: min(max(1 + magnification, 0.5), 2))
    }
}

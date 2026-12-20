import ClipCutCore

/// How the film maps to points across the timeline: `pointsPerSecond` along the strip,
/// with the film's left end at `origin`.
struct TimelineScale: Equatable, Sendable {
    /// Never above this, however far the timeline is zoomed in.
    static let mostPointsPerSecond = 600.0

    /// Finite and above zero.
    let pointsPerSecond: Double
    /// Where the film's left end is, in points. Negative once the film is scrolled.
    let origin: Double

    /// The scale that fits the whole film in `width` points.
    init(fitting film: TimelineFilm, in width: Double) {
        let seconds = film.length.seconds
        let fitted = seconds > 0 && width > 0 ? width / seconds : Self.mostPointsPerSecond
        self.init(pointsPerSecond: fitted, origin: 0)
    }

    init(pointsPerSecond: Double, origin: Double) {
        let usable = pointsPerSecond.isFinite && pointsPerSecond > 0
        self.pointsPerSecond =
            usable ? min(max(pointsPerSecond, 1e-6), Self.mostPointsPerSecond) : Self.mostPointsPerSecond
        self.origin = origin.isFinite ? origin : 0
    }

    /// Where a place on the film is, in points.
    func x(of position: MediaTime) -> Double {
        origin + position.seconds * pointsPerSecond
    }

    /// The place on the film at a point. A point left of the film is its start.
    func position(atX x: Double) -> MediaTime {
        time(forPoints: x - origin)
    }

    /// The length of film that `points` cover. Nothing for a negative or unusable number.
    func time(forPoints points: Double) -> MediaTime {
        guard points.isFinite, points > 0 else { return .zero }
        return MediaTime(seconds: min(points / pointsPerSecond, ProjectLimits.maxDuration.seconds)) ?? .zero
    }

    /// A ruler label and where it goes.
    struct Label: Equatable, Sendable {
        let x: Double
        let text: String
    }

    /// The ruler's labels between two points across the view: they count the finished
    /// video, so `00:00` is at the left handle, and they stop where the next one would not
    /// fit before the right handle. A label that starts left of `left` and still shows
    /// part of itself is in.
    func labels(for film: TimelineFilm, from left: Double, to right: Double, labelWidth: Double = 44) -> [Label] {
        let step = TimelineText.rulerStep(pointsPerSecond: pointsPerSecond)
        guard let steps = steps(of: step, on: film, from: left - labelWidth, to: right) else { return [] }
        let last = x(of: film.end)
        var labels: [Label] = []
        // At 80 pt apart only a few dozen fit a screen; the limit is for a view no screen has.
        for index in steps.prefix(1000) {
            let time = MediaTime(nanoseconds: step.nanoseconds * index)
            let x = x(of: film.start + time)
            if x + labelWidth > last, index > 0 { break }
            labels.append(Label(x: x, text: TimelineText.rulerLabel(time)))
        }
        return labels
    }

    /// Where the ruler's ticks go between two points across the view, from handle to
    /// handle: every second, or the smallest of the ruler's steps that keeps them 4 pt apart.
    func ticks(for film: TimelineFilm, from left: Double, to right: Double) -> [Double] {
        let step = TimelineText.rulerStep(pointsPerSecond: pointsPerSecond, spacing: 4)
        guard let steps = steps(of: step, on: film, from: left, to: right) else { return [] }
        return steps.prefix(5000).map { x(of: film.start + MediaTime(nanoseconds: step.nanoseconds * $0)) }
    }

    /// Which steps of `step`, counted from the left handle, fall between two points and
    /// inside the finished video. Walking only these keeps the ruler's cost to what shows,
    /// however long the film and however close the zoom.
    private func steps(
        of step: MediaTime, on film: TimelineFilm, from left: Double, to right: Double
    ) -> ClosedRange<Int64>? {
        guard left.isFinite, right.isFinite, left <= right, step > .zero else { return nil }
        let zero = x(of: film.start)
        let width = step.seconds * pointsPerSecond
        let most = Double(max(film.finished.nanoseconds, 0) / step.nanoseconds)
        let first = max(((left - zero) / width).rounded(.up), 0)
        let last = min(((right - zero) / width).rounded(.down), most)
        guard first <= last else { return nil }
        return Int64(first)...Int64(last)
    }
}

/// Keeps what is written on the strip inside it and clear of its neighbours.
enum TimelineLayout {
    /// The left edge for a box `width` wide that wants to start at `wanted` and has to stay
    /// between `from` and `to`. A box wider than that room starts at its left.
    static func leftEdge(_ wanted: Double, width: Double, from: Double, to: Double) -> Double {
        max(min(wanted, to - width), from)
    }

    /// Which of the labels under the film are drawn.
    struct Labels: Equatable, Sendable {
        /// The splices that show what they removed.
        var splices: Set<String>
        var startTrim: Bool
        var endTrim: Bool
    }

    /// A splice's label is `width` wide and centred on the splice at `x`. Two labels keep
    /// `gap` apart: the chosen splice always has its label, a neighbour of it gives way,
    /// and otherwise the later of two does. A splice label stays between `clearFrom` and
    /// `clearTo`, which is the room the trimmed ends' labels leave, and when the chosen
    /// one can't, the end's label gives way to it.
    static func labels(
        splices: [(id: String, x: Double, width: Double)], chosen: String?, gap: Double, clearFrom: Double,
        clearTo: Double
    ) -> Labels {
        func span(_ splice: (id: String, x: Double, width: Double)) -> (left: Double, right: Double) {
            (splice.x - splice.width / 2, splice.x + splice.width / 2)
        }
        let held = splices.first { $0.id == chosen }.map(span)
        var labels = Labels(splices: [], startTrim: true, endTrim: true)
        if let chosen, let held {
            labels.splices.insert(chosen)
            labels.startTrim = held.left >= clearFrom
            labels.endTrim = held.right <= clearTo
        }
        var lastRight = -Double.infinity
        for splice in splices where splice.id != chosen {
            let (left, right) = span(splice)
            guard left >= clearFrom, right <= clearTo, left >= lastRight + gap else { continue }
            if let held, left < held.right + gap, right > held.left - gap { continue }
            labels.splices.insert(splice.id)
            lastRight = right
        }
        return labels
    }
}

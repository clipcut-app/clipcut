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

    /// The ruler's labels: they count the finished video, so `00:00` is at the left handle,
    /// and they stop where the next one would not fit before the right handle.
    func labels(for film: TimelineFilm, labelWidth: Double = 40) -> [Label] {
        let step = TimelineText.rulerStep(pointsPerSecond: pointsPerSecond)
        let last = x(of: film.end)
        var labels: [Label] = []
        var time = MediaTime.zero
        // At 80 pt apart there are never more than a few dozen on screen; the limit is
        // for a scale no screen has.
        while time <= film.finished, labels.count < 1000 {
            let x = x(of: film.start + time)
            if x + labelWidth > last, !labels.isEmpty { break }
            labels.append(Label(x: x, text: TimelineText.rulerLabel(time)))
            time += step
        }
        return labels
    }

    /// Where the ruler's ticks go between the handles: every second, or the smallest of
    /// the ruler's steps that keeps them 4 pt apart.
    func ticks(for film: TimelineFilm) -> [Double] {
        let step = TimelineText.rulerStep(pointsPerSecond: pointsPerSecond, spacing: 4)
        var ticks: [Double] = []
        var time = MediaTime.zero
        while time <= film.finished, ticks.count < 5000 {
            ticks.append(x(of: film.start + time))
            time += step
        }
        return ticks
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

    /// Labels closer than `spacing` would run into each other. The chosen splice always
    /// has its label; a neighbour of it gives way, and otherwise the later of two does. A
    /// splice label's centre keeps between `clearFrom` and `clearTo`, clear of the trimmed
    /// ends' labels, and when the chosen one can't, the end's label gives way to it.
    static func labels(
        splices: [(id: String, x: Double)], chosen: String?, spacing: Double, clearFrom: Double, clearTo: Double
    ) -> Labels {
        let chosenX = splices.first { $0.id == chosen }?.x
        var labels = Labels(splices: [], startTrim: true, endTrim: true)
        if let chosen, let chosenX {
            labels.splices.insert(chosen)
            labels.startTrim = chosenX >= clearFrom
            labels.endTrim = chosenX <= clearTo
        }
        var last = -Double.infinity
        for splice in splices where splice.id != chosen {
            guard splice.x >= clearFrom, splice.x <= clearTo, splice.x - last >= spacing else { continue }
            if let chosenX, abs(splice.x - chosenX) < spacing { continue }
            labels.splices.insert(splice.id)
            last = splice.x
        }
        return labels
    }
}

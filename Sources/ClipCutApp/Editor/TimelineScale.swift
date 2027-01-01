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

    /// A splice's label is centred on the splice at `x`, and `width` says how wide the one
    /// at an index is. Two labels keep `gap` apart: the chosen splice always has its label,
    /// a neighbour of it gives way, and otherwise the later of two does. A splice label
    /// stays between `clearFrom` and `clearTo`, which is the room the trimmed ends' labels
    /// leave, and when the chosen one can't, the end's label gives way to it.
    ///
    /// No label is narrower than `leastWidth`. One with no room even at that width is not
    /// measured, so a film with thousands of splices measures only the few that might fit.
    static func labels(
        splices: [(id: String, x: Double)], leastWidth: Double, width: (Int) -> Double, chosen: String?, gap: Double,
        clearFrom: Double, clearTo: Double
    ) -> Labels {
        func span(_ index: Int) -> (left: Double, right: Double) {
            let half = width(index) / 2
            return (splices[index].x - half, splices[index].x + half)
        }
        var labels = Labels(splices: [], startTrim: true, endTrim: true)
        var held: (left: Double, right: Double)?
        if let chosen, let index = splices.firstIndex(where: { $0.id == chosen }) {
            let span = span(index)
            held = span
            labels.splices.insert(chosen)
            labels.startTrim = span.left >= clearFrom
            labels.endTrim = span.right <= clearTo
        }
        let least = max(leastWidth, 0) / 2
        var lastRight = -Double.infinity
        for (index, splice) in splices.enumerated() where splice.id != chosen {
            guard splice.x - least >= max(clearFrom, lastRight + gap), splice.x + least <= clearTo else { continue }
            if let held, splice.x - least < held.right + gap, splice.x + least > held.left - gap { continue }
            let (left, right) = span(index)
            guard left >= clearFrom, right <= clearTo, left >= lastRight + gap else { continue }
            if let held, left < held.right + gap, right > held.left - gap { continue }
            labels.splices.insert(splice.id)
            lastRight = right
        }
        return labels
    }

    /// Which splices or zooms can get a button, by number in `places`, their places across
    /// the view from left to right. Of several closer than `apart` only the first can, and
    /// zooming in parts the rest. The ones numbered in `keeping` always can.
    static func pressable(_ places: [Double], apart: Double, keeping: Set<Int> = []) -> [Int] {
        var spaced: [Int] = []
        var last = -Double.infinity
        for (number, x) in places.enumerated() where keeping.contains(number) || x - last >= apart {
            spaced.append(number)
            if !keeping.contains(number) { last = x }
        }
        return spaced
    }

    /// The same for places on the film at `scale`. On a film zoomed in from `fit`, those that
    /// are pressable at the fit are too.
    static func pressable(
        _ places: [MediaTime], scale: TimelineScale, fit: TimelineScale?, keeping: Set<Int> = []
    ) -> [Int] {
        let near = pressable(places.map { scale.x(of: $0) }, apart: 4, keeping: keeping)
        guard let fit else { return near }
        let whole = pressable(places.map { fit.x(of: $0) }, apart: 4)
        return Set(near).union(whole).sorted()
    }

    /// The splices or zooms that get a button, by where they are on the film. Tab and
    /// VoiceOver go through all that are 4 pt apart, however many there are and wherever the
    /// film is scrolled.
    static func inReach(
        partsAt starts: [MediaTime], scale: TimelineScale, fit: TimelineScale?, width: Double, selected: Set<Int>,
        near: Set<Int>
    ) -> [Int] {
        let all = pressable(starts, scale: scale, fit: fit, keeping: selected.union(near))
        return inReach(
            all, at: starts.map { scale.x(of: $0) }, from: 0, to: width, keeping: selected, near: near)
    }

    /// Which of `numbers`, marks in order, get a view when there are many: those that show
    /// and the next few past either end, for Tab and VoiceOver to go on to. So do the next
    /// few around those in `near`, where the keyboard or VoiceOver is, and the first and the
    /// last, where they come in. With more than `most` in view, of those only the ones at
    /// least `apart` from the last. Views cost far more than drawing, and each scroll or
    /// drag lays out all of them.
    static func inReach(
        _ numbers: [Int], at places: [Double], from left: Double, to right: Double, most: Int = 60, apart: Double = 24,
        beyond: Int = 10, keeping: Set<Int> = [], near: Set<Int> = []
    ) -> [Int] {
        guard numbers.count > most else { return numbers }
        let first = numbers.firstIndex { places[$0] >= left } ?? numbers.count
        let end = numbers.lastIndex { places[$0] <= right }.map { $0 + 1 } ?? 0
        let shown = first..<max(first, end)
        var reach: Set = [0, numbers.count - 1]
        reach.formUnion(max(shown.lowerBound - beyond, 0)..<shown.lowerBound)
        reach.formUnion(shown.upperBound..<min(shown.upperBound + beyond, numbers.count))
        var last = -Double.infinity
        for index in shown where shown.count <= most || places[numbers[index]] - last >= apart {
            reach.insert(index)
            last = places[numbers[index]]
        }
        for (index, number) in numbers.enumerated() {
            if near.contains(number) {
                reach.formUnion(max(index - beyond, 0)...min(index + beyond, numbers.count - 1))
            } else if keeping.contains(number) {
                reach.insert(index)
            }
        }
        return reach.sorted().map { numbers[$0] }
    }

    /// Which repeats of a pattern show. The pattern is one mark every `period` points,
    /// counted from `start`, and each reaches `reach` either side of its own place. The
    /// answer is the numbers of the marks that touch `left...right`, none before the first,
    /// and empty when none shows. Going by number keeps the work to what shows, however far
    /// the film runs past the view, and it always ends, which adding a step to a far-off
    /// place might not.
    static func repeats(
        from start: Double, every period: Double, reach: ClosedRange<Double>, showingFrom left: Double,
        to right: Double
    ) -> Range<Int> {
        guard start.isFinite, period.isFinite, period > 0, left.isFinite, right.isFinite, left <= right else {
            return 0..<0
        }
        // More than any screen shows. It also keeps the numbers inside an Int.
        let most = 100_000.0
        let first = max(((left - reach.upperBound - start) / period).rounded(.up), 0)
        let last = min(((right - reach.lowerBound - start) / period).rounded(.down), first + most)
        guard first <= last, first < 1e15 else { return 0..<0 }
        return Int(first)..<Int(last) + 1
    }

    /// The box at `x`, or the nearest one closer than `reach`. Of several there, the last,
    /// which is drawn on top. The boxes are given by their left and right edges.
    static func box(at x: Double, in boxes: [(left: Double, right: Double)], within reach: Double) -> Int? {
        guard x.isFinite else { return nil }
        var found: (index: Int, distance: Double)?
        for (index, box) in boxes.enumerated() {
            let distance = max(box.left - x, x - box.right, 0)
            if distance < reach, distance <= found?.distance ?? .infinity { found = (index, distance) }
        }
        return found?.index
    }

    /// The line that a press at `x` is on, by its number in `lines`, which are in order
    /// between the handles at `start` and `end`. It is within `reach` of the line and no
    /// further than a quarter of the piece it is in, so a narrow piece can be pressed too.
    static func line(
        at x: Double, of lines: [Double], from start: Double, to end: Double, within reach: Double
    ) -> Int? {
        guard let index = nearest(lines, to: x, within: reach) else { return nil }
        let line = lines[index]
        // From the line to the next one or the handle on the side that was pressed.
        let next =
            x < line
            ? (index > 0 ? lines[index - 1] : start)
            : (index + 1 < lines.count ? lines[index + 1] : end)
        // A line on a handle has no piece on the outside.
        let piece = abs(next - line)
        return piece == 0 || abs(x - line) <= piece / 4 ? index : nil
    }

    /// The index of the place in `places`, in order, nearest `x`, if it is closer than
    /// `reach`. Of two as near, the first.
    static func nearest(_ places: [Double], to x: Double, within reach: Double) -> Int? {
        guard x.isFinite, reach > 0 else { return nil }
        var (low, high) = (places.startIndex, places.endIndex)
        while low < high {
            let middle = low + (high - low) / 2
            if places[middle] < x { low = middle + 1 } else { high = middle }
        }
        let near = [low - 1, low].filter { places.indices.contains($0) && abs(places[$0] - x) < reach }
        return near.min { abs(places[$0] - x) < abs(places[$1] - x) }
    }
}

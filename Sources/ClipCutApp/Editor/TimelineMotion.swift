import ClipCutCore

/// The film on its way from one set of cuts to another: closing up after a cut, or opening
/// after a put back. It gives the timeline to draw at each step of the way, in which the
/// footage that goes or comes is partly there.
struct TimelineMotion: Equatable, Sendable {
    /// The timeline of the two that keeps more footage.
    private let fuller: Timeline
    /// The footage the other one lacks, as spans of the recording, with an id for each
    /// that no cut of `fuller` has.
    private let spans: [(id: String, range: TimeRange)]
    /// True after a cut: the spans close. False after a put back: they open.
    let closes: Bool
    /// Where in the recording the runs of film started before the change, and start after it.
    private let starts: (old: [Start], new: [Start])

    private struct Start {
        /// The moment at the run's start, and the one its footage starts at.
        let moment: MediaTime
        let uncutFrom: MediaTime
    }

    /// Nil when the change is not footage going or footage coming: a trim, both at once,
    /// or nothing at all. Those are drawn without a move.
    init?(from old: Timeline, to new: Timeline) {
        guard old.sourceDuration == new.sourceDuration, old.trim == new.trim else { return nil }
        let (before, after) = (old.keptSegments, new.keptSegments)
        let (gone, come) = (Self.subtract(after, from: before), Self.subtract(before, from: after))
        // More spans than anyone would follow by eye just land.
        guard gone.isEmpty != come.isEmpty, max(gone.count, come.count) <= 32 else { return nil }
        closes = come.isEmpty
        fuller = closes ? old : new
        let taken = Set(fuller.cuts.map(\.id))
        var name = "moving"
        while taken.contains(where: { $0.hasPrefix(name) }) { name += "-" }
        starts = (Self.starts(of: TimelineFilm(old)), Self.starts(of: TimelineFilm(new)))
        spans = (closes ? gone : come).enumerated().map { ("\(name)-\($0.offset)", $0.element) }
    }

    static func == (one: TimelineMotion, other: TimelineMotion) -> Bool {
        one.fuller == other.fuller && one.closes == other.closes && one.spans.map(\.range) == other.spans.map(\.range)
    }

    /// The splices that stand for footage on the move. Their lines are not drawn: a splice
    /// line is drawn when the film lands, and goes before it opens.
    var moving: Set<String> { Set(spans.map(\.id)) }

    /// The timeline to draw at `progress`, from 0, as it was, to 1, as it is now. On the
    /// way each span is cut from its start, so the film after it slides.
    func timeline(at progress: Double) -> Timeline {
        let progress = progress.isFinite ? min(max(progress, 0), 1) : 1
        let share = closes ? progress : 1 - progress
        var timeline = fuller
        for span in spans {
            let length = Int64(Double(max(span.range.duration.nanoseconds, 0)) * share)
            guard length > 0 else { continue }
            let end = min(span.range.start + MediaTime(nanoseconds: length), span.range.end)
            timeline.cuts.append(Timeline.Cut(id: span.id, range: TimeRange(start: span.range.start, end: end)))
        }
        return timeline
    }

    /// The runs of `film`, which is this motion's at some step of the way, each counted from
    /// where it will be counted once the film has landed. The perforations and frames then
    /// travel with their footage, and nothing jumps at the end. Footage on its way out has
    /// no place there: it keeps the count it had, and goes under the splice.
    func runs(of film: TimelineFilm) -> [TimelineFilm.Run] {
        film.runs.flatMap { run in
            let first = film.sourceTime(at: run.start, side: .latest)
            let last = film.sourceTime(at: run.end, side: .earliest)
            // What is left of a span that closes is one run, and the film after it another.
            let ends = closes ? spans.map(\.range.end).filter { $0 > first && $0 < last } : []
            let edges = [first] + ends + [last]
            return zip(edges, edges.dropFirst()).map { from, to in
                let start = run.start + (from - first)
                let isGoing = closes && spans.contains { $0.range.start <= from && from < $0.range.end }
                let counted =
                    Self.last(in: isGoing ? starts.old : starts.new, upTo: from)
                    ?? Start(moment: from, uncutFrom: from)
                return TimelineFilm.Run(
                    start: start, end: run.start + (to - first), origin: start - (from - counted.moment),
                    uncutFrom: counted.uncutFrom)
            }
        }
    }

    private static func starts(of film: TimelineFilm) -> [Start] {
        film.runs.map { Start(moment: film.sourceTime(at: $0.start, side: .latest), uncutFrom: $0.uncutFrom) }
    }

    /// The last of `starts`, which are in order, that is not after `moment`.
    private static func last(in starts: [Start], upTo moment: MediaTime) -> Start? {
        var (low, high) = (starts.startIndex, starts.endIndex)
        while low < high {
            let middle = low + (high - low) / 2
            if starts[middle].moment <= moment { low = middle + 1 } else { high = middle }
        }
        return low > starts.startIndex ? starts[low - 1] : nil
    }

    /// What is left of `ranges` once `others` are taken out. Both are in order and do not overlap.
    private static func subtract(_ others: [TimeRange], from ranges: [TimeRange]) -> [TimeRange] {
        var left: [TimeRange] = []
        var index = others.startIndex
        for range in ranges {
            var cursor = range.start
            while index < others.endIndex, others[index].end <= cursor { index += 1 }
            var next = index
            while next < others.endIndex, others[next].start < range.end {
                if others[next].start > cursor { left.append(TimeRange(start: cursor, end: others[next].start)) }
                cursor = max(cursor, others[next].end)
                next += 1
            }
            if cursor < range.end { left.append(TimeRange(start: cursor, end: range.end)) }
        }
        return left
    }
}

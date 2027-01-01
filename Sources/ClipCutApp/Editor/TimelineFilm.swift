import ClipCutCore

/// The recording as the timeline draws it: one strip of film with every cut closed up.
///
/// A place on the film is a time counted from the strip's left end. The trimmed ends are
/// still on the strip, outside the handles, so a handle keeps its place while it is
/// dragged. The finished video is the film between the handles.
struct TimelineFilm: Equatable, Sendable {
    /// Length of the recording.
    let sourceDuration: MediaTime
    /// Length of the strip: the recording less every cut.
    let length: MediaTime
    /// Where the left trim handle is. The ruler's 00:00.
    let start: MediaTime
    /// Where the right trim handle is.
    let end: MediaTime
    /// The trim in the recording's time. A handle set inside a cut from outside the editor
    /// sits at that cut's splice, where `sourceTime(at:side:)` gives the cut's edges, so an
    /// edit that leaves a handle where it is takes its time from here.
    let window: TimeRange
    /// Each join between the handles, in order along the film.
    let splices: [Splice]
    /// Each split between the handles, in order along the film. One where footage is cut or
    /// trimmed away, or on the edge of that, doesn't show.
    let splits: [Split]
    /// The spans of the recording that are on the strip, in order.
    private let pieces: [Piece]

    /// Where the film was joined after a cut.
    struct Splice: Equatable, Sendable, Identifiable {
        /// The first of its cuts.
        let id: String
        /// Where the join is on the film.
        let position: MediaTime
        /// The footage it takes out of the finished video, in the recording's time.
        let removed: TimeRange
        /// The cuts behind it that reach between the handles. A mark that ran across a
        /// splice added a cut over the old one. Removing them all puts the footage back.
        let cuts: [String]
    }

    /// Where the film is cut in two with nothing taken out.
    struct Split: Equatable, Sendable, Identifiable {
        let id: String
        let position: MediaTime
    }

    private struct Piece: Equatable, Sendable {
        /// The span of the recording.
        let source: TimeRange
        /// Where it starts on the film.
        let position: MediaTime
    }

    /// Which of the two moments at a splice is meant: the one before the footage taken
    /// out, or the one after it. Away from a splice there is only one.
    enum Side: Sendable {
        case earliest, latest
    }

    init(_ timeline: Timeline) {
        let whole = TimeRange(start: .zero, end: max(timeline.sourceDuration, .zero))
        sourceDuration = whole.end

        // Every cut inside the recording, in order, with overlapping and touching ones joined.
        var gaps: [(range: TimeRange, cuts: [Timeline.Cut])] = []
        let cuts = timeline.cuts
            .compactMap { cut in cut.range.clamped(to: whole).map { Timeline.Cut(id: cut.id, range: $0) } }
            // By id too, so a splice keeps its id when two of its cuts start together. The
            // shorter id goes first: `cut-9` is older than `cut-10`.
            .sorted {
                ($0.range.start, $0.id.utf8.count, $0.id) < ($1.range.start, $1.id.utf8.count, $1.id)
            }
        for cut in cuts {
            if let last = gaps.last, cut.range.start <= last.range.end {
                gaps[gaps.count - 1].range.end = max(last.range.end, cut.range.end)
                gaps[gaps.count - 1].cuts.append(cut)
            } else {
                gaps.append((cut.range, [cut]))
            }
        }

        var pieces: [Piece] = []
        var cursor = MediaTime.zero
        var position = MediaTime.zero
        for gap in gaps {
            if gap.range.start > cursor {
                pieces.append(Piece(source: TimeRange(start: cursor, end: gap.range.start), position: position))
                position += gap.range.start - cursor
            }
            cursor = gap.range.end
        }
        if cursor < whole.end {
            pieces.append(Piece(source: TimeRange(start: cursor, end: whole.end), position: position))
            position += whole.end - cursor
        }
        self.pieces = pieces
        length = position

        let window = TimeRange(start: max(timeline.trim.start, .zero), end: min(timeline.trim.end, whole.end))
        self.window = window
        start = Self.position(ofSource: window.start, in: pieces)
        end = max(Self.position(ofSource: window.end, in: pieces), start)
        splices = gaps.compactMap { gap in
            // A cut wholly in a trimmed end can touch one between the handles. It takes
            // nothing out of the finished video, so it is not one of the splice's cuts.
            let inside = gap.cuts.filter { $0.range.overlaps(window) }.map(\.id)
            guard let removed = gap.range.clamped(to: window), let id = inside.first else { return nil }
            return Splice(
                id: id, position: Self.position(ofSource: removed.start, in: pieces), removed: removed, cuts: inside)
        }

        var splits: [Split] = []
        var gap = gaps.startIndex
        for split in timeline.splits.sorted(by: { $0.time < $1.time }) {
            while gap < gaps.endIndex, gaps[gap].range.end < split.time { gap += 1 }
            let isInGap = gap < gaps.endIndex && gaps[gap].range.start <= split.time
            guard split.time > window.start, split.time < window.end, !isInGap else { continue }
            splits.append(Split(id: split.id, position: Self.position(ofSource: split.time, in: pieces)))
        }
        self.splits = splits
    }

    /// Film between the handles with nothing taken out of it.
    struct Run: Equatable, Sendable {
        let start: MediaTime
        let end: MediaTime
        /// The place its perforations and frames are counted from. It is where the run
        /// starts, or before that while the film slides and part of it is under a splice.
        let origin: MediaTime
        /// The moment of the recording its footage starts at, with a cut before it. In the
        /// first run that is before the left handle: what is only trimmed is not cut.
        let uncutFrom: MediaTime
    }

    /// The film between the handles, from splice to splice.
    var runs: [Run] {
        var edges = [start]
        edges += splices.map(\.position).filter { $0 > start && $0 < end }
        edges.append(end)
        return zip(edges, edges.dropFirst()).map { Run(start: $0, end: $1, origin: $0, uncutFrom: uncutStart(at: $0)) }
    }

    /// Every place between the handles where the film is cut, with footage taken out or not,
    /// in order.
    var lines: [MediaTime] {
        (splices.map(\.position) + splits.map(\.position)).filter { $0 > start && $0 < end }.sorted()
    }

    /// The pieces the finished video is in, from line to line.
    var playedPieces: [TimelineMark] {
        let edges = [start] + lines + [end]
        return zip(edges, edges.dropFirst()).map { TimelineMark(start: $0, end: $1) }
    }

    /// Length of the finished video.
    var finished: MediaTime { end - start }
    /// Film outside the left handle.
    var trimmedFromStart: MediaTime { start }
    /// Film outside the right handle.
    var trimmedFromEnd: MediaTime { length - end }

    /// Where a moment of the recording is on the film. A moment inside a cut is at its splice.
    func position(ofSource time: MediaTime) -> MediaTime {
        Self.position(ofSource: time, in: pieces)
    }

    /// The moment of the recording at a place on the film. Places past either end of the
    /// strip count as that end.
    func sourceTime(at position: MediaTime, side: Side) -> MediaTime {
        switch side {
        case .earliest:
            // The first piece that reaches the place.
            guard position > .zero, let last = pieces.last else { return .zero }
            guard position < length else { return last.source.end }
            let index = Self.firstIndex(in: pieces) { $0.position + $0.source.duration >= position }
            return pieces[index].source.start + (position - pieces[index].position)
        case .latest:
            // The last piece that starts at or before the place.
            guard position < length, let first = pieces.first else { return sourceDuration }
            guard position > .zero else { return first.source.start }
            let index = Self.firstIndex(in: pieces) { $0.position > position } - 1
            return pieces[index].source.start + (position - pieces[index].position)
        }
    }

    /// The start of the footage at a place on the film, back to the cut before it, if any. A
    /// trim is no cut: before the left handle the footage goes on.
    private func uncutStart(at position: MediaTime) -> MediaTime {
        let index = Self.firstIndex(in: pieces) { $0.position > position } - 1
        return index >= 0 ? pieces[index].source.start : .zero
    }

    /// Where a time of the finished video is on the film, kept between the handles.
    func position(ofOutput time: MediaTime) -> MediaTime {
        start + min(max(time, .zero), finished)
    }

    /// The time of the finished video at a place on the film. A place in a trimmed end
    /// counts as the handle beside it.
    func outputTime(at position: MediaTime) -> MediaTime {
        min(max(position, start), end) - start
    }

    /// The stretch of film between the handles that shows a span of the recording. Nil
    /// when all of it is cut or trimmed.
    func stretch(ofSource range: TimeRange) -> TimeRange? {
        let from = max(position(ofSource: range.start), start)
        let to = min(position(ofSource: range.end), end)
        return from < to ? TimeRange(start: from, end: to) : nil
    }

    private static func position(ofSource time: MediaTime, in pieces: [Piece]) -> MediaTime {
        // The last piece that starts at or before the moment. A moment before the first
        // piece is in a cut at the very start of the recording.
        let index = firstIndex(in: pieces) { $0.source.start > time } - 1
        guard index >= 0 else { return .zero }
        return pieces[index].position + (min(time, pieces[index].source.end) - pieces[index].source.start)
    }

    /// Binary search for the first piece where `holds` is true. Pieces are in order, so
    /// once it holds it keeps holding. `pieces.count` if it never does.
    private static func firstIndex(in pieces: [Piece], where holds: (Piece) -> Bool) -> Int {
        var low = 0
        var high = pieces.count
        while low < high {
            let middle = low + (high - low) / 2
            if holds(pieces[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

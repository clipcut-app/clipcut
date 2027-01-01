import ClipCutCore

/// A span of the film, between two places on it: one that was marked, or a piece between
/// two lines. It is a selection, not an edit: it is not saved and Undo ignores it.
struct TimelineMark: Equatable, Sendable {
    var start: MediaTime
    var end: MediaTime

    var length: MediaTime { end - start }
}

/// What trimming, marking and cutting may do, worked out on the film. Nothing here
/// changes a project: each rule gives back the edit to apply, or says why there is none.
enum TimelineRules {
    /// At least this much film always stays between the handles.
    static let leastFilm = MediaTime.milliseconds(500)
    /// A mark shorter than this is dropped.
    static let leastMark = MediaTime.milliseconds(100)
    /// A handle or a mark's edge snaps to the playhead and to lines this close, in points.
    static let snapDistance = 6.0
    /// A drag shorter than this, in points, is a click.
    static let clickDistance = 3.0

    enum End: Sendable {
        case start, end
    }

    /// A recording this short can't be trimmed or cut.
    static func isTooShort(_ film: TimelineFilm) -> Bool {
        film.sourceDuration <= leastFilm
    }

    // MARK: Trim

    /// Where a handle stops when it is moved to `position`: on the strip, and leaving
    /// `leastFilm` between the handles. A handle that already leaves less, in a project
    /// edited elsewhere, can only move outward.
    static func handlePosition(_ end: End, movedTo position: MediaTime, on film: TimelineFilm) -> MediaTime {
        guard !isTooShort(film) else { return end == .start ? film.start : film.end }
        switch end {
        case .start:
            let limit = max(film.end - min(leastFilm, film.end), film.start)
            return min(max(position, .zero), limit)
        case .end:
            let limit = min(film.start + min(leastFilm, film.length - film.start), film.end)
            return max(min(position, film.length), limit)
        }
    }

    /// The trim once a handle has been moved to `position`, or nil if that leaves it where
    /// it is. A start handle on a splice takes the moment after the cut and an end handle
    /// the moment before it, so the cut ends up in the trimmed end.
    static func trim(_ end: End, movedTo position: MediaTime, on film: TimelineFilm) -> TimeRange? {
        let place = handlePosition(end, movedTo: position, on: film)
        switch end {
        case .start:
            guard place != film.start else { return nil }
            return TimeRange(start: film.sourceTime(at: place, side: .latest), end: film.window.end)
        case .end:
            guard place != film.end else { return nil }
            return TimeRange(start: film.window.start, end: film.sourceTime(at: place, side: .earliest))
        }
    }

    /// The trim with one end back at the edge of the recording, or nil if it is there already.
    static func trimReset(_ end: End, on film: TimelineFilm) -> TimeRange? {
        let reset =
            switch end {
            case .start: TimeRange(start: .zero, end: film.window.end)
            case .end: TimeRange(start: film.window.start, end: film.sourceDuration)
            }
        return reset == film.window ? nil : reset
    }

    // MARK: Mark

    /// A mark between two places, in either order, kept inside the handles. Nil if it is
    /// shorter than `leastMark`.
    static func mark(from one: MediaTime, to other: MediaTime, on film: TimelineFilm) -> TimelineMark? {
        let start = min(max(min(one, other), film.start), film.end)
        let end = min(max(max(one, other), film.start), film.end)
        guard end - start >= leastMark else { return nil }
        return TimelineMark(start: start, end: end)
    }

    /// The mark after one of its edges is dragged to `position`. The other edge stays put,
    /// and the dragged one stops `leastMark` short of it.
    static func mark(
        _ mark: TimelineMark, moving end: End, to position: MediaTime, on film: TimelineFilm
    ) -> TimelineMark {
        var mark = fitted(mark, on: film)
        switch end {
        case .start: mark.start = max(min(position, mark.end - leastMark), film.start)
        case .end: mark.end = min(max(position, mark.start + leastMark), film.end)
        }
        return mark
    }

    /// The part of a mark between the handles. A mark made before a trim can reach past one.
    private static func fitted(_ mark: TimelineMark, on film: TimelineFilm) -> TimelineMark {
        let start = min(max(mark.start, film.start), film.end)
        return TimelineMark(start: start, end: min(max(mark.end, start), film.end))
    }

    /// The mark after I or O with the playhead at `position`. I starts it there and keeps
    /// the end it had, or runs to the right handle; O ends it there and keeps the start it
    /// had, or runs from the left handle. Nil, leaving the mark as it was, if that is under
    /// `leastMark`. `position` is a place on the film, as everywhere in these rules: a
    /// playhead's time in the finished video goes through `film.position(ofOutput:)` first.
    static func mark(
        _ mark: TimelineMark?, setting end: End, at position: MediaTime, on film: TimelineFilm
    ) -> TimelineMark? {
        let position = min(max(position, film.start), film.end)
        switch end {
        case .start:
            let other = mark.map(\.end).flatMap { $0 - position > leastMark ? $0 : nil } ?? film.end
            return other - position >= leastMark ? Self.mark(from: position, to: other, on: film) : nil
        case .end:
            let other = mark.map(\.start).flatMap { position - $0 > leastMark ? $0 : nil } ?? film.start
            return position - other >= leastMark ? Self.mark(from: other, to: position, on: film) : nil
        }
    }

    // MARK: Cut

    /// Whether cutting `mark` would leave less than `leastFilm`.
    static func leavesTooLittle(_ mark: TimelineMark, on film: TimelineFilm) -> Bool {
        film.finished - fitted(mark, on: film).length < leastFilm
    }

    /// The span of the recording that cutting `mark` removes, or nil if the cut is refused.
    /// A mark that starts or ends on a splice takes in the footage already cut there, so
    /// the two become one splice.
    static func cut(_ mark: TimelineMark, on film: TimelineFilm) -> TimeRange? {
        let mark = fitted(mark, on: film)
        guard !isTooShort(film), mark.length > .zero, !leavesTooLittle(mark, on: film) else { return nil }
        let range = TimeRange(
            start: film.sourceTime(at: mark.start, side: .earliest), end: film.sourceTime(at: mark.end, side: .latest))
        return range.clamped(to: film.window)
    }

    /// Whether the film is cut already, or ends, less than `frame` from `position`. A cut
    /// at the playhead does nothing there. Without `countingEnds`, only whether it is cut.
    static func isLine(
        near position: MediaTime, frame: MediaTime, on film: TimelineFilm, countingEnds: Bool = true
    ) -> Bool {
        let places = countingEnds ? [film.start, film.end] + film.lines : film.lines
        return places.contains { max($0 - position, position - $0) < frame }
    }

    /// The edit that deletes a piece, or nil if it would leave too little. The first and the
    /// last piece become trimmed ends.
    static func delete(_ piece: TimelineMark, on film: TimelineFilm) -> EditCommand? {
        guard let range = cut(piece, on: film) else { return nil }
        if piece.start <= film.start { return trim(.start, movedTo: piece.end, on: film).map(EditCommand.trim) }
        if piece.end >= film.end { return trim(.end, movedTo: piece.start, on: film).map(EditCommand.trim) }
        return .cut(range)
    }

    // MARK: Moving about

    /// `position` moved onto the nearest of `places` closer than `distance`, or left alone.
    /// A position no film can have is left alone: nothing is near it.
    static func snap(_ position: MediaTime, to places: [MediaTime], within distance: MediaTime) -> MediaTime {
        guard position >= .zero, position <= ProjectLimits.maxDuration else { return position }
        var best = position
        var gap = distance
        for place in places {
            guard place >= .zero, place <= ProjectLimits.maxDuration else { continue }
            let away = place > position ? place - position : position - place
            if away < gap {
                gap = away
                best = place
            }
        }
        return best
    }

    /// Where ↑ and ↓ stop: both handles and every line, as times of the finished video.
    static func stops(on film: TimelineFilm) -> [MediaTime] {
        [.zero] + film.lines.map { $0 - film.start } + [film.finished]
    }

    /// The stop before the playhead, for ↑. Nil at the first one.
    static func stop(before playhead: MediaTime, on film: TimelineFilm) -> MediaTime? {
        let playhead = min(max(playhead, .zero), film.finished)
        return stops(on: film).last { $0 < playhead }
    }

    /// The stop after the playhead, for ↓. The playhead sits on a frame, which can start a
    /// little before the stop it was sent to, so the next stop is at least `frame` later.
    static func stop(after playhead: MediaTime, frame: MediaTime, on film: TimelineFilm) -> MediaTime? {
        let playhead = min(max(playhead, .zero), film.finished)
        return stops(on: film).first { $0 > playhead && $0 - playhead >= frame }
    }
}

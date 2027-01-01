import ClipCutCore

/// The film one zoom can be on: between the zooms beside it, each with the time the picture
/// needs to pull back, and between the handles.
struct ZoomRoom: Sendable {
    let film: TimelineFilm
    /// Where the zoom can start and end on the film.
    let start: MediaTime
    let end: MediaTime
    /// There is a zoom on both sides.
    let isBetweenZooms: Bool
    /// The moments of the recording taken in by an end that is on a trim handle: the footage
    /// trimmed beyond it too, up to the next zoom there. Dragging the handle out again then
    /// leaves no gap.
    private let beyond: TimeRange

    /// The room round a moment of the recording that no zoom but `id` covers, or all of the
    /// film when it is nil.
    init(
        around time: MediaTime?, leavingOut id: String? = nil, in settings: ZoomSettings, playing: [ZoomRegion],
        on film: TimelineFilm
    ) {
        self.film = film
        let gap = ZoomSettings.leastGap
        let others = playing.filter { $0.id != id }
        let before = time.flatMap { time in others.last { $0.range.start <= time } }
        let after = time.flatMap { time in others.first { $0.range.start > time } }
        isBetweenZooms = before != nil && after != nil
        let earliest = before.map { $0.range.end + gap } ?? .zero
        let latest = after.map { $0.range.start - gap } ?? film.sourceDuration
        start = max(film.position(ofSource: earliest), film.start)
        end = min(film.position(ofSource: latest), film.end)

        // Zooms in a trimmed end don't play, but would once the handle is dragged out.
        let hidden = settings.regions.filter { $0.id != id && ($0.isAdded || settings.isEnabled) }.map(\.range)
        let window = film.window
        let trimmedBefore = hidden.filter { $0.end <= window.start }.map { $0.end + gap }.max() ?? .zero
        let trimmedAfter = hidden.filter { $0.start >= window.end }.map { $0.start - gap }.min() ?? film.sourceDuration
        beyond = TimeRange(
            start: min(max(earliest, trimmedBefore), film.sourceTime(at: film.start, side: .latest)),
            end: max(min(latest, trimmedAfter), film.sourceTime(at: film.end, side: .earliest)))
    }

    /// The moment of the recording for a zoom's start or end at a place on the film. At a
    /// splice it is the side the zoom is on.
    func sourceTime(of end: TimelineRules.End, at position: MediaTime) -> MediaTime {
        switch end {
        case .start: position <= film.start ? beyond.start : film.sourceTime(at: position, side: .latest)
        case .end: position >= film.end ? beyond.end : film.sourceTime(at: position, side: .earliest)
        }
    }

    func range(from start: MediaTime, to end: MediaTime) -> TimeRange {
        TimeRange(start: sourceTime(of: .start, at: start), end: sourceTime(of: .end, at: end))
    }
}

/// Where a zoom goes on the film: a new one, and one that is moved or resized. Nothing here
/// changes a project.
enum ZoomRules {
    /// How close a new zoom goes, as far as one made from clicks.
    static let standardLevel = ZoomPlanner.scale
    /// A zoom is at least this long on the film.
    static let leastLength = MediaTime.milliseconds(1_000)
    /// How long a new one is with nothing marked.
    static let newLength = MediaTime.milliseconds(3_000)
    /// How long the picture takes to close in.
    static let closingIn = MediaTime.milliseconds(Int64((ZoomCamera.zoomIn * 1000).rounded()))

    /// Where a new zoom goes, or why there is none.
    enum NewZoom: Equatable, Sendable {
        case range(TimeRange)
        /// The playhead is on a zoom.
        case hereAlready
        /// Under `leastLength` is free between the zooms on both sides.
        case noRoom
        /// The marked span, or the film there is, is under `leastLength`.
        case tooShort
    }

    /// A zoom for the playhead at `position`: it has just closed in there. With less room it
    /// shifts, and then gets shorter.
    static func newZoom(
        at position: MediaTime, in settings: ZoomSettings, playing: [ZoomRegion], on film: TimelineFilm
    ) -> NewZoom {
        let time = film.sourceTime(at: position, side: .latest)
        guard !playing.contains(where: { $0.range.start <= time && time < $0.range.end }) else { return .hereAlready }
        let room = ZoomRoom(around: time, in: settings, playing: playing, on: film)
        let space = room.end - room.start
        guard space >= leastLength else { return room.isBetweenZooms ? .noRoom : .tooShort }
        let length = min(space, newLength)
        let start = min(max(position - closingIn, room.start), room.end - length)
        return .range(room.range(from: start, to: start + length))
    }

    /// A zoom over exactly `span`. It plays in place of any zoom under it.
    static func newZoom(over span: TimelineMark, in settings: ZoomSettings, on film: TimelineFilm) -> NewZoom {
        guard span.length >= leastLength else { return .tooShort }
        let room = ZoomRoom(around: nil, in: settings, playing: [], on: film)
        return .range(room.range(from: span.start, to: span.end))
    }

    /// The zoom's range once one of its ends is at `position`, or nil if that leaves it where
    /// it is. One shorter than `leastLength` can only grow.
    static func resize(
        _ zoom: FilmZoom, _ end: TimelineRules.End, to position: MediaTime, from range: TimeRange, in room: ZoomRoom
    ) -> TimeRange? {
        let span = zoom.span
        let least = min(leastLength, span.duration)
        switch end {
        case .start:
            let place = min(max(position, min(room.start, span.start)), span.end - least)
            guard place != span.start else { return nil }
            return TimeRange(start: room.sourceTime(of: .start, at: place), end: range.end)
        case .end:
            let place = max(min(position, max(room.end, span.end)), span.start + least)
            guard place != span.end else { return nil }
            return TimeRange(start: range.start, end: room.sourceTime(of: .end, at: place))
        }
    }

    /// The zoom's range moved along the film by `distance`, as long there as it was, or nil if
    /// it can't go anywhere.
    static func move(_ zoom: FilmZoom, by distance: MediaTime, in room: ZoomRoom) -> TimeRange? {
        let span = zoom.span
        let first = min(room.start, span.start)
        let last = max(room.end - span.duration, span.start)
        let start = min(max(span.start + distance, first), last)
        guard start != span.start else { return nil }
        return room.range(from: start, to: start + span.duration)
    }

    /// `distance` changed so that the end of `span` nearest to one of `places` lands on it, if
    /// that is closer than `reach`.
    static func snap(
        _ span: TimeRange, movedBy distance: MediaTime, to places: [MediaTime], within reach: MediaTime
    ) -> MediaTime {
        let shifts = [span.start, span.end].map { edge in
            TimelineRules.snap(edge + distance, to: places, within: reach) - (edge + distance)
        }
        let nearest = shifts.filter { $0 != .zero }.min { max($0, .zero - $0) < max($1, .zero - $1) }
        return distance + (nearest ?? .zero)
    }

    /// The first place on the film where the zoom at `span` is fully close. One that the video
    /// opens with is close from its start. `frame` is one frame of the video: a zoom too short
    /// to close in counts as closest on its last one.
    static func closePlace(of range: TimeRange, at span: TimeRange, frame: MediaTime, on film: TimelineFilm)
        -> MediaTime
    {
        if range.start <= film.sourceTime(at: film.start, side: .latest) { return span.start }
        let closed = film.position(ofSource: range.start + closingIn)
        return max(min(closed, span.end - frame), span.start)
    }
}

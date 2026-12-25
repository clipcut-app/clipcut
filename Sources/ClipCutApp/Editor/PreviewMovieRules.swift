import ClipCutCore
import Foundation

/// One kept span of the recording, placed in the preview's joined video.
struct PlacedSpan: Equatable, Sendable {
    /// The part of the movie's track to play.
    let source: TimeRange
    /// Where it starts in the finished video.
    let at: MediaTime
}

/// The parts of opening and joining the preview movie that need no AVFoundation.
enum PreviewMovieRules {
    /// Lays the kept spans end to end as the finished video does. A span the movie's track
    /// does not fully cover keeps its whole length: the part with no frames is left empty,
    /// so every later frame stays at the time the plan gives it.
    static func place(_ kept: [TimeRange], track: TimeRange) -> [PlacedSpan] {
        var placed: [PlacedSpan] = []
        var start = MediaTime.zero
        for span in kept {
            let source = TimeRange(start: max(span.start, track.start), end: min(span.end, track.end))
            if source.start < source.end {
                placed.append(PlacedSpan(source: source, at: start + (source.start - span.start)))
            }
            start += span.duration
        }
        return placed
    }

    /// The kept span on show at `time` in the finished video.
    static func span(at time: MediaTime, in spans: [PlacedSpan]) -> PlacedSpan? {
        spans.last { $0.at <= time }
    }

    /// The time in the recording that `span` shows at `time`. Past the span's last frame, the
    /// span's last moment.
    static func sourceTime(at time: MediaTime, in span: PlacedSpan) -> MediaTime {
        let last = span.source.end - MediaTime(nanoseconds: 1)
        return min(max(span.source.start + (time - span.at), span.source.start), last)
    }

    /// When a frame that starts at `start` in the recording starts showing in `span`: at the
    /// splice, if a cut left only its end.
    static func shownAt(_ start: MediaTime, in span: PlacedSpan) -> MediaTime {
        span.at + (max(start, span.source.start) - span.source.start)
    }

    /// Whether a movie that failed is opened again: once, and again only when the last time
    /// was over a minute ago, so one that fails each time is not opened forever.
    static func opensAgain(after last: ContinuousClock.Instant?, at now: ContinuousClock.Instant) -> Bool {
        last.map { now - $0 > .seconds(60) } ?? true
    }

    /// Whether a player that stopped at `time` has played a movie of length `duration` to its
    /// end. It can stop up to a frame or so early.
    static func isEnd(_ time: MediaTime, of duration: MediaTime) -> Bool {
        duration - time <= .milliseconds(250)
    }

    /// Whether a movie's frames have a size the renderer takes: at least a pixel, and no
    /// side over the project's limit.
    static func isReadable(size: CGSize) -> Bool {
        let sides = 1.0...Double(ProjectLimits.maxPixelDimension)
        return sides.contains(Double(size.width)) && sides.contains(Double(size.height))
    }

    /// The latest time a frame that starts at `shownAt` is known to be the one for. The
    /// player can hand over an earlier seek's frame for a moment after a later seek has
    /// finished, and nothing says which seek it is from, so of the times `asked` for lately
    /// only the first one from its start on is sure. Nil when it is for none of them, or
    /// when one of the `spans` starts in between: a cut can leave only the end of a frame, and
    /// what comes before the splice is then another one's.
    static func lastKnownTime(shownAt: MediaTime, asked: [MediaTime], spans: [MediaTime] = []) -> MediaTime? {
        let later = asked.filter { $0 >= shownAt }
        guard let first = later.min(), let last = later.max() else { return nil }
        return spans.contains { shownAt < $0 && $0 <= last } ? nil : first
    }

    /// Whether a frame that starts at `start` shows more of what is at `time` than the one
    /// on show, which starts at `shown`. A frame that starts after `time` shows none of it.
    static func isNearer(_ start: MediaTime, than shown: MediaTime?, to time: MediaTime) -> Bool {
        guard start <= time else { return false }
        guard let shown, shown <= time else { return true }
        return start > shown
    }
}

/// The places the paused player was at or was sent to lately. It can hand over the frame
/// for an earlier one after a later seek has finished, and does not say which it is for.
struct AskedPlaces {
    /// How many of the last finished seeks a frame can still be for.
    static let finishedSeeks = 3
    /// The most places remembered, for a long drag in which no seek finishes. Past that a
    /// late frame can be for one forgotten, as after playing.
    static let most = 1000

    private var places: [(time: MediaTime, isFinished: Bool)] = []
    /// After playing, a late frame can be from anywhere: the seeks that have to finish
    /// before none can be.
    private var unsure = 0

    /// The places a frame handed over now can be for, or nil when it can be from anywhere.
    var times: [MediaTime]? { unsure > 0 ? nil : places.map(\.time) }

    mutating func sent(to time: MediaTime, from place: MediaTime) {
        if places.count + 2 > Self.most { played() }
        places += [(place, false), (time, false)]
    }

    /// The last seek finished.
    mutating func finished() {
        guard !places.isEmpty else { return }
        places[places.count - 1].isFinished = true
        unsure = max(unsure - 1, 0)
        let finished = places.indices.filter { places[$0].isFinished }
        if finished.count > Self.finishedSeeks { places.removeFirst(finished[finished.count - Self.finishedSeeks]) }
    }

    /// It has played, and forgets where it was before.
    mutating func played() {
        places = []
        unsure = Self.finishedSeeks
    }
}

/// Frames the paused preview showed lately, so scrubbing back over them shows each at once
/// with no seek. A frame shown for a time stands for every time from its own up to that
/// one: nothing in the movie starts in between. Asked for again later in its stretch, it
/// stretches to there.
struct RecentFrames<Picture> {
    private struct Kept {
        let from: MediaTime
        var upTo: MediaTime
        let picture: Picture
        let bytes: Int
    }

    /// The most bytes kept, and the most frames.
    let budget: Int
    let most: Int
    /// Oldest first.
    private var kept: [Kept] = []
    private(set) var bytes = 0

    init(budget: Int, most: Int) {
        self.budget = max(budget, 0)
        self.most = max(most, 0)
    }

    var count: Int { kept.count }

    /// The frame kept for `time`, and the time it starts at. It becomes the newest.
    mutating func frame(at time: MediaTime) -> (picture: Picture, time: MediaTime)? {
        guard let index = kept.lastIndex(where: { $0.from <= time && time <= $0.upTo }) else { return nil }
        let found = kept.remove(at: index)
        kept.append(found)
        return (found.picture, found.from)
    }

    /// Keeps `picture`, the frame starting at `shownAt` that the movie showed for `askedFor`.
    /// A frame said to start after the time it was shown for is not kept, and a frame
    /// larger than the whole budget is not either.
    mutating func keep(_ picture: Picture, shownAt: MediaTime, askedFor: MediaTime, bytes: Int) {
        guard shownAt <= askedFor, bytes >= 0, bytes <= budget, most > 0 else { return }
        var upTo = askedFor
        if let index = kept.firstIndex(where: { $0.from == shownAt }) {
            upTo = max(upTo, kept[index].upTo)
            self.bytes -= kept[index].bytes
            kept.remove(at: index)
        }
        // A stretch that crosses another frame's start can't be right for both. The newer
        // one is kept.
        for index in kept.indices.reversed() where kept[index].from <= upTo && shownAt <= kept[index].upTo {
            self.bytes -= kept[index].bytes
            kept.remove(at: index)
        }
        kept.append(Kept(from: shownAt, upTo: upTo, picture: picture, bytes: bytes))
        self.bytes += bytes
        while self.bytes > budget || kept.count > most {
            self.bytes -= kept.removeFirst().bytes
        }
    }

    mutating func removeAll() {
        kept.removeAll()
        bytes = 0
    }
}

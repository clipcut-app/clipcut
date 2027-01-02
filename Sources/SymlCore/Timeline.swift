/// Which parts of a recording end up in the exported video.
///
/// The recording itself is never changed. The timeline keeps the `trim` window
/// and removes every `cut` inside it; whatever is left plays back to back.
public struct Timeline: Hashable, Sendable, Codable {
    /// Length of the recorded media.
    public var sourceDuration: MediaTime
    /// The part of the recording to keep. Defaults to all of it.
    public var trim: TimeRange
    /// Spans removed from inside the trim window. May overlap; overlaps are merged.
    public var cuts: [Cut]
    /// Places where the film is cut in two with nothing removed, in no particular order.
    ///
    /// They only mark where a piece ends for editing, so they never change what plays. One
    /// inside trimmed or cut footage stays, and is there again when the footage is put back.
    public var splits: [Split]

    public init(sourceDuration: MediaTime, trim: TimeRange? = nil, cuts: [Cut] = [], splits: [Split] = []) {
        self.sourceDuration = sourceDuration
        self.trim = trim ?? TimeRange(start: .zero, end: sourceDuration)
        self.cuts = cuts
        self.splits = splits
    }

    /// Files without `splits` have none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sourceDuration: try container.decode(MediaTime.self, forKey: .sourceDuration),
            trim: try container.decode(TimeRange.self, forKey: .trim),
            cuts: try container.decode([Cut].self, forKey: .cuts),
            splits: decoder.reads(version: 4)
                ? try container.decodeIfPresent([Split].self, forKey: .splits) ?? [] : [])
    }

    public struct Cut: Hashable, Sendable, Codable, Identifiable {
        public var id: String
        public var range: TimeRange

        public init(id: String, range: TimeRange) {
            self.id = id
            self.range = range
        }
    }

    public struct Split: Hashable, Sendable, Codable, Identifiable {
        public var id: String
        /// Source time of the first frame after the split.
        public var time: MediaTime

        public init(id: String, time: MediaTime) {
            self.id = id
            self.time = time
        }
    }

    /// The spans of source time that play, in order, with no overlaps and no empty spans.
    public var keptSegments: [TimeRange] {
        let window = TimeRange(start: max(trim.start, .zero), end: min(trim.end, sourceDuration))
        guard !window.isEmpty else { return [] }

        var segments: [TimeRange] = []
        var cursor = window.start
        for removed in mergedCuts(within: window) {
            if removed.start > cursor {
                segments.append(TimeRange(start: cursor, end: removed.start))
            }
            cursor = max(cursor, removed.end)
        }
        if cursor < window.end {
            segments.append(TimeRange(start: cursor, end: window.end))
        }
        return segments
    }

    /// Builds the source and output mapping for the current `trim` and `cuts`.
    ///
    /// Building it clamps, sorts and merges every cut. Code that maps many times,
    /// such as once per frame or once per input event, should keep the result
    /// and build a new one only when `trim`, `cuts` or `sourceDuration` change.
    public func makeMap() -> TimelineMap { TimelineMap(self) }

    /// Length of the exported video.
    public var outputDuration: MediaTime {
        keptSegments.reduce(.zero) { $0 + $1.duration }
    }

    /// The source time shown at `outputTime` in the export, or `nil` if it is past the end.
    ///
    /// Builds a ``TimelineMap`` on every call. Use ``makeMap()`` when mapping more than once.
    public func sourceTime(atOutput outputTime: MediaTime) -> MediaTime? {
        makeMap().sourceTime(atOutput: outputTime)
    }

    /// Where `sourceTime` lands in the export, or `nil` if that moment was trimmed or cut.
    ///
    /// Builds a ``TimelineMap`` on every call. Use ``makeMap()`` when mapping more than once.
    public func outputTime(atSource sourceTime: MediaTime) -> MediaTime? {
        makeMap().outputTime(atSource: sourceTime)
    }

    /// An id for a new cut that is not used by any existing cut.
    public func nextCutID() -> String {
        ElementID.next(prefix: "cut-", existing: cuts.map(\.id))
    }

    /// An id for a new split that is not used by any existing split.
    public func nextSplitID() -> String {
        ElementID.next(prefix: "split-", existing: splits.map(\.id))
    }

    private func mergedCuts(within window: TimeRange) -> [TimeRange] {
        let clipped = cuts.compactMap { $0.range.clamped(to: window) }.sorted { $0.start < $1.start }
        var merged: [TimeRange] = []
        for range in clipped {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

/// A timeline's kept segments with the output time each one starts at, so that
/// mapping between source and output time is a binary search with no allocation.
///
/// It is a snapshot: build a new one after `trim`, `cuts` or `sourceDuration` change.
public struct TimelineMap: Hashable, Sendable {
    /// The spans of source time that play, in order, with no overlaps and no empty spans.
    public let keptSegments: [TimeRange]
    /// `outputStarts[i]` is where `keptSegments[i]` begins in the export.
    private let outputStarts: [MediaTime]
    /// Length of the exported video.
    public let outputDuration: MediaTime

    public init(_ timeline: Timeline) {
        let segments = timeline.keptSegments
        var starts: [MediaTime] = []
        starts.reserveCapacity(segments.count)
        var elapsed = MediaTime.zero
        for segment in segments {
            starts.append(elapsed)
            elapsed += segment.duration
        }
        keptSegments = segments
        outputStarts = starts
        outputDuration = elapsed
    }

    /// The source time shown at `outputTime` in the export, or `nil` if it is past the end.
    public func sourceTime(atOutput outputTime: MediaTime) -> MediaTime? {
        guard outputTime >= .zero, outputTime < outputDuration else { return nil }
        let index = lastIndex { outputStarts[$0] <= outputTime }
        return keptSegments[index].start + (outputTime - outputStarts[index])
    }

    /// Where `sourceTime` lands in the export, or `nil` if that moment was trimmed or cut.
    public func outputTime(atSource sourceTime: MediaTime) -> MediaTime? {
        guard let first = keptSegments.first, sourceTime >= first.start else { return nil }
        let index = lastIndex { keptSegments[$0].start <= sourceTime }
        let segment = keptSegments[index]
        guard sourceTime < segment.end else { return nil }
        return outputStarts[index] + (sourceTime - segment.start)
    }

    /// Binary search for the last segment index where `isAtOrBefore` holds. The caller
    /// checks that it holds for index 0; segments are in order, so once false it stays false.
    private func lastIndex(where isAtOrBefore: (Int) -> Bool) -> Int {
        var low = 0
        var high = keptSegments.count
        while high - low > 1 {
            let middle = low + (high - low) / 2
            if isAtOrBefore(middle) { low = middle } else { high = middle }
        }
        return low
    }
}

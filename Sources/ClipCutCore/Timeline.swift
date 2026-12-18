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

    public init(sourceDuration: MediaTime, trim: TimeRange? = nil, cuts: [Cut] = []) {
        self.sourceDuration = sourceDuration
        self.trim = trim ?? TimeRange(start: .zero, end: sourceDuration)
        self.cuts = cuts
    }

    public struct Cut: Hashable, Sendable, Codable, Identifiable {
        public var id: String
        public var range: TimeRange

        public init(id: String, range: TimeRange) {
            self.id = id
            self.range = range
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

    /// Length of the exported video.
    public var outputDuration: MediaTime {
        keptSegments.reduce(.zero) { $0 + $1.duration }
    }

    /// The source time shown at `outputTime` in the export, or `nil` if it is past the end.
    public func sourceTime(atOutput outputTime: MediaTime) -> MediaTime? {
        guard outputTime >= .zero else { return nil }
        var elapsed = MediaTime.zero
        for segment in keptSegments {
            let local = outputTime - elapsed
            if local < segment.duration {
                return segment.start + local
            }
            elapsed += segment.duration
        }
        return nil
    }

    /// Where `sourceTime` lands in the export, or `nil` if that moment was trimmed or cut.
    public func outputTime(atSource sourceTime: MediaTime) -> MediaTime? {
        var elapsed = MediaTime.zero
        for segment in keptSegments {
            if segment.contains(sourceTime) {
                return elapsed + (sourceTime - segment.start)
            }
            elapsed += segment.duration
        }
        return nil
    }

    /// An id for a new cut that is not used by any existing cut.
    public func nextCutID() -> String {
        let numbers = cuts.compactMap { cut -> Int? in
            guard cut.id.hasPrefix("cut-") else { return nil }
            return Int(cut.id.dropFirst(4))
        }
        return "cut-\((numbers.max() ?? 0) + 1)"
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

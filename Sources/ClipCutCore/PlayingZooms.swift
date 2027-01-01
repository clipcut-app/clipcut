extension Project {
    /// The zooms that play in the finished video, by where they start.
    ///
    /// The camera, and anything that shows or counts the zooms, goes by this one list.
    public var playingZooms: [ZoomRegion] { zoom.playing(in: timeline.keptSegments) }
}

extension ZoomSettings {
    /// Two zooms less than this much of the recording apart don't both play: it is the time
    /// the picture takes to pull back from the first.
    public static let leastGap = MediaTime.milliseconds(500)

    /// The zooms that play while `keptSegments` is what is left of the recording, by where
    /// they start. Code that has a ``TimelineMap`` passes its segments.
    ///
    /// Zooms planned from clicks are left out while `isEnabled` is off, and so is every zoom
    /// at 1 or less, or with no kept footage in its range: the picture would still pull back
    /// from that one in footage that was kept. Of two closer than ``leastGap``,
    /// the one later in `regions` plays. One that is left out stays in the project, and
    /// plays once there is room for it again.
    public func playing(in keptSegments: [TimeRange]) -> [ZoomRegion] {
        // From the last in the list to the first: each plays if it has room among those that
        // do already. Those are kept by number, latest first, the order planned zooms come in.
        var playing: [Int] = []
        for index in regions.indices.reversed() {
            let region = regions[index]
            guard region.isAdded || isEnabled, region.scale.isFinite, region.scale > 1, !region.range.isEmpty,
                Self.hasKeptFootage(in: region.range, of: keptSegments)
            else { continue }
            var low = 0
            var high = playing.count
            while low < high {
                let middle = (low + high) / 2
                if regions[playing[middle]].range.start > region.range.start { low = middle + 1 } else { high = middle }
            }
            // Those that play are apart, so only the two beside it can be too close.
            let hasRoomBefore = low == playing.count || Self.isApart(regions[playing[low]].range, region.range)
            let hasRoomAfter = low == 0 || Self.isApart(region.range, regions[playing[low - 1]].range)
            if hasRoomBefore, hasRoomAfter { playing.insert(index, at: low) }
        }
        return playing.reversed().map { regions[$0] }
    }

    /// In whole nanoseconds: planned zooms can be exactly `leastGap` apart, and seconds as
    /// Double can round that below it.
    private static func isApart(_ earlier: TimeRange, _ later: TimeRange) -> Bool {
        let (gap, overflow) = later.start.nanoseconds.subtractingReportingOverflow(earlier.end.nanoseconds)
        return overflow ? later.start > earlier.end : gap >= leastGap.nanoseconds
    }

    /// Whether any of `segments` overlaps `range`. The segments are in order and apart.
    private static func hasKeptFootage(in range: TimeRange, of segments: [TimeRange]) -> Bool {
        // The first segment that ends after the range starts is the only one to check.
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].end > range.start { high = middle } else { low = middle + 1 }
        }
        return low < segments.count && segments[low].start < range.end
    }
}

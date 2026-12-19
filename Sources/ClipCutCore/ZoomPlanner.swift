/// Plans the zooms that Zoom in on clicks shows, from the recorded mouse presses.
///
/// Presses less than `joinGap` apart share one zoom. A zoom starts at its first
/// press and lets go `hold` after its last one, at `scale`, following the pointer.
/// Because `hold` is shorter than `joinGap`, zooms never touch.
public enum ZoomPlanner {
    public static let scale = 1.6
    public static let joinGap = MediaTime.milliseconds(2_000)
    public static let hold = MediaTime.milliseconds(1_500)

    /// Zoom regions for a recording of length `duration`, in time order, with IDs
    /// `zoom-1`, `zoom-2`, and so on. Events that fail `InputEvent.isValid` or start
    /// at or after `duration` are left out, and planning stops at
    /// `ProjectLimits.maxZoomRegions`.
    public static func regions(for events: [InputEvent], duration: MediaTime) -> [ZoomRegion] {
        var presses: [MediaTime] = []
        for event in events where event.isValid && event.time < duration {
            if case .press = event.kind { presses.append(event.time) }
        }
        if !presses.isSorted() { presses.sort() }

        var regions: [ZoomRegion] = []
        func close(_ first: MediaTime, _ last: MediaTime) {
            let end = min(last + hold, duration)
            regions.append(
                ZoomRegion(
                    id: "zoom-\(regions.count + 1)", range: TimeRange(start: first, end: end), scale: scale, focus: nil)
            )
        }
        guard var first = presses.first else { return [] }
        var last = first
        for time in presses.dropFirst() {
            if time - last < joinGap {
                last = time
                continue
            }
            close(first, last)
            if regions.count == ProjectLimits.maxZoomRegions { return regions }
            first = time
            last = time
        }
        close(first, last)
        return regions
    }
}

extension Array where Element: Comparable {
    fileprivate func isSorted() -> Bool {
        zip(self, dropFirst()).allSatisfy { $0 <= $1 }
    }
}

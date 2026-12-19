/// Plans the zooms that Zoom in on clicks shows, from the recorded mouse presses.
///
/// Presses less than `joinGap` apart share one zoom. A zoom starts at its first
/// press and lets go `hold` after its last one, at `scale`, following the pointer.
/// Because `hold` is shorter than `joinGap`, zooms never touch.
public enum ZoomPlanner {
    public static let scale = 1.6
    public static let joinGap = MediaTime.milliseconds(2_000)
    public static let hold = MediaTime.milliseconds(1_500)

    /// Zoom regions for `project`'s recording, in time order, with IDs `zoom-1`,
    /// `zoom-2`, and so on. Only presses inside the recorded picture count: events
    /// that fail `InputEvent.isValid`, fall outside the recording's pixels, or come at
    /// or after the recording's end are left out. Planning stops at
    /// `ProjectLimits.maxZoomRegions`. The project itself is not changed.
    public static func regions(for events: [InputEvent], in project: Project) -> [ZoomRegion] {
        let duration = project.timeline.sourceDuration
        let width = Double(project.recording.pixelWidth)
        let height = Double(project.recording.pixelHeight)
        var presses: [MediaTime] = []
        for event in events where event.isValid && event.time < duration {
            if case .press(_, let x, let y) = event.kind, x >= 0, x < width, y >= 0, y < height {
                presses.append(event.time)
            }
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

import Foundation

/// What part of the recording the frame shows at one moment.
public struct CameraView: Hashable, Sendable {
    /// 1 shows the whole recording; 2 shows half its width and height.
    public var scale: Double
    /// The point of the recording at the middle of the frame, from (0, 0) at the top
    /// left to (1, 1) at the bottom right.
    public var center: NormalizedPoint

    public init(scale: Double, center: NormalizedPoint) {
        self.scale = scale
        self.center = center
    }

    public static let whole = CameraView(scale: 1, center: NormalizedPoint(x: 0.5, y: 0.5))
}

/// Where the pointer was during a recording, as the last position in each 10 ms step.
///
/// Positions outside the recorded area are left out: they only say that the pointer is not
/// in it. A view that follows the pointer stays where it was last inside.
///
/// Build one per event list. The editor rebuilds its `ZoomCamera` after every edit of
/// the project; passing the same track means the events are not read again.
public struct PointerTrack: Sendable {
    fileprivate let pixelWidth: Int
    fileprivate let pixelHeight: Int
    fileprivate let times: [Double]
    fileprivate let points: [NormalizedPoint]

    var sampleCount: Int { times.count }

    /// Positions are read from moves, presses and releases that pass `InputEvent.isValid`,
    /// as fractions of the recording's pixel size.
    public init(events: [InputEvent], recording: Recording) {
        pixelWidth = recording.pixelWidth
        pixelHeight = recording.pixelHeight
        var times: [Double] = []
        var points: [NormalizedPoint] = []
        let width = Double(recording.pixelWidth)
        let height = Double(recording.pixelHeight)
        if width > 0, height > 0 {
            var located = events.compactMap { event -> (Double, NormalizedPoint)? in
                guard event.isValid else { return nil }
                switch event.kind {
                case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y):
                    guard x >= 0, x < width, y >= 0, y < height else { return nil }
                    return (event.time.seconds, NormalizedPoint(x: x / width, y: y / height))
                case .scroll, .cursorShape:
                    return nil
                }
            }
            if !zip(located, located.dropFirst()).allSatisfy({ $0.0 <= $1.0 }) {
                located.sort { $0.0 < $1.0 }
            }
            for (time, point) in located {
                let stepStart = (time / ZoomCamera.pointerStep).rounded(.down) * ZoomCamera.pointerStep
                if times.last == stepStart {
                    points[points.count - 1] = point
                } else {
                    times.append(stepStart)
                    points.append(point)
                }
            }
        }
        self.times = times
        self.points = points
    }
}

/// How the picture moves for a project's zoom regions, the same for preview and export.
///
/// A zoom closes in over `zoomIn` from the start of its region and pulls back over
/// `zoomOut` after its end, on the `ease-camera` curve. A region that runs to the end of
/// the recording has no time left to pull back, so the recording ends zoomed in.
///
/// With no focus the view follows the pointer through a critically damped response, so
/// it never overshoots. Before the pointer is first inside the recorded area it counts as
/// where it first appears there, so a zoom on the first click closes in on the click.
///
/// One zoom moves the view at a time: a region that starts before the one before it has
/// finished pulling back is left out, and so is a region with a scale of 1 or less. The
/// zoom planner never makes such regions, and leaving them out keeps the work per frame
/// constant at the region limit. `view(at:)` is pure, so frames can be asked for in any
/// order.
public struct ZoomCamera: Sendable {
    /// Seconds to close in, from the start of a region.
    public static let zoomIn = 0.6
    /// Seconds to pull back, after the end of a region.
    public static let zoomOut = 0.5
    /// How quickly the view follows the pointer, per second. About 2/rate seconds behind.
    public static let followRate = 10.0
    /// Pointer history older than this many seconds counts as where the pointer was then.
    static let followWindow = 1.0
    /// Pointer events are kept as the last position in each step of this many seconds.
    static let pointerStep = 0.01

    private struct Region: Sendable {
        var start: Double
        var end: Double
        var lift: Double
        var focus: NormalizedPoint?
    }

    /// Regions that move the view, sorted by start, none overlapping another's pull-back.
    private let regions: [Region]
    private let starts: [Double]
    private let pointer: PointerTrack

    var regionCount: Int { regions.count }
    var pointerSampleCount: Int { pointer.sampleCount }

    /// Reads the events into a `PointerTrack` first; use `init(project:pointer:)` to reuse one.
    public init(project: Project, events: [InputEvent]) {
        self.init(project: project, pointer: PointerTrack(events: events, recording: project.recording))
    }

    /// A track built for a recording of another pixel size is not used: the view then
    /// centres on the middle wherever it would follow the pointer.
    public init(project: Project, pointer: PointerTrack) {
        let recording = project.recording
        let sameSize = pointer.pixelWidth == recording.pixelWidth && pointer.pixelHeight == recording.pixelHeight
        self.pointer = sameSize ? pointer : PointerTrack(events: [], recording: recording)
        guard project.zoom.isEnabled else {
            (regions, starts) = ([], [])
            return
        }
        let candidates = project.zoom.regions.enumerated().filter { _, region in
            let scale = region.scale.isFinite ? region.scale : 1
            return region.range.end > region.range.start && scale > 1
        }.sorted { ($0.element.range.start, $0.offset) < ($1.element.range.start, $1.offset) }
        // Compared in whole nanoseconds: planned zooms can be exactly `zoomOut` apart,
        // and seconds as Double can round that gap below it.
        let zoomOut = Int64((Self.zoomOut * 1_000_000_000).rounded())
        var kept: [Region] = []
        var lastEnd: Int64?
        for (_, region) in candidates {
            let start = region.range.start.nanoseconds
            if let lastEnd {
                let (gap, overflow) = start.subtractingReportingOverflow(lastEnd)
                guard overflow ? start > lastEnd : gap >= zoomOut else { continue }
            }
            lastEnd = region.range.end.nanoseconds
            let scale = min(region.scale, ZoomRegion.scaleRange.upperBound)
            let focus = region.focus.map { NormalizedPoint(x: unit($0.x), y: unit($0.y)) }
            kept.append(
                Region(
                    start: region.range.start.seconds, end: region.range.end.seconds, lift: scale - 1, focus: focus))
        }
        regions = kept
        starts = kept.map(\.start)
    }

    /// The view at a source time.
    public func view(at time: MediaTime) -> CameraView {
        let t = time.seconds
        guard let index = lastIndex(in: starts, atOrBefore: t) else { return .whole }
        let region = regions[index]
        let amount = region.lift * Self.progress(start: region.start, end: region.end, at: t)
        guard amount > 0 else { return .whole }
        let target = region.focus ?? followedPointer(at: t)
        let scale = 1 + amount
        let margin = 0.5 / scale
        func fit(_ value: Double) -> Double { min(max(value, margin), 1 - margin) }
        return CameraView(scale: scale, center: NormalizedPoint(x: fit(target.x), y: fit(target.y)))
    }

    /// The `ease-camera` curve, cubic-bezier(0.45, 0, 0.15, 1): 0 at 0, 1 at 1, never outside.
    static func ease(_ fraction: Double) -> Double {
        guard fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        var low = 0.0
        var high = 1.0
        for _ in 0..<40 {
            let u = (low + high) / 2
            let x = 3 * (1 - u) * (1 - u) * u * 0.45 + 3 * (1 - u) * u * u * 0.15 + u * u * u
            if x < fraction { low = u } else { high = u }
        }
        let u = (low + high) / 2
        return u * u * (3 - 2 * u)
    }

    /// Rising from 0 to 1 over `zoomIn`, falling back to 0 over `zoomOut` after the end.
    private static func progress(start: Double, end: Double, at t: Double) -> Double {
        let closedIn = ease((min(t, end) - start) / zoomIn)
        guard t > end else { return closedIn }
        guard t < end + zoomOut else { return 0 }
        return closedIn * (1 - ease((t - end) / zoomOut))
    }

    /// The pointer seen through a critically damped response, cut off at
    /// `followWindow` and scaled back to a whole: a weighted mean of where it has
    /// been, so it never goes past any place it was. Each position's weight fades to
    /// nothing as it ages out of the window, so the view never jumps.
    private func followedPointer(at t: Double) -> NormalizedPoint {
        let rate = Self.followRate
        let window = Self.followWindow
        /// Share of the response that comes from more than `age` seconds ago.
        func older(_ age: Double) -> Double { exp(-rate * age) * (1 + rate * age) }

        var x = 0.0
        var y = 0.0
        var newerAge = 0.0
        let times = pointer.times
        let points = pointer.points
        var index = lastIndex(in: times, atOrBefore: t) ?? -1
        while index >= 0, newerAge < window {
            let age = min(t - times[index], window)
            let share = older(newerAge) - older(age)
            x += share * points[index].x
            y += share * points[index].y
            newerAge = age
            index -= 1
        }
        // Before its first event the pointer counts as where it first appears; with no
        // events at all, as in the middle.
        let first = points.first ?? NormalizedPoint(x: 0.5, y: 0.5)
        let unknown = older(newerAge) - older(window)
        let whole = 1 - older(window)
        return NormalizedPoint(x: (x + unknown * first.x) / whole, y: (y + unknown * first.y) / whole)
    }

    private func lastIndex(in times: [Double], atOrBefore t: Double) -> Int? {
        var low = 0
        var high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= t { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}

private func unit(_ value: Double) -> Double {
    value.isNaN ? 0.5 : min(max(value, 0), 1)
}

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

/// How the picture moves for a project's zoom regions, the same for preview and export.
///
/// A zoom closes in over `zoomIn` from the start of its region and pulls back over
/// `zoomOut` after its end, on the `ease-camera` curve. With no focus it follows the
/// pointer through a critically damped response, so it never overshoots. Build one per
/// project and event list; `view(at:)` is pure, so frames can be asked for in any order.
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

    /// Valid regions, sorted by start, in seconds.
    private let regions: [Region]
    private let starts: [Double]
    /// For each region, the latest time any region up to it still moves the view.
    private let reach: [Double]
    private let pointerTimes: [Double]
    private let pointerPoints: [NormalizedPoint]

    var pointerSampleCount: Int { pointerTimes.count }

    public init(project: Project, events: [InputEvent]) {
        guard project.zoom.isEnabled else {
            (regions, starts, reach, pointerTimes, pointerPoints) = ([], [], [], [], [])
            return
        }
        let regions = project.zoom.regions.compactMap { region -> Region? in
            let start = region.range.start.seconds
            let end = region.range.end.seconds
            guard end > start else { return nil }
            let scale = region.scale.isFinite ? min(max(region.scale, 1), ZoomRegion.scaleRange.upperBound) : 1
            let focus = region.focus.map { NormalizedPoint(x: Self.unit($0.x), y: Self.unit($0.y)) }
            return Region(start: start, end: end, lift: scale - 1, focus: focus)
        }.sorted { $0.start < $1.start }
        self.regions = regions
        starts = regions.map(\.start)
        var latest = -Double.infinity
        reach = regions.map { region in
            latest = max(latest, region.end + Self.zoomOut)
            return latest
        }

        var times: [Double] = []
        var points: [NormalizedPoint] = []
        let width = Double(project.recording.pixelWidth)
        let height = Double(project.recording.pixelHeight)
        if width > 0, height > 0, regions.contains(where: { $0.focus == nil }) {
            var located = events.compactMap { event -> (Double, NormalizedPoint)? in
                guard event.isValid else { return nil }
                switch event.kind {
                case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y):
                    return (event.time.seconds, NormalizedPoint(x: Self.unit(x / width), y: Self.unit(y / height)))
                case .scroll, .cursorShape:
                    return nil
                }
            }
            if !zip(located, located.dropFirst()).allSatisfy({ $0.0 <= $1.0 }) {
                located.sort { $0.0 < $1.0 }
            }
            for (time, point) in located {
                let stepStart = (time / Self.pointerStep).rounded(.down) * Self.pointerStep
                if times.last == stepStart {
                    points[points.count - 1] = point
                } else {
                    times.append(stepStart)
                    points.append(point)
                }
            }
        }
        pointerTimes = times
        pointerPoints = points
    }

    /// The view at a source time.
    public func view(at time: MediaTime) -> CameraView {
        let t = time.seconds
        guard var index = lastIndex(in: starts, atOrBefore: t) else { return .whole }

        var lift = 0.0
        var weight = 0.0
        var x = 0.0
        var y = 0.0
        var pointer: NormalizedPoint?
        while index >= 0, reach[index] > t {
            let region = regions[index]
            index -= 1
            let amount = region.lift * Self.progress(start: region.start, end: region.end, at: t)
            guard amount > 0 else { continue }
            let target: NormalizedPoint
            if let focus = region.focus {
                target = focus
            } else {
                if pointer == nil { pointer = followedPointer(at: t) }
                target = pointer!
            }
            lift = max(lift, amount)
            weight += amount
            x += amount * target.x
            y += amount * target.y
        }
        guard weight > 0 else { return .whole }
        let scale = 1 + lift
        let margin = 0.5 / scale
        func fit(_ value: Double) -> Double { min(max(value, margin), 1 - margin) }
        return CameraView(scale: scale, center: NormalizedPoint(x: fit(x / weight), y: fit(y / weight)))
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

    /// 0 outside a region's reach, rising to 1 over `zoomIn`, falling back over `zoomOut`.
    private static func progress(start: Double, end: Double, at t: Double) -> Double {
        let closedIn = ease((min(t, end) - start) / zoomIn)
        guard t > end else { return closedIn }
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
        var index = lastIndex(in: pointerTimes, atOrBefore: t) ?? -1
        while index >= 0, newerAge < window {
            let age = min(t - pointerTimes[index], window)
            let share = older(newerAge) - older(age)
            x += share * pointerPoints[index].x
            y += share * pointerPoints[index].y
            newerAge = age
            index -= 1
        }
        // Before the first pointer event, the pointer counts as in the middle.
        let unknown = older(newerAge) - older(window)
        let whole = 1 - older(window)
        return NormalizedPoint(x: (x + unknown * 0.5) / whole, y: (y + unknown * 0.5) / whole)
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

    private static func unit(_ value: Double) -> Double {
        value.isNaN ? 0.5 : min(max(value, 0), 1)
    }
}

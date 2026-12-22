import ClipCutCore
import Foundation

/// Where the pointer was at each moment of a recording, for drawing the cursor.
///
/// Unsmoothed, the cursor is at the last position recorded at or before a frame's time,
/// which is where the system had it on screen. The amount of smoothing is asked for with
/// each position, so one path serves every edit. Build one per event list, as with a
/// `PointerTrack`, and pass it to every plan made for that recording.
public struct CursorPath: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    /// Recording times in nanoseconds, in order, and the position at each in recording pixels.
    private let times: [Int64]
    private let positions: [SIMD2<Double>]
    /// The times smoothing never reaches past, in order: every press and release, the first
    /// position, and each time the pointer left the recorded area or came back.
    private let fixedTimes: [Int64]

    /// Positions are read from moves, presses and releases that pass `InputEvent.isValid`.
    public init(events: [InputEvent], recording: Recording) {
        pixelWidth = recording.pixelWidth
        pixelHeight = recording.pixelHeight
        var located = events.compactMap { event -> (time: Int64, position: SIMD2<Double>, isClick: Bool)? in
            guard event.isValid else { return nil }
            switch event.kind {
            case .move(let x, let y):
                return (event.time.nanoseconds, SIMD2(x, y), false)
            case .press(_, let x, let y), .release(_, let x, let y):
                return (event.time.nanoseconds, SIMD2(x, y), true)
            case .scroll, .cursorShape:
                return nil
            }
        }
        // Events files are in time order. The sort is stable, so of two events at one time
        // the later one in the list stays later.
        if !zip(located, located.dropFirst()).allSatisfy({ $0.time <= $1.time }) {
            located = located.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map(\.element)
        }
        times = located.map(\.time)
        positions = located.map(\.position)
        var fixedTimes: [Int64] = []
        var wasInside = false
        for (time, position, isClick) in located {
            let isInside = Self.isInside(position, width: pixelWidth, height: pixelHeight)
            if isClick || isInside != wasInside || fixedTimes.isEmpty { fixedTimes.append(time) }
            wasInside = isInside
        }
        self.fixedTimes = fixedTimes
    }

    /// The pointer's position at a recording time, in recording pixels from the top left.
    ///
    /// `nil` before the first position, and while the pointer is outside the recorded
    /// area: a recording has one move to just past the edge when the pointer leaves, and
    /// nothing more until it comes back.
    public func position(at time: MediaTime) -> (x: Double, y: Double)? {
        let count = Self.count(of: times, upTo: time.nanoseconds, in: 0...times.count)
        guard count > 0 else { return nil }
        let position = positions[count - 1]
        guard Self.isInside(position, width: pixelWidth, height: pixelHeight) else { return nil }
        return (position.x, position.y)
    }

    private static func isInside(_ position: SIMD2<Double>, width: Int, height: Int) -> Bool {
        position.x >= 0 && position.x < Double(width) && position.y >= 0 && position.y < Double(height)
    }

    /// How many of `times`, which are in order, are at or before `time`. The answer is
    /// known to be in `range`.
    private static func count(of times: [Int64], upTo time: Int64, in range: ClosedRange<Int>) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

extension CursorPath {
    /// How far smoothing of 1 looks to each side of a time, in nanoseconds. Less smoothing
    /// looks less far.
    static let fullReach: Int64 = 160_000_000
    /// The longest the pointer takes to get to a recorded position, in nanoseconds. Moves
    /// are recorded once a frame while it moves, so after a longer gap it was at rest first.
    static let longestStep: Int64 = 50_000_000
    /// Weights of the places averaged to one side of a time, nearest first. They fall to
    /// zero at the reach.
    private static let weights: [Double] = (1...16).map { step in
        let falling = cos(Double(step) / 17 * .pi / 2)
        return falling * falling
    }

    /// The pointer's position at a recording time with its path smoothed, from 0 for the
    /// path as recorded to 1.
    ///
    /// It is an average of where the pointer was shortly before and shortly after, the same
    /// to both sides, so the cursor doesn't trail behind the pointer and steady movement
    /// stays as it was. The average reaches no further than the nearest press or release,
    /// so there the cursor is exactly where the click was made, and it is `nil` at the same
    /// times as the recorded path. The work doesn't grow with the number of positions near.
    public func position(at time: MediaTime, smoothing: Double) -> (x: Double, y: Double)? {
        guard let recorded = position(at: time) else { return nil }
        guard smoothing > 0 else { return recorded }
        // Far from the end of the clock, so nothing below overflows.
        let time = min(time.nanoseconds, .max - Self.fullReach)
        let reach = min(Int64(min(smoothing, 1) * Double(Self.fullReach)), timeToNearestFixed(time))
        let near = max(1, Self.count(of: times, upTo: time - reach, in: 0...times.count))
        let far = max(near, Self.count(of: times, upTo: time + reach, in: near...times.count))
        let middle = between(at: time, in: near...far)
        // Differences from the middle, so a pointer at rest stays at exactly its position.
        var sum = SIMD2<Double>.zero
        var total = 1.0
        for (index, weight) in Self.weights.enumerated() {
            let offset = reach * Int64(index + 1) / 17
            let before = between(at: time - offset, in: near...far)
            let after = between(at: time + offset, in: near...far)
            sum += ((before - middle) + (after - middle)) * weight
            total += 2 * weight
        }
        let position = middle + sum / total
        return (position.x, position.y)
    }

    private func timeToNearestFixed(_ time: Int64) -> Int64 {
        let next = Self.count(of: fixedTimes, upTo: time, in: 0...fixedTimes.count)
        let before = next > 0 ? time - fixedTimes[next - 1] : 0
        return next < fixedTimes.count ? min(before, fixedTimes[next] - time) : before
    }

    /// Where the pointer was on its way from one recorded position to the next. `range`
    /// holds the number of positions up to `time`, which is at least one.
    ///
    /// A position outside the recorded area only says that the pointer left, not where to:
    /// it can be a far corner. The pointer stays where it was last seen until then.
    private func between(at time: Int64, in range: ClosedRange<Int>) -> SIMD2<Double> {
        let next = Self.count(of: times, upTo: time, in: range)
        let from = positions[next - 1]
        guard next < times.count, Self.isInside(positions[next], width: pixelWidth, height: pixelHeight)
        else { return from }
        let start = max(times[next - 1], times[next] - Self.longestStep)
        guard time > start else { return from }
        return from + (positions[next] - from) * (Double(time - start) / Double(times[next] - start))
    }
}

/// The size of a cursor picture in points, and the point in it that sits on the pointer's
/// position, from the picture's top left.
public struct CursorMetrics: Hashable, Sendable {
    public var width: Double
    public var height: Double
    public var hotSpotX: Double
    public var hotSpotY: Double

    public init(width: Double, height: Double, hotSpotX: Double, hotSpotY: Double) {
        self.width = width
        self.height = height
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
    }
}

/// Where a cursor picture is drawn in an output frame, in pixels from the top left.
/// The values are not whole pixels: the cursor moves smoothly at any output size.
public struct CursorFrame: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
}

extension CompositionPlan {
    /// Where the cursor is drawn in an output frame of the given size at an output time.
    ///
    /// The cursor is part of the recording: it is `cursor.scale` times its recorded size,
    /// it grows and moves with a zoom, and the compositor clips it to the recording's
    /// rectangle. `nil` when there is nothing to draw: the plan has no cursor path, the
    /// time is outside the edited video, the pointer was outside the recorded area, or
    /// the picture would be wholly outside the rectangle.
    public func cursorFrame(atOutput time: MediaTime, width: Int, height: Int, metrics: CursorMetrics) -> CursorFrame? {
        guard let cursorPath, let sourceTime = map.sourceTime(atOutput: time),
            let position = cursorPath.position(at: sourceTime, smoothing: cursorSmoothing),
            metrics.width.isFinite, metrics.height.isFinite, metrics.width > 0, metrics.height > 0,
            metrics.hotSpotX.isFinite, metrics.hotSpotY.isFinite
        else { return nil }
        let rect = layout(width: width, height: height).recordingRect
        let crop = Self.crop(for: camera.view(at: sourceTime))
        // The same mapping the shader uses for the picture, so the two stay together.
        let shownX = (position.x / Double(recordingWidth) - Double(crop.x)) / Double(crop.z)
        let shownY = (position.y / Double(recordingHeight) - Double(crop.y)) / Double(crop.w)
        // Output pixels in a point of the cursor picture.
        let unit = Self.pixelsPerPoint * cursorScale * Double(rect.width) / Double(recordingWidth) / Double(crop.z)
        let frame = CursorFrame(
            x: Double(rect.x) + shownX * Double(rect.width) - metrics.hotSpotX * unit,
            y: Double(rect.y) + shownY * Double(rect.height) - metrics.hotSpotY * unit,
            width: metrics.width * unit, height: metrics.height * unit)
        guard frame.x < Double(rect.x + rect.width), frame.x + frame.width > Double(rect.x),
            frame.y < Double(rect.y + rect.height), frame.y + frame.height > Double(rect.y)
        else { return nil }
        return frame
    }
}

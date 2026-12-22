import ClipCutCore

/// Where the pointer was at each moment of a recording, for drawing the cursor.
///
/// The cursor is drawn at the last position recorded at or before a frame's time, which
/// is where the system had it on screen. Build one per event list, as with a
/// `PointerTrack`, and pass it to every plan made for that recording.
public struct CursorPath: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    /// Recording times in nanoseconds, in order, and the position at each in recording pixels.
    private let times: [Int64]
    private let positions: [SIMD2<Double>]

    /// Positions are read from moves, presses and releases that pass `InputEvent.isValid`.
    public init(events: [InputEvent], recording: Recording) {
        pixelWidth = recording.pixelWidth
        pixelHeight = recording.pixelHeight
        var located = events.compactMap { event -> (time: Int64, position: SIMD2<Double>)? in
            guard event.isValid else { return nil }
            switch event.kind {
            case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y):
                return (event.time.nanoseconds, SIMD2(x, y))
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
    }

    /// The pointer's position at a recording time, in recording pixels from the top left.
    ///
    /// `nil` before the first position, and while the pointer is outside the recorded
    /// area: a recording has one move to just past the edge when the pointer leaves, and
    /// nothing more until it comes back.
    public func position(at time: MediaTime) -> (x: Double, y: Double)? {
        // The number of positions at or before the time.
        var low = 0
        var high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= time.nanoseconds { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let position = positions[low - 1]
        guard position.x >= 0, position.x < Double(pixelWidth), position.y >= 0, position.y < Double(pixelHeight)
        else { return nil }
        return (position.x, position.y)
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
            let position = cursorPath.position(at: sourceTime),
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

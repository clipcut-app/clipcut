import ClipCutCore

/// Turns what the pointer does, as the system reports it, into the events of one recording.
///
/// Positions come in display points on the system's global grid and leave in recording
/// pixels from the top left of the recorded area, to a quarter of a pixel. Scroll amounts
/// stay in points, as the events file has them. Times are
/// recording times read from the clock the frames use when the input arrives, never from
/// the system event, which the app that posted it can set to anything.
///
/// Moves and scrolls are coalesced: at most one of them goes out per `interval`, the
/// newest position or the summed scroll, so a fast mouse does not fill the events file or
/// the samples backlog. A move to where the pointer already is goes nowhere. Presses and
/// releases always go out, after any move or scroll held back before them.
///
/// Input before the first frame is not delivered, but where the pointer was is kept: the
/// first event after the first frame is a move at time zero, so the recording knows where
/// the pointer is from its first frame.
struct PointerTracker: Sendable {
    enum Input: Equatable, Sendable {
        case move(x: Double, y: Double)
        case press(InputEvent.MouseButton, x: Double, y: Double)
        case release(InputEvent.MouseButton, x: Double, y: Double)
        case scroll(dx: Double, dy: Double)
    }

    /// Places a global point on the recorded area.
    struct Mapping: Equatable, Sendable {
        /// The top left of the recorded area, in global points.
        var originX: Double
        var originY: Double
        /// Pixels in a point.
        var scale: Double

        func pixel(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            (Self.quarter((x - originX) * scale), Self.quarter((y - originY) * scale))
        }

        /// A quarter of a pixel is finer than anything a cursor is drawn at, and keeps
        /// numbers in the file short.
        static func quarter(_ value: Double) -> Double { (value * 4).rounded() / 4 }
    }

    /// Changed while recording if the recorded display moves on the global grid.
    var mapping: Mapping
    /// The shortest time between two moves or scrolls delivered.
    let interval: MediaTime

    /// Where the pointer was last seen before the first frame, in recording pixels.
    private var positionBeforeStart: (x: Double, y: Double)?
    private var hasBegun = false
    /// The last position delivered.
    private var position: (x: Double, y: Double)?
    /// When the last move or scroll was delivered.
    private var lastCoalesced: MediaTime?
    /// A move or scroll held back until `interval` has passed.
    private var pending: InputEvent?

    init(mapping: Mapping, interval: MediaTime) {
        self.mapping = mapping
        self.interval = max(interval, .zero)
    }

    /// The events to deliver for `input`, which arrived at recording time `time`. A time
    /// that is `nil` or below zero is before the first frame.
    mutating func take(_ input: Input, at time: MediaTime?) -> [InputEvent] {
        let kind = kind(of: input)
        let point = Self.point(of: kind)
        guard let time, time >= .zero else {
            if let point { positionBeforeStart = point }
            return []
        }
        var out = begin(at: point)
        switch kind {
        case .move(let x, let y):
            if case .scroll = pending?.kind { flush(into: &out) }
            if pending == nil, isAt(x, y) { break }
            hold(InputEvent(time: time, kind: kind), into: &out)
        case .scroll(let dx, let dy):
            if dx == 0, dy == 0 { break }
            if case .move = pending?.kind { flush(into: &out) }
            var event = InputEvent(time: time, kind: kind)
            if case .scroll(let heldX, let heldY) = pending?.kind {
                event.kind = .scroll(dx: heldX + dx, dy: heldY + dy)
            }
            hold(event, into: &out)
        case .press, .release, .cursorShape:
            flush(into: &out)
            deliver(InputEvent(time: time, kind: kind), into: &out)
        }
        return out
    }

    /// Delivers a held move or scroll once `interval` has passed since the last one, and
    /// where the pointer is if nothing has been delivered yet. Called a few times an interval
    /// with the time now and, if known, the pointer's global position.
    mutating func tick(at time: MediaTime?, pointer: (x: Double, y: Double)?) -> [InputEvent] {
        guard let time, time >= .zero else { return [] }
        var out = begin(at: pointer.map { mapping.pixel($0.x, $0.y) })
        if pending != nil, isDue(at: time) { flush(into: &out) }
        return out
    }

    /// Delivers a held move or scroll now, for the end of a recording.
    mutating func flush() -> [InputEvent] {
        var out: [InputEvent] = []
        flush(into: &out)
        return out
    }

    /// Before anything has been delivered, a move at time zero to where the pointer was
    /// before the first frame, or else to `point`.
    private mutating func begin(at point: (x: Double, y: Double)?) -> [InputEvent] {
        guard !hasBegun, let start = positionBeforeStart ?? point else { return [] }
        var out: [InputEvent] = []
        deliver(InputEvent(time: .zero, kind: .move(x: start.x, y: start.y)), into: &out)
        return out
    }

    private mutating func hold(_ event: InputEvent, into out: inout [InputEvent]) {
        if pending == nil, isDue(at: event.time) {
            deliver(event, into: &out)
        } else {
            pending = event
        }
    }

    private mutating func flush(into out: inout [InputEvent]) {
        guard let held = pending else { return }
        pending = nil
        if case .move(let x, let y) = held.kind, isAt(x, y) { return }
        deliver(held, into: &out)
    }

    private mutating func deliver(_ event: InputEvent, into out: inout [InputEvent]) {
        switch event.kind {
        case .move, .scroll: lastCoalesced = event.time
        case .press, .release, .cursorShape: break
        }
        if let point = Self.point(of: event.kind) { position = point }
        hasBegun = true
        out.append(event)
    }

    private func isAt(_ x: Double, _ y: Double) -> Bool {
        position.map { $0.x == x && $0.y == y } ?? false
    }

    /// Times are compared without adding to them, so no time can overflow.
    private func isDue(at time: MediaTime) -> Bool {
        guard let lastCoalesced else { return true }
        let (gap, overflowed) = time.nanoseconds.subtractingReportingOverflow(lastCoalesced.nanoseconds)
        return overflowed ? time > lastCoalesced : gap >= interval.nanoseconds
    }

    private func kind(of input: Input) -> InputEvent.Kind {
        switch input {
        case .move(let x, let y):
            let pixel = mapping.pixel(x, y)
            return .move(x: pixel.x, y: pixel.y)
        case .press(let button, let x, let y):
            let pixel = mapping.pixel(x, y)
            return .press(button, x: pixel.x, y: pixel.y)
        case .release(let button, let x, let y):
            let pixel = mapping.pixel(x, y)
            return .release(button, x: pixel.x, y: pixel.y)
        case .scroll(let dx, let dy):
            return .scroll(dx: dx, dy: dy)
        }
    }

    private static func point(of kind: InputEvent.Kind) -> (x: Double, y: Double)? {
        switch kind {
        case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y): (x, y)
        case .scroll, .cursorShape: nil
        }
    }
}

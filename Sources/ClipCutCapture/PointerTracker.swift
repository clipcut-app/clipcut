import ClipCutCore

/// Turns what the pointer does, as the system reports it, into the events of one recording.
///
/// Positions come in display points on the system's global grid and leave in recording
/// pixels from the top left of the recorded area, to a quarter of a pixel. Scroll amounts
/// stay in points, as the events file has them. Times are
/// recording times on the clock the frames use. The time a system event carries is set by
/// the app that posted it, so `PointerListener` checks it against that clock first.
///
/// Moves and scrolls are coalesced: at most one move and one scroll go out per `interval`,
/// the newest position and the summed scroll, so a fast mouse does not fill the events
/// file or the samples backlog. A move to where the pointer already is goes nowhere.
/// Presses and releases always go out, after any move or scroll held back before them.
/// Events go out in time order: one held back goes out at no earlier a time than the
/// last one sent.
///
/// Input before the first frame is not delivered, but where the pointer was is kept: the
/// first event after the first frame is a move at time zero, so the recording knows where
/// the pointer is from its first frame.
///
/// Only the recorded area is recorded. When the pointer leaves it, one move goes out to
/// just past the edge it left by, so the cursor can be hidden, and nothing more until it
/// comes back: no moves, scrolls or presses. Leaving and coming back are moves like any
/// other, so they are coalesced too, and coming back puts a move before any press or
/// scroll. A button pressed inside the area is still released, at the edge.
struct PointerTracker: Sendable {
    enum Input: Equatable, Sendable {
        case move(x: Double, y: Double)
        case press(InputEvent.MouseButton, x: Double, y: Double)
        case release(InputEvent.MouseButton, x: Double, y: Double)
        /// A scroll, and where the pointer was when it came.
        case scroll(dx: Double, dy: Double, x: Double, y: Double)
    }

    /// Places a global point on the recorded area.
    struct Mapping: Equatable, Sendable {
        /// The top left of the recorded area, in global points.
        var originX: Double
        var originY: Double
        /// Pixels in a point.
        var scale: Double
        /// The size of the recorded area, in pixels.
        var width: Double
        var height: Double
        /// The part of it from its top left that shows what is recorded, in pixels, when
        /// that is less than all of it: a window made smaller leaves an empty band, and a
        /// window not on screen shows nothing (zero by zero). `nil` for all of it.
        var visible: (width: Double, height: Double)?

        func pixel(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            (Self.quarter((x - originX) * scale), Self.quarter((y - originY) * scale))
        }

        /// A quarter of a pixel is finer than anything a cursor is drawn at, and keeps
        /// numbers in the file short.
        static func quarter(_ value: Double) -> Double { (value * 4).rounded() / 4 }

        func contains(_ point: (x: Double, y: Double)) -> Bool {
            let shown = visible ?? (width, height)
            return point.x >= 0 && point.x < min(shown.width, width) && point.y >= 0
                && point.y < min(shown.height, height)
        }

        /// A point outside the area moved to one pixel past the edge, so where else the
        /// pointer goes is not kept. Past the visible part it goes to the area's own edge,
        /// so a cursor is never drawn in an empty band.
        func edge(_ point: (x: Double, y: Double)) -> (x: Double, y: Double) {
            let shown = visible ?? (width, height)
            func clamp(_ value: Double, _ shown: Double, _ whole: Double) -> Double {
                value < 0 ? -1 : value >= min(shown, whole) ? whole : value
            }
            return (clamp(point.x, shown.width, width), clamp(point.y, shown.height, height))
        }

        static func == (lhs: Mapping, rhs: Mapping) -> Bool {
            lhs.originX == rhs.originX && lhs.originY == rhs.originY && lhs.scale == rhs.scale
                && lhs.width == rhs.width && lhs.height == rhs.height
                && lhs.visible?.width == rhs.visible?.width && lhs.visible?.height == rhs.visible?.height
        }
    }

    /// Changed while recording if the recorded display or window moves, or the window
    /// changes size.
    var mapping: Mapping
    /// The shortest time between two moves or scrolls delivered.
    let interval: MediaTime

    /// Where the pointer was last seen before the first frame, in recording pixels.
    private var positionBeforeStart: (x: Double, y: Double)?
    private var hasBegun = false
    /// The last position delivered.
    private var position: (x: Double, y: Double)?
    /// When the last move and the last scroll were delivered.
    private var lastMove: MediaTime?
    private var lastScroll: MediaTime?
    /// The time of the last event delivered.
    private var lastDelivered: MediaTime?
    /// A move and a scroll held back until `interval` has passed since the last of each.
    private var heldMove: InputEvent?
    private var heldScroll: InputEvent?
    /// Whether the last position delivered is outside the recorded area.
    private var isOutside = false
    /// Buttons whose press was delivered and whose release was not.
    private var pressed: Set<InputEvent.MouseButton> = []

    init(mapping: Mapping, interval: MediaTime) {
        self.mapping = mapping
        self.interval = max(interval, .zero)
    }

    /// The events to deliver for `input`, which arrived at recording time `time`. A time
    /// that is `nil` or below zero is before the first frame.
    mutating func take(_ input: Input, at time: MediaTime?) -> [InputEvent] {
        let point = point(of: input)
        let isInside = mapping.contains(point)
        let kept = isInside ? point : mapping.edge(point)
        guard let time, time >= .zero else {
            positionBeforeStart = kept
            return []
        }
        var out = begin(at: kept)
        // Judged by where the recording will have the pointer once the held move is out,
        // so input inside right after leaving, with the way out still held, counts too.
        let isComingBack = isInside && endsOutside
        switch input {
        case .move:
            if !isInside, isOutside {
                // Once out, nothing more until the pointer comes back. A way back that
                // has not gone out yet is dropped, with any scroll held behind it.
                heldMove = nil
                heldScroll = nil
                break
            }
            // Still where it was last seen: a move held back keeps the time it was made at.
            if case .move(let x, let y) = heldMove?.kind {
                if (x, y) == kept { break }
            } else if isAt(kept) {
                break
            }
            let event = InputEvent(time: time, kind: .move(x: kept.x, y: kept.y))
            if heldMove == nil, isDue(since: lastMove, at: time) {
                deliver(event, into: &out)
            } else {
                heldMove = event
            }
        case .scroll(var dx, var dy, _, _):
            guard isInside else { break }
            // Back inside: where the pointer is goes out before the scroll.
            if isComingBack { heldMove = InputEvent(time: time, kind: .move(x: point.x, y: point.y)) }
            if case .scroll(let heldX, let heldY) = heldScroll?.kind {
                dx += heldX
                dy += heldY
            }
            if dx == 0, dy == 0 {
                // A scroll that undoes the held one leaves nothing to send.
                heldScroll = nil
                break
            }
            let event = InputEvent(time: time, kind: .scroll(dx: dx, dy: dy))
            if heldScroll == nil, !(isOutside && heldMove != nil), isDue(since: lastScroll, at: time) {
                deliver(event, into: &out)
            } else {
                heldScroll = event
            }
        case .press(let button, _, _):
            guard isInside else { break }
            if isComingBack { heldMove = InputEvent(time: time, kind: .move(x: point.x, y: point.y)) }
            flush(move: true, scroll: true, into: &out)
            deliver(InputEvent(time: time, kind: .press(button, x: point.x, y: point.y)), into: &out)
        case .release(let button, _, _):
            if isInside {
                if isComingBack { heldMove = InputEvent(time: time, kind: .move(x: point.x, y: point.y)) }
                flush(move: true, scroll: true, into: &out)
                deliver(InputEvent(time: time, kind: .release(button, x: point.x, y: point.y)), into: &out)
            } else if pressed.contains(button) {
                // A button pressed inside is released where the pointer left.
                flush(move: true, scroll: true, into: &out)
                if !isOutside { deliver(InputEvent(time: time, kind: .move(x: kept.x, y: kept.y)), into: &out) }
                let at = position ?? kept
                deliver(InputEvent(time: time, kind: .release(button, x: at.x, y: at.y)), into: &out)
            }
        }
        return out
    }

    /// Delivers a held move or scroll once `interval` has passed since the last of its
    /// kind. Called a few times an interval with the time now and, if known, the pointer's
    /// global position, which counts as a move if it is not where the pointer was last seen.
    mutating func tick(at time: MediaTime?, pointer: (x: Double, y: Double)?) -> [InputEvent] {
        guard let time, time >= .zero else { return [] }
        var out = pointer.map { take(.move(x: $0.x, y: $0.y), at: time) } ?? begin(at: nil)
        let moveIsDue = heldMove != nil && isDue(since: lastMove, at: time)
        // Back inside, the scroll waits for the move to where the pointer came back.
        let scrollWaits = isOutside && heldMove != nil && !moveIsDue
        flush(
            move: moveIsDue, scroll: heldScroll != nil && !scrollWaits && isDue(since: lastScroll, at: time),
            into: &out)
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

    /// Delivers the held move, the held scroll or both, the earlier first.
    private mutating func flush(move: Bool, scroll: Bool, into out: inout [InputEvent]) {
        var held: [InputEvent] = []
        if move, let heldMove {
            self.heldMove = nil
            if case .move(let x, let y) = heldMove.kind, !isAt((x, y)) { held.append(heldMove) }
        }
        if scroll, let heldScroll {
            self.heldScroll = nil
            held.append(heldScroll)
        }
        if held.count == 2, case .move(let x, let y) = held[0].kind, !isOutside {
            // The scroll happened inside, so it goes after a move back inside and before
            // a move out. Otherwise the earlier goes first.
            if !mapping.contains((x, y)) || held[1].time < held[0].time { held.swapAt(0, 1) }
        }
        for event in held { deliver(event, into: &out) }
    }

    /// Delivers `event`, at the time of the last event delivered if it is earlier: an event
    /// held back can be older than one sent since, and the events file keeps time order.
    private mutating func deliver(_ event: InputEvent, into out: inout [InputEvent]) {
        var event = event
        if case .move(let x, let y) = event.kind, !mapping.contains((x, y)), !isOutside, let heldScroll {
            // A scroll held from inside goes before the way out.
            self.heldScroll = nil
            deliver(heldScroll, into: &out)
        }
        if let lastDelivered, event.time < lastDelivered { event.time = lastDelivered }
        switch event.kind {
        case .move(let x, let y):
            lastMove = event.time
            position = (x, y)
            isOutside = !mapping.contains((x, y))
        case .press(let button, let x, let y):
            position = (x, y)
            pressed.insert(button)
        case .release(let button, let x, let y):
            position = (x, y)
            pressed.remove(button)
        case .scroll:
            lastScroll = event.time
        case .cursorShape:
            break
        }
        hasBegun = true
        lastDelivered = event.time
        out.append(event)
    }

    /// Whether the recording has the pointer outside once the held move, if any, is out.
    private var endsOutside: Bool {
        if case .move(let x, let y) = heldMove?.kind { return !mapping.contains((x, y)) }
        return isOutside
    }

    private func isAt(_ point: (x: Double, y: Double)) -> Bool {
        position.map { $0.x == point.x && $0.y == point.y } ?? false
    }

    /// Times are compared without adding to them, so no time can overflow.
    private func isDue(since last: MediaTime?, at time: MediaTime) -> Bool {
        guard let last else { return true }
        let (gap, overflowed) = time.nanoseconds.subtractingReportingOverflow(last.nanoseconds)
        return overflowed ? time > last : gap >= interval.nanoseconds
    }

    /// Where the input happened, in recording pixels.
    private func point(of input: Input) -> (x: Double, y: Double) {
        switch input {
        case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y), .scroll(_, _, let x, let y):
            mapping.pixel(x, y)
        }
    }
}

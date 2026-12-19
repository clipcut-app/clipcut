import ClipCutCore

/// Fits the pointer events a source takes from the system to what an events file can hold,
/// as they arrive. `InputEventLog.encode` refuses a whole file for one event it cannot
/// store, so nothing a source delivers may fail `InputEvent.isValid`.
///
/// - A scroll amount past `±InputEvent.maxMagnitude` is clamped to it.
/// - An event is left out if its position is not a number or is out of range, if its
///   cursor name is not a valid ID, or if its time is before the first frame or after
///   `ProjectLimits.maxDuration`.
/// - An event timed before the one ahead of it takes that event's time, so times never decrease.
/// - Once `moveLimit` events are in, moves and scrolls are left out, so the presses,
///   releases and cursor changes of the rest of the recording still fit. At `limit`,
///   every event is left out.
///
/// Only the number of events left out is kept; nothing about them is.
struct PointerEventGate: Sendable {
    let limit: Int
    let moveLimit: Int
    private(set) var admitted = 0
    private(set) var leftOut = 0
    private var lastTime = MediaTime.zero

    /// `reserve` is the room kept for presses, releases and cursor changes once moves stop.
    init(limit: Int = InputEventLog.maxEvents, reserve: Int = InputEventLog.maxEvents / 20) {
        self.limit = limit
        self.moveLimit = limit - reserve
    }

    /// Returns the event as it may be delivered, or `nil` if it is left out.
    mutating func admit(_ event: InputEvent) -> InputEvent? {
        guard let fitted = fit(event) else {
            leftOut += 1
            return nil
        }
        admitted += 1
        lastTime = fitted.time
        return fitted
    }

    private func fit(_ event: InputEvent) -> InputEvent? {
        var event = event
        guard event.time >= .zero, event.time <= ProjectLimits.maxDuration else { return nil }
        event.time = max(event.time, lastTime)
        switch event.kind {
        case .move:
            guard admitted < moveLimit else { return nil }
        case .scroll(let dx, let dy):
            guard admitted < moveLimit, !dx.isNaN, !dy.isNaN else { return nil }
            let most = InputEvent.maxMagnitude
            event.kind = .scroll(dx: min(max(dx, -most), most), dy: min(max(dy, -most), most))
        case .press, .release, .cursorShape:
            guard admitted < limit else { return nil }
        }
        return event.isValid ? event : nil
    }
}

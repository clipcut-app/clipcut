import ClipCutCore

/// Fits the pointer events a source takes from the system to what an events file can hold,
/// as they arrive. `InputEventLog.encode` refuses a whole file for one event it cannot
/// store, or for one event or byte too many, so nothing a source delivers may fail
/// `InputEvent.isValid` and all of it together must fit.
///
/// - A scroll amount past `±InputEvent.maxMagnitude` is clamped to it.
/// - An event is left out if its position is not a number or is out of range, if its
///   cursor name is not a valid ID, or if its time is before the first frame or after
///   `ProjectLimits.maxDuration`.
/// - An event timed before the one ahead of it takes that event's time, so times never
///   decrease. The gate has no clock: an event timed ahead of the present holds later ones
///   to its time, so a source checks event times against its clock before offering them.
/// - Once the events let through fill `moveShare` of a file, by count or by size, moves and
///   scrolls are left out, so the presses, releases and cursor changes of the rest of the
///   recording still fit. When the file is full, every event is left out.
///
/// Only the number of events left out is kept; nothing about them is.
struct PointerEventGate: Sendable {
    /// The part of an events file that moves and scrolls may fill.
    static let moveShare = 0.95
    /// Room for the header line and the last line break of an events file.
    static let fileOverhead = 64

    let maxEvents: Int
    let maxSize: Int
    private(set) var admitted = 0
    /// At least the size of the events file the admitted events make.
    private(set) var size = PointerEventGate.fileOverhead
    private(set) var leftOut = 0
    private var lastTime = MediaTime.zero

    /// Limits above an events file's own are lowered to them.
    init(maxEvents: Int = InputEventLog.maxEvents, maxSize: Int = InputEventLog.maxSize) {
        self.maxEvents = min(maxEvents, InputEventLog.maxEvents)
        self.maxSize = min(maxSize, InputEventLog.maxSize)
    }

    /// Returns the event as it may be delivered, or `nil` if it is left out.
    mutating func admit(_ event: InputEvent) -> InputEvent? {
        guard let (fitted, lineSize) = fit(event) else {
            leftOut += 1
            return nil
        }
        admitted += 1
        size += lineSize
        lastTime = fitted.time
        return fitted
    }

    /// The event as it may be delivered, with the size counted for its line.
    private func fit(_ event: InputEvent) -> (InputEvent, lineSize: Int)? {
        var event = event
        guard event.time >= .zero, event.time <= ProjectLimits.maxDuration else { return nil }
        event.time = max(event.time, lastTime)
        var share = 1.0
        switch event.kind {
        case .move:
            share = Self.moveShare
        case .scroll(let dx, let dy):
            guard !dx.isNaN, !dy.isNaN else { return nil }
            let most = InputEvent.maxMagnitude
            event.kind = .scroll(dx: min(max(dx, -most), most), dy: min(max(dy, -most), most))
            share = Self.moveShare
        case .press, .release, .cursorShape:
            break
        }
        guard event.isValid, Double(admitted) < Double(maxEvents) * share else { return nil }
        let lineSize = Self.lineSize(of: event)
        guard Double(size + lineSize) < Double(maxSize) * share else { return nil }
        return (event, lineSize)
    }

    /// An upper limit on the bytes the event's line takes in an events file: the longest
    /// fixed text of its kind, a time of up to 14 digits, and each number as Swift prints
    /// it, which is never shorter than the file's form of it.
    static func lineSize(of event: InputEvent) -> Int {
        func digits(_ value: Double) -> Int { value.description.utf8.count }
        return switch event.kind {
        case .move(let x, let y): 45 + digits(x) + digits(y)
        case .press(_, let x, let y), .release(_, let x, let y): 65 + digits(x) + digits(y)
        case .scroll(let dx, let dy): 49 + digits(dx) + digits(dy)
        case .cursorShape(let name): 48 + name.utf8.count
        }
    }
}

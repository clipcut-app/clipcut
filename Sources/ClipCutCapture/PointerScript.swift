import ClipCutCore

/// Builds pointer events for synthetic captures.
public enum PointerScript {
    /// Moves in a straight line, with one event at `start`, one at `start + duration`,
    /// and evenly spaced events between.
    ///
    /// Returns no events if `duration` is negative, `eventsPerSecond` is below 1, `start + duration`
    /// does not fit in a `MediaTime`, or the line needs more events than an events log may hold.
    public static func line(
        from: (x: Double, y: Double), to: (x: Double, y: Double), start: MediaTime, duration: MediaTime,
        eventsPerSecond: Int
    ) -> [InputEvent] {
        guard duration >= .zero, eventsPerSecond >= 1,
            !start.nanoseconds.addingReportingOverflow(duration.nanoseconds).overflow
        else { return [] }
        let wanted = (duration.seconds * Double(eventsPerSecond)).rounded()
        guard wanted < Double(InputEventLog.maxEvents) else { return [] }
        let steps = max(1, Int(wanted))
        return (0...steps).map { step in
            let progress = Double(step) / Double(steps)
            let offset = duration.nanoseconds / Int64(steps) * Int64(step)
            let time = step == steps ? start + duration : start + MediaTime(nanoseconds: offset)
            return InputEvent(
                time: time,
                kind: .move(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress))
        }
    }

    /// Presses and releases a button in place.
    ///
    /// Returns no events if `hold` is negative or `time + hold` does not fit in a `MediaTime`.
    public static func click(
        at point: (x: Double, y: Double), time: MediaTime, hold: MediaTime, button: InputEvent.MouseButton = .left
    ) -> [InputEvent] {
        guard hold >= .zero, !time.nanoseconds.addingReportingOverflow(hold.nanoseconds).overflow else { return [] }
        return [
            InputEvent(time: time, kind: .press(button, x: point.x, y: point.y)),
            InputEvent(time: time + hold, kind: .release(button, x: point.x, y: point.y)),
        ]
    }
}

import ClipCutCore

/// Builds pointer events for synthetic captures.
public enum PointerScript {
    /// Moves in a straight line, with one event at `start`, one at `start + duration`,
    /// and evenly spaced events between.
    public static func line(
        from: (x: Double, y: Double), to: (x: Double, y: Double), start: MediaTime, duration: MediaTime,
        eventsPerSecond: Int
    ) -> [InputEvent] {
        let steps = max(1, Int((duration.seconds * Double(eventsPerSecond)).rounded()))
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
    public static func click(
        at point: (x: Double, y: Double), time: MediaTime, hold: MediaTime, button: InputEvent.MouseButton = .left
    ) -> [InputEvent] {
        [
            InputEvent(time: time, kind: .press(button, x: point.x, y: point.y)),
            InputEvent(time: time + hold, kind: .release(button, x: point.x, y: point.y)),
        ]
    }
}

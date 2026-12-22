import ClipCutCore

/// Puts together the two ways a recording follows the pointer, and hands the result to its
/// `PointerTracker`.
///
/// The pointer's position and which buttons are down are read a few times a frame. Presses,
/// releases and scrolls are also heard from the system as they happen, which catches a click
/// shorter than the time between two reads. Heard input can come late, or never: the system
/// hands it to the main thread, and not at all while a menu or a drag of ClipCut's own
/// follows the pointer. So a button that reads as down with no press heard is pressed there
/// and then, and its press is left out if it is heard later. Releases work the same way.
struct PointerFeed: Sendable {
    /// What was heard, and the recording time it happened at, `nil` before the first frame.
    struct Heard: Sendable {
        var input: PointerTracker.Input
        var time: MediaTime?
        /// How much later than it happened `time` may be: a little when it is the time the
        /// system gave, much more when only the time it was heard at is known.
        var slack = PointerFeed.clockSlack
    }

    /// A press or release that was read before it was heard.
    private struct Early {
        var button: InputEvent.MouseButton
        var isPress: Bool
        var time: MediaTime
    }

    /// Where the recorded picture was taken to be, up to the last call that placed input there.
    private struct Place {
        var mapping: PointerTracker.Mapping
        var lastSeen: MediaTime
    }

    /// Room for the system's time of an event and the time of a read to disagree.
    static let clockSlack = MediaTime.milliseconds(2)
    /// How long after it was read a press or release with no time of its own may be heard.
    static let untimedSlack = MediaTime.milliseconds(1_000)

    /// The most presses and releases kept that were read and not yet heard.
    static let mostEarly = 64

    /// The most places kept. A window's place is read at most ten times a second, so while one
    /// moves this is longer than heard input can be late.
    static let mostPlaces = 128

    /// Its mapping is where the recorded picture is now.
    var tracker: PointerTracker
    private var down: Set<InputEvent.MouseButton> = []
    private var early: [Early] = []
    /// Oldest first, the current one last.
    private var places: [Place] = []

    init(tracker: PointerTracker) {
        self.tracker = tracker
    }

    /// The events to deliver at recording time `time`: for what was heard since the last
    /// call, oldest first, then for the pointer's global position and the buttons that are
    /// down, both read after `heard` was collected.
    mutating func tick(
        heard: [Heard], pointer: (x: Double, y: Double)?, buttons: Set<InputEvent.MouseButton>, at time: MediaTime?
    ) -> [InputEvent] {
        var out: [InputEvent] = []
        var justHeard: Set<InputEvent.MouseButton> = []
        let current = tracker.mapping
        for item in heard {
            tracker.mapping = place(at: item.time) ?? current
            // Before the first frame only the position counts. A button still down at the
            // first frame reads as down then.
            if let time = item.time, time >= .zero {
                switch item.input {
                case .press(let button, _, _):
                    guard isNews(button, isPress: true, at: time, slack: item.slack) else { continue }
                    justHeard.insert(button)
                case .release(let button, _, _):
                    guard isNews(button, isPress: false, at: time, slack: item.slack) else { continue }
                    justHeard.insert(button)
                case .move, .scroll:
                    break
                }
            }
            out += tracker.take(item.input, at: item.time)
        }
        tracker.mapping = current
        remember(current, at: time)
        out += tracker.tick(at: time, pointer: pointer)
        guard let pointer else { return out }
        guard let time, time >= .zero else {
            // The recording starts with the pointer where it was last seen, read or heard.
            return out + tracker.take(.move(x: pointer.x, y: pointer.y), at: nil)
        }
        // A button heard just now is read at the next call: it may have changed again since,
        // and that change is about to be heard with its own time.
        for button in [InputEvent.MouseButton.left, .right, .other] where !justHeard.contains(button) {
            let isPress = buttons.contains(button)
            guard isPress != down.contains(button) else { continue }
            set(button, isPress: isPress)
            if early.count == Self.mostEarly { early.removeFirst() }
            early.append(Early(button: button, isPress: isPress, time: time))
            out += tracker.take(
                isPress ? .press(button, x: pointer.x, y: pointer.y) : .release(button, x: pointer.x, y: pointer.y),
                at: time)
        }
        return out
    }

    /// Where input heard on time at `time` was placed, or the oldest place kept if that is
    /// later. `nil` for a time since the last call: the picture is where it is now.
    ///
    /// Not the first reading after `time`: a click often moves, closes or minimises the
    /// window it is on, and was made before that.
    private func place(at time: MediaTime?) -> PointerTracker.Mapping? {
        guard let time else { return nil }
        return places.first { $0.lastSeen >= time }?.mapping
    }

    private mutating func remember(_ mapping: PointerTracker.Mapping, at time: MediaTime?) {
        guard let time else { return }
        if let last = places.indices.last, places[last].mapping == mapping {
            places[last].lastSeen = time
        } else {
            if places.count == Self.mostPlaces { places.removeFirst() }
            places.append(Place(mapping: mapping, lastSeen: time))
        }
    }

    /// Whether a press or release that was heard has not been read already.
    private mutating func isNews(
        _ button: InputEvent.MouseButton, isPress: Bool, at time: MediaTime, slack: MediaTime
    ) -> Bool {
        // Input is heard in the order it happened. One read well before this happened would
        // have been heard by now, so it never will be, and must not stand for this one.
        early.removeAll { time.nanoseconds &- $0.time.nanoseconds > slack.nanoseconds }
        if let index = early.firstIndex(where: { $0.button == button && $0.isPress == isPress }) {
            early.remove(at: index)
            return false
        }
        guard down.contains(button) != isPress else { return false }
        set(button, isPress: isPress)
        return true
    }

    private mutating func set(_ button: InputEvent.MouseButton, isPress: Bool) {
        if isPress { down.insert(button) } else { down.remove(button) }
    }
}

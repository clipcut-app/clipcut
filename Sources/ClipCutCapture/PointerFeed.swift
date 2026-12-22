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
///
/// The system also counts how often each button is pressed. A press that is counted, and is
/// neither read nor heard by the next read, was a click between two reads that is heard late
/// or never. It is recorded where the pointer was when it was counted, and left out if it is
/// heard later.
struct PointerFeed: Sendable {
    /// What was heard, and the recording time it happened at, `nil` before the first frame.
    struct Heard: Sendable {
        var input: PointerTracker.Input
        var time: MediaTime?
        /// How much later than it happened `time` may be: a little when it is the time the
        /// system gave, much more when only the time it was heard at is known.
        var slack = PointerFeed.clockSlack
    }

    /// A value for each button.
    struct PerButton<Value: Sendable>: Sendable {
        var left: Value
        var right: Value
        var other: Value

        init(_ value: Value) { (left, right, other) = (value, value, value) }

        subscript(button: InputEvent.MouseButton) -> Value {
            get {
                switch button {
                case .left: left
                case .right: right
                case .other: other
                }
            }
            set {
                switch button {
                case .left: left = newValue
                case .right: right = newValue
                case .other: other = newValue
                }
            }
        }
    }

    /// Counted presses of one button against those that were read or heard.
    private struct Tally {
        /// Counted at the last read, and neither read nor heard by then.
        var missed = 0
        /// Read or heard at the last read, and not counted by then.
        var uncounted = 0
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

    /// A count that rises by more than this between two reads says nothing about clicks.
    static let mostMissed: UInt32 = 8
    private static let allButtons: [InputEvent.MouseButton] = [.left, .right, .other]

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
    private var tallies = PerButton(Tally())
    /// The counts, the time and the pointer's global position at the last read.
    private var lastRead: (counts: PerButton<UInt32>, time: MediaTime, x: Double, y: Double)?

    init(tracker: PointerTracker) {
        self.tracker = tracker
    }

    /// The events to deliver at recording time `time`: for what was heard since the last
    /// call, oldest first, then for the pointer's global position and the buttons that are
    /// down, both read after `heard` was collected. `counts` is how often each button has been
    /// pressed, read in between: a press that is counted is then heard, down or over.
    mutating func tick(
        heard: [Heard], counts: PerButton<UInt32>? = nil, pointer: (x: Double, y: Double)?,
        buttons: Set<InputEvent.MouseButton>, at time: MediaTime?
    ) -> [InputEvent] {
        var out: [InputEvent] = []
        /// Presses not known before this call.
        var news = PerButton(0)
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
                    news[button] += 1
                case .release(let button, _, _):
                    guard isNews(button, isPress: false, at: time, slack: item.slack) else { continue }
                    justHeard.insert(button)
                case .move, .scroll:
                    break
                }
            }
            out += tracker.take(item.input, at: item.time)
        }
        for button in Self.allButtons where pointer != nil {
            let isRead = buttons.contains(button) && !down.contains(button) && !justHeard.contains(button)
            out += settle(button, news: news[button], isReadAsPressed: isRead, counts: counts)
        }
        tracker.mapping = current
        remember(current, at: time)
        out += tracker.tick(at: time, pointer: pointer)
        guard let pointer else { return out }
        guard let time, time >= .zero else {
            lastRead = nil
            // The recording starts with the pointer where it was last seen, read or heard.
            return out + tracker.take(.move(x: pointer.x, y: pointer.y), at: nil)
        }
        // A button heard just now is read at the next call: it may have changed again since,
        // and that change is about to be heard with its own time.
        for button in Self.allButtons where !justHeard.contains(button) {
            let isPress = buttons.contains(button)
            guard isPress != down.contains(button) else { continue }
            out += change(button, isPress: isPress, x: pointer.x, y: pointer.y, at: time)
        }
        lastRead = counts.map { ($0, time, pointer.x, pointer.y) }
        return out
    }

    /// Sets a button's counted presses against those known, `news` heard just now and one more
    /// if it `isReadAsPressed`. The events of clicks that were counted at the last read and are
    /// still not known.
    ///
    /// A click waits one read, because the system may count it a moment before the button reads
    /// as down or it is heard. A press known before it is counted is waited for as long.
    private mutating func settle(
        _ button: InputEvent.MouseButton, news: Int, isReadAsPressed: Bool, counts: PerButton<UInt32>?
    ) -> [InputEvent] {
        guard let counts, let lastRead else {
            tallies[button] = Tally()
            return []
        }
        let risen = counts[button] &- lastRead.counts[button]
        let counted = risen <= Self.mostMissed ? Int(risen) : 0
        let last = tallies[button]
        let clicks = max(last.missed - news - (isReadAsPressed && counted == 0 ? 1 : 0), 0)
        let open = last.missed - clicks + counted - news - (isReadAsPressed ? 1 : 0)
        tallies[button] = Tally(missed: max(open - last.uncounted, 0), uncounted: max(-open, 0))

        var out: [InputEvent] = []
        tracker.mapping = place(at: lastRead.time) ?? tracker.mapping
        for _ in 0..<clicks {
            // Down since before: it was let go and pressed again.
            let halves = down.contains(button) ? [false, true] : [true, false]
            for isPress in halves {
                out += change(button, isPress: isPress, x: lastRead.x, y: lastRead.y, at: lastRead.time)
            }
        }
        return out
    }

    /// Presses or releases a button that was read or counted, and may still be heard.
    private mutating func change(
        _ button: InputEvent.MouseButton, isPress: Bool, x: Double, y: Double, at time: MediaTime
    ) -> [InputEvent] {
        set(button, isPress: isPress)
        if early.count == Self.mostEarly { early.removeFirst() }
        early.append(Early(button: button, isPress: isPress, time: time))
        return tracker.take(isPress ? .press(button, x: x, y: y) : .release(button, x: x, y: y), at: time)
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

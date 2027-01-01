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
/// neither read nor heard within `longestWait`, was a click between two reads that is heard
/// late or never. It is recorded where the pointer was when it was counted, and left out if it
/// is heard later. The pointer's moves wait with it, so the cursor never goes back to a click.
///
/// A busy system can count a press, and hand it over, well after the time the press carries. So
/// a press stands for a count that rises up to `latestCount` after it, in whichever order the
/// two come.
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

    /// When something happened: between two reads, or at a time that was heard.
    private struct Span {
        var start: MediaTime
        var end: MediaTime

        /// The time between them, 0 if they overlap.
        func distance(to other: Span) -> MediaTime { max(start - other.end, other.start - end, .zero) }
    }

    /// A press that was counted, and neither read nor heard yet.
    private struct Missed {
        /// Ends at the read it was counted at.
        var span: Span
        /// The pointer's global position at the read before, and at that one.
        var before: (x: Double, y: Double)
        var after: (x: Double, y: Double)
    }

    /// A press or release that was recorded before it was heard.
    private struct Early {
        var button: InputEvent.MouseButton
        var isPress: Bool
        var span: Span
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

    /// How long a press that was counted may take to be heard, which gives its exact place and
    /// time, before it is recorded without. Longer than the main thread takes to hand one over
    /// if it is not busy.
    static let longestWait = MediaTime.milliseconds(25)
    /// Room for the count to tell of a press before the buttons and the monitors do.
    static let countSlack = MediaTime.milliseconds(5)
    /// How long after a press the count may still rise for it. About 20 ms was seen on a busy
    /// Mac. This leaves room for more, and is short enough that a press that is never counted,
    /// as one an app posts to itself, seldom stands for the count of a later click.
    static let latestCount = MediaTime.milliseconds(250)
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
    private var missed = PerButton<[Missed]>([])
    /// When presses were counted that were given up, and are not recorded unless they are heard.
    private var givenUp = PerButton<[Span]>([])
    /// When presses were made that were read or heard, and are not counted yet.
    private var uncounted = PerButton<[Span]>([])
    /// When the presses were first counted. The ones made before are in that count already.
    private var firstCount: MediaTime?
    private var lastCount: (counts: PerButton<UInt32>, time: MediaTime, pointer: (x: Double, y: Double))?
    private var lastRead = MediaTime.zero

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
        let now = time
        var out: [InputEvent] = []
        var justHeard: Set<InputEvent.MouseButton> = []
        let current = tracker.mapping
        for item in heard {
            tracker.mapping = place(at: item.time) ?? current
            // Input is heard in order, so a click missed before this one will not be heard, and
            // is recorded first.
            //
            // Before the first frame only the position counts. A button still down at the
            // first frame reads as down then.
            if let time = item.time, time >= .zero {
                switch item.input {
                case .press(let button, _, _):
                    guard !wasEarly(button, isPress: true, at: time, slack: item.slack) else { continue }
                    let span = Span(start: time - item.slack, end: time)
                    match(pressOf: button, in: span)
                    out += settle(Self.allButtons, at: now ?? time) { $0.span.end < span.start }
                    guard set(button, isPress: true) else { continue }
                    justHeard.insert(button)
                case .release(let button, _, _):
                    guard !wasEarly(button, isPress: false, at: time, slack: item.slack) else { continue }
                    out += settle(Self.allButtons, at: now ?? time) { $0.span.end < time - item.slack }
                    guard set(button, isPress: false) else { continue }
                    justHeard.insert(button)
                case .move, .scroll:
                    out += settle(Self.allButtons, at: now ?? time) { $0.span.end < time - item.slack }
                }
            }
            out += tracker.take(item.input, at: item.time)
        }
        if let counts, let pointer, let time, time >= .zero {
            compare(counts, pointer: pointer, at: time)
            out += settle(Self.allButtons.filter { !justHeard.contains($0) }, at: time) {
                time - $0.span.end >= Self.longestWait
            }
        }
        tracker.mapping = current
        remember(current, at: time)
        let isWaiting = Self.allButtons.contains { !missed[$0].isEmpty }
        out += tracker.tick(at: time, pointer: isWaiting ? nil : pointer)
        guard let pointer else { return out }
        guard let time, time >= .zero else {
            // The recording starts with the pointer where it was last seen, read or heard.
            return out + tracker.take(.move(x: pointer.x, y: pointer.y), at: nil)
        }
        // A button heard just now is read at the next call: it may have changed again since,
        // and that change is about to be heard with its own time.
        for button in Self.allButtons where !justHeard.contains(button) {
            let isPress = buttons.contains(button)
            guard isPress != down.contains(button) else { continue }
            let span = Span(start: lastRead, end: time)
            if isPress {
                match(pressOf: button, in: span)
                // Any other was over before this one, and would come after it if waited for.
                out += settle([button], at: time) { _ in true }
            }
            // So would another button's, if it was counted at an earlier read.
            out += settle(Self.allButtons, at: time) { $0.span.end < time }
            set(button, isPress: isPress)
            early(button, isPress: isPress, in: span)
            out += tracker.take(
                isPress ? .press(button, x: pointer.x, y: pointer.y) : .release(button, x: pointer.x, y: pointer.y),
                at: time)
        }
        lastRead = time
        return out
    }

    /// Sets the presses counted since the last read against those already read or heard. The
    /// others are waited for.
    private mutating func compare(_ counts: PerButton<UInt32>, pointer: (x: Double, y: Double), at time: MediaTime) {
        defer { lastCount = (counts, time, pointer) }
        guard let last = lastCount, let firstCount else {
            firstCount = time
            return
        }
        for button in Self.allButtons {
            let risen = counts[button] &- last.counts[button]
            if risen > Self.mostMissed { uncounted[button] = [] }
            for _ in 0..<(risen <= Self.mostMissed ? risen : 0) {
                if uncounted[button].isEmpty {
                    missed[button].append(
                        Missed(span: Span(start: last.time, end: time), before: last.pointer, after: pointer))
                } else {
                    uncounted[button].removeFirst()
                }
            }
            // Measured to the last read, so one long read doesn't use up the time a count is given.
            uncounted[button].removeAll {
                $0.end < last.time - ($0.end <= firstCount ? Self.countSlack : Self.latestCount)
            }
        }
    }

    /// Takes a press that was read or heard out of those missed, or waits for it to be counted.
    private mutating func match(pressOf button: InputEvent.MouseButton, in span: Span) {
        if let index = Self.count(in: missed[button].map(\.span), ofPressIn: span) {
            missed[button].remove(at: index)
        } else if let index = Self.count(in: givenUp[button], ofPressIn: Span(start: span.end, end: span.end)) {
            givenUp[button].remove(at: index)
        } else if lastCount.map({ $0.time - Self.latestCount <= span.end }) ?? true {
            if uncounted[button].count == Self.mostEarly { uncounted[button].removeFirst() }
            uncounted[button].append(span)
        }
    }

    /// The events of the clicks of these buttons that were missed and are `due` at `now`, oldest
    /// first.
    private mutating func settle(
        _ buttons: [InputEvent.MouseButton], at now: MediaTime, due: (Missed) -> Bool
    ) -> [InputEvent] {
        let current = tracker.mapping
        defer { tracker.mapping = current }
        var out: [InputEvent] = []
        while let button = oldest(of: buttons, due: due) {
            let click = missed[button].removeFirst()
            let isDown = down.contains(button)
            // Several buttons read as `.other`: this was one more, pressed while another is down.
            if isDown, button == .other {
                giveUp(click, of: button)
                continue
            }
            // A click can move or close the window it is on, so the place is the one before it.
            let mapping = place(at: click.span.start) ?? current
            tracker.mapping = mapping
            // The pointer crossed the edge around the click, which may have been on either
            // side. If it is heard, that tells.
            guard [click.before, click.after].allSatisfy({ mapping.contains(mapping.pixel($0.x, $0.y)) }) else {
                giveUp(click, of: button)
                continue
            }
            let (x, y) = click.after
            // One that is down was let go and pressed again.
            for isPress in isDown ? [false, true] : [true, false] {
                early(button, isPress: isPress, in: Span(start: click.span.start, end: now))
                out += tracker.take(
                    isPress ? .press(button, x: x, y: y) : .release(button, x: x, y: y), at: click.span.end)
            }
        }
        return out
    }

    private mutating func giveUp(_ click: Missed, of button: InputEvent.MouseButton) {
        if givenUp[button].count == Self.mostEarly { givenUp[button].removeFirst() }
        givenUp[button].append(click.span)
    }

    /// The button whose first missed click is the oldest of those that are due.
    private func oldest(
        of buttons: [InputEvent.MouseButton], due: (Missed) -> Bool
    ) -> InputEvent.MouseButton? {
        var found: (button: InputEvent.MouseButton, end: MediaTime)?
        for button in buttons {
            guard let click = missed[button].first, due(click) else { continue }
            if let found, found.end <= click.span.end { continue }
            found = (button, click.span.end)
        }
        return found?.button
    }

    /// Notes a press or release that was recorded without being heard, and may still be.
    private mutating func early(_ button: InputEvent.MouseButton, isPress: Bool, in span: Span) {
        if early.count == Self.mostEarly { early.removeFirst() }
        early.append(Early(button: button, isPress: isPress, span: span))
    }

    /// The nearest of the times a count rose that can be for a press made in `span`.
    private static func count(in counts: [Span], ofPressIn span: Span) -> Int? {
        counts.indices
            .filter { span.start - counts[$0].end <= countSlack && counts[$0].start - span.end <= latestCount }
            .min { counts[$0].distance(to: span) < counts[$1].distance(to: span) }
    }

    /// The first of the spans nearest to `span`.
    private static func nearest(_ spans: [Span], to span: Span) -> Int? {
        spans.indices.min { spans[$0].distance(to: span) < spans[$1].distance(to: span) }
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

    /// Whether a press or release that was heard has been recorded already.
    private mutating func wasEarly(
        _ button: InputEvent.MouseButton, isPress: Bool, at time: MediaTime, slack: MediaTime
    ) -> Bool {
        // Input is heard in the order it happened. One recorded well before this happened would
        // have been heard by now, so it never will be, and must not stand for this one.
        early.removeAll { time.nanoseconds &- $0.span.end.nanoseconds > slack.nanoseconds }
        let same = early.indices.filter { early[$0].button == button && early[$0].isPress == isPress }
        guard let nearest = Self.nearest(same.map { early[$0].span }, to: Span(start: time - slack, end: time)) else {
            return false
        }
        early.remove(at: same[nearest])
        return true
    }

    /// Whether this changed anything.
    @discardableResult
    private mutating func set(_ button: InputEvent.MouseButton, isPress: Bool) -> Bool {
        isPress ? down.insert(button).inserted : down.remove(button) != nil
    }
}

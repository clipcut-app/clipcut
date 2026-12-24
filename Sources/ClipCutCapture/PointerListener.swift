import AppKit
import ClipCutCore
import Foundation
import Synchronization

/// Follows the pointer for one recording and offers what it does as pointer events.
///
/// Needs no permission. The pointer's position and buttons are read a few times a frame, and
/// AppKit's event monitors tell of clicks and scrolls, over ClipCut's own windows and over
/// other apps. macOS's count of button presses tells of a click too short to be read that no
/// monitor heard. An event tap would hear the same, but macOS asks for Input Monitoring for any
/// tap, and says the app wants to receive keystrokes.
///
/// Only mouse buttons and scrolls are monitored, and only presses of mouse buttons are
/// counted. No key event reaches ClipCut from here, not even as a count, and a monitor cannot
/// change or hold back another app's events.
final class PointerListener: Sendable {
    /// Trial only: what each monitor heard, and which monitors macOS gave.
    static let raw = Mutex<[String]>([])
    static func log(_ line: String) {
        raw.withLock { $0.append("\(line)@\(DispatchTime.now().uptimeNanoseconds / 1_000_000 % 1_000_000)") }
    }

    /// Buttons and scrolls only. Key and modifier events are not in it, and must never be.
    static let eventsOfInterest: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
    ]

    /// The presses macOS is asked to count, by button. Key events must never be in it.
    static let countedPresses: [(button: InputEvent.MouseButton, type: CGEventType)] = [
        (.left, .leftMouseDown), (.right, .rightMouseDown), (.other, .otherMouseDown),
    ]

    /// The most clicks and scrolls kept between two reads, which are a few milliseconds
    /// apart. More than any device sends; past it they are dropped.
    static let mostHeard = 1_000

    /// How long the main thread may take to hand over an event before the time it carries
    /// is no longer believed.
    static let longestDelay: Int64 = 10_000_000_000

    private let feed: Mutex<PointerFeed>
    private let heard = Mutex<[PointerFeed.Heard]>([])
    /// Where the recorded picture is now, to follow it if it moves or changes size while
    /// recording.
    private let placement: (@Sendable () -> PointerPlacement?)?
    private let clock: RecordingClock
    private let offer: @Sendable (InputEvent) -> Void
    private let isStopped = Atomic(false)
    private let monitors = Monitors()
    /// Set once, before it is activated, and not changed after.
    nonisolated(unsafe) private var timer: (any DispatchSourceTimer)?

    /// Starts listening. Runs until `stop()`. A test can leave the monitors out, to stand in for
    /// a system that hands over no events.
    static func start(
        mapping: PointerTracker.Mapping, placement: (@Sendable () -> PointerPlacement?)? = nil,
        interval: MediaTime, addsMonitors: Bool = true,
        clock: RecordingClock, offer: @escaping @Sendable (InputEvent) -> Void
    ) -> PointerListener {
        let listener = PointerListener(
            tracker: PointerTracker(mapping: mapping, interval: interval), placement: placement, clock: clock,
            offer: offer)
        let period = Self.period(for: interval)
        let queue = DispatchQueue(label: "io.github.clipcut-app.pointer", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(
            deadline: .now(), repeating: .nanoseconds(Int(period.nanoseconds)),
            leeway: .nanoseconds(Int(period.nanoseconds / 20)))
        // The timer holds the listener until it is cancelled.
        timer.setEventHandler { listener.tick() }
        listener.timer = timer
        timer.activate()
        if addsMonitors { Task { @MainActor in listener.addMonitors() } }
        return listener
    }

    /// How often the pointer is read: every 0.35 of an interval. The third read after a move
    /// went out is then just past the interval, so the next move goes out even if that read
    /// comes a little early. A half or a third would miss it by a hair and wait for one more.
    static func period(for interval: MediaTime) -> MediaTime {
        min(max(MediaTime(nanoseconds: interval.nanoseconds / 20 * 7), .milliseconds(1)), .milliseconds(50))
    }

    private init(
        tracker: PointerTracker, placement: (@Sendable () -> PointerPlacement?)?, clock: RecordingClock,
        offer: @escaping @Sendable (InputEvent) -> Void
    ) {
        self.feed = Mutex(PointerFeed(tracker: tracker))
        self.placement = placement
        self.clock = clock
        self.offer = offer
    }

    /// Stops listening: nothing read or heard after this is offered. The monitors go as soon
    /// as the main thread is free, and do nothing until then.
    func stop() {
        isStopped.store(true, ordering: .sequentiallyConsistent)
        timer?.cancel()
        Task { @MainActor [monitors] in monitors.removeAll() }
    }

    /// Reads the pointer and offers what it did since the last read. Only the timer's queue
    /// calls this, so events are offered in order.
    private func tick() {
        guard !isStopped.load(ordering: .sequentiallyConsistent) else { return }
        // Taken before the presses are counted, and those before the buttons are read, so a
        // click that comes in between is read first, and counted and heard next time.
        let heard = self.heard.withLock { heard in
            defer { heard = [] }
            return heard
        }
        let counts = Self.pressCounts()
        let (pointer, buttons) = Self.read()
        let time = clock.time(at: DisplayCaptureSource.StreamOutput.now())
        let place = placement?()
        let events = feed.withLock { feed in
            if let place {
                feed.tracker.mapping.originX = place.originX
                feed.tracker.mapping.originY = place.originY
                feed.tracker.mapping.scale = place.scale
                feed.tracker.mapping.visible = place.visibleWidth.flatMap { width in
                    place.visibleHeight.map { (width, $0) }
                }
            }
            return feed.tick(heard: heard, counts: counts, pointer: pointer, buttons: buttons, at: time)
        }
        // Offered outside the lock: an offer can end the recording, which stops this listener.
        for event in events { offer(event) }
    }

    /// How often each mouse button has been pressed since the window server started.
    static func pressCounts() -> PointerFeed.PerButton<UInt32> {
        var counts = PointerFeed.PerButton<UInt32>(0)
        for (button, type) in Self.countedPresses {
            counts[button] = CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
        }
        return counts
    }

    /// Where the pointer is on the system's global grid, and the buttons that are down.
    static func read() -> (pointer: (x: Double, y: Double)?, buttons: Set<InputEvent.MouseButton>) {
        (
            CGEvent(source: nil).map { (x: Double($0.location.x), y: Double($0.location.y)) },
            buttons(NSEvent.pressedMouseButtons)
        )
    }

    @MainActor private func addMonitors() {
        guard !isStopped.load(ordering: .sequentiallyConsistent) else { return }
        // Other apps' events, then those of ClipCut's own windows.
        let token = NSEvent.addGlobalMonitorForEvents(matching: Self.eventsOfInterest) { [self] in
            Self.log("global \($0.type.rawValue)")
            hear($0)
        }
        Self.log("added \(token != nil)")
        monitors.add(token)
        monitors.add(
            NSEvent.addLocalMonitorForEvents(matching: Self.eventsOfInterest) { [self] event in
                Self.log("own \(event.type.rawValue)")
                hear(event)
                return event
            })
    }

    /// Keeps a click or scroll for the next read. Called on the main thread, so it does no more.
    private func hear(_ event: NSEvent) {
        let now = DisplayCaptureSource.StreamOutput.now()
        guard !isStopped.load(ordering: .sequentiallyConsistent), let system = event.cgEvent,
            let input = Self.input(system.type, system)
        else { return }
        let happened = Self.time(of: event.timestamp, heardAt: now)
        let item = PointerFeed.Heard(
            input: input, time: clock.time(at: happened ?? now),
            slack: happened == nil ? PointerFeed.untimedSlack : PointerFeed.clockSlack)
        heard.withLock { heard in
            guard heard.count < Self.mostHeard else { return }
            heard.append(item)
        }
    }

    /// When an event happened, in nanoseconds on the system clock, from the seconds since
    /// startup it carries, which count the same clock. The main thread can be busy when a
    /// click or scroll comes, so this is closer than the time it was heard at. The app that
    /// posted an event can set its time to anything: `nil` for one later than `now`, or too
    /// long before it.
    static func time(of timestamp: TimeInterval, heardAt now: Int64) -> Int64? {
        let nanoseconds = timestamp * 1e9
        guard nanoseconds <= Double(now), nanoseconds >= Double(now) - Double(longestDelay) else { return nil }
        return Int64(nanoseconds)
    }

    /// What a system event says about the pointer, or `nil` for any other event.
    static func input(_ type: CGEventType, _ event: CGEvent) -> PointerTracker.Input? {
        let x = Double(event.location.x)
        let y = Double(event.location.y)
        return switch type {
        case .leftMouseDown: .press(.left, x: x, y: y)
        case .rightMouseDown: .press(.right, x: x, y: y)
        case .otherMouseDown: .press(.other, x: x, y: y)
        case .leftMouseUp: .release(.left, x: x, y: y)
        case .rightMouseUp: .release(.right, x: x, y: y)
        case .otherMouseUp: .release(.other, x: x, y: y)
        case .scrollWheel:
            .scroll(
                dx: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
                dy: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), x: x, y: y)
        default: nil
        }
    }

    /// The buttons in AppKit's bit field of pressed buttons: left, right, then all others.
    static func buttons(_ pressed: Int) -> Set<InputEvent.MouseButton> {
        var buttons: Set<InputEvent.MouseButton> = []
        if pressed & 1 != 0 { buttons.insert(.left) }
        if pressed & 2 != 0 { buttons.insert(.right) }
        if pressed & ~3 != 0 { buttons.insert(.other) }
        return buttons
    }

    /// AppKit's tokens for the event monitors, which are added and removed on the main thread.
    @MainActor private final class Monitors {
        private var tokens: [Any] = []

        nonisolated init() {}

        func add(_ token: Any?) {
            if let token { tokens.append(token) }
        }

        func removeAll() {
            for token in tokens { NSEvent.removeMonitor(token) }
            tokens = []
        }
    }
}

/// The pointer listener of one recording. Once it has ended it starts no listener, so a
/// recording that ends while its stream is still being made leaves nothing listening.
final class PointerSlot: Sendable {
    private struct State {
        var listener: PointerListener?
        var hasEnded = false
    }

    private let state = Mutex(State())

    /// Whether a listener is running.
    var isListening: Bool { state.withLock { $0.listener != nil } }

    func start(_ makeListener: () -> PointerListener) {
        guard !state.withLock({ $0.hasEnded }) else { return }
        let listener = makeListener()
        let isKept = state.withLock { state -> Bool in
            guard !state.hasEnded else { return false }
            state.listener = listener
            return true
        }
        if !isKept { listener.stop() }
    }

    func end() {
        let listener = state.withLock { state -> PointerListener? in
            state.hasEnded = true
            defer { state.listener = nil }
            return state.listener
        }
        listener?.stop()
    }
}

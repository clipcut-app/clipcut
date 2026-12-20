import ClipCutCore
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization

/// Listens to the pointer for one recording, through a listen-only event tap on a thread
/// of its own, and offers what it hears to the recording as pointer events.
///
/// The tap asks only for mouse buttons, moves, drags and scrolls. It never asks for key
/// events, so no keystroke reaches ClipCut, and it cannot change or hold back an event.
final class PointerTap: Sendable {
    /// Mouse events only. Key and modifier events are not in it, and must never be.
    static let eventsOfInterest: CGEventMask = [
        CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
        .otherMouseDragged, .scrollWheel,
    ].reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }

    private let tracker: Mutex<PointerTracker>
    /// Where the recorded picture is now, to follow it if it moves or changes size while
    /// recording.
    private let placement: (@Sendable () -> PointerPlacement?)?
    private let clock: RecordingClock
    private let offer: @Sendable (InputEvent) -> Void
    private let isStopped = Atomic(false)
    /// Set once, before the thread starts, and not changed after.
    nonisolated(unsafe) private var port: CFMachPort?

    /// Starts listening. Returns `nil` if the system refuses a tap, for example because
    /// the user has not allowed ClipCut to monitor input; the recording goes on without
    /// pointer events then.
    static func start(
        mapping: PointerTracker.Mapping, placement: (@Sendable () -> PointerPlacement?)? = nil,
        interval: MediaTime,
        clock: RecordingClock, offer: @escaping @Sendable (InputEvent) -> Void
    ) -> PointerTap? {
        let tap = PointerTap(
            tracker: PointerTracker(mapping: mapping, interval: interval), placement: placement, clock: clock,
            offer: offer)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: eventsOfInterest, callback: heard,
                userInfo: Unmanaged.passUnretained(tap).toOpaque())
        else { return nil }
        tap.port = port
        // How often a held move is checked: twice an interval, so a tick that comes a little
        // early does not hold a move back a whole interval, and at least ten times a second
        // so a stop ends the thread soon.
        let period = min(max(interval.seconds / 2, 0.001), 0.1)
        let thread = Thread { tap.listen(period: period) }
        thread.name = "ClipCut pointer"
        thread.qualityOfService = .userInteractive
        thread.start()
        return tap
    }

    private init(
        tracker: PointerTracker, placement: (@Sendable () -> PointerPlacement?)?, clock: RecordingClock,
        offer: @escaping @Sendable (InputEvent) -> Void
    ) {
        self.tracker = Mutex(tracker)
        self.placement = placement
        self.clock = clock
        self.offer = offer
    }

    /// Stops listening at once: nothing heard after this is offered. The thread turns the
    /// tap off and ends at its next tick.
    ///
    /// Only the thread touches the tap once it has started. Turning the tap off from here
    /// could reach it after the thread has seen the stop and invalidated it, which crashes.
    func stop() {
        isStopped.store(true, ordering: .sequentiallyConsistent)
    }

    /// The thread's body. Holds the tap, and so this object, until `stop()`. The tap is
    /// turned off and invalidated here, on this thread, and nowhere else.
    private func listen(period: Double) {
        guard let port else { return }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return
        }
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + period, period, 0, 0) {
            [self] _ in
            if isStopped.load(ordering: .sequentiallyConsistent) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            } else {
                tick()
            }
        }
        CFRunLoopTimerSetTolerance(timer, period / 10)
        CFRunLoopAddTimer(loop, timer, .commonModes)
        while !isStopped.load(ordering: .sequentiallyConsistent) {
            _ = CFRunLoopRunInMode(.defaultMode, 1, false)
        }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopTimerInvalidate(timer)
        CFRunLoopRemoveSource(loop, source, .commonModes)
        CFMachPortInvalidate(port)
    }

    private func tick() {
        let time = clock.time(at: DisplayCaptureSource.StreamOutput.now())
        // Read only until the recording knows where the pointer is.
        let pointer =
            tracker.withLock { $0.needsPointer }
            ? CGEvent(source: nil).map { (x: Double($0.location.x), y: Double($0.location.y)) } : nil
        let place = placement?()
        send(
            tracker.withLock { tracker in
                if let place {
                    tracker.mapping.originX = place.originX
                    tracker.mapping.originY = place.originY
                    tracker.mapping.scale = place.scale
                    tracker.mapping.visible = place.visibleWidth.flatMap { width in
                        place.visibleHeight.map { (width, $0) }
                    }
                }
                return tracker.tick(at: time, pointer: pointer)
            })
    }

    /// Called on the listen thread: the tap's run loop source is on that thread's run loop,
    /// so turning the tap back on here cannot cross the thread's own teardown of it.
    fileprivate func hear(_ type: CGEventType, _ event: CGEvent) {
        guard !isStopped.load(ordering: .sequentiallyConsistent) else { return }
        // The system turns off a tap that is slow to answer; a listening tap is turned back on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard let input = Self.input(type, event) else { return }
        // Timed by its arrival on the frames' clock, not by the time the event carries.
        let time = clock.time(at: DisplayCaptureSource.StreamOutput.now())
        send(tracker.withLock { $0.take(input, at: time) })
    }

    /// Offered outside the tracker's lock: an offer can end the recording, which stops this tap.
    private func send(_ events: [InputEvent]) {
        for event in events { offer(event) }
    }

    /// What a system event says about the pointer, or `nil` for any other event.
    static func input(_ type: CGEventType, _ event: CGEvent) -> PointerTracker.Input? {
        let x = Double(event.location.x)
        let y = Double(event.location.y)
        return switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: .move(x: x, y: y)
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
}

/// The pointer tap of one recording. Once it has ended it starts no tap, so a recording
/// that ends while its stream is still being made leaves nothing listening.
final class PointerSlot: Sendable {
    private struct State {
        var tap: PointerTap?
        var hasEnded = false
    }

    private let state = Mutex(State())

    /// Whether a tap is listening.
    var isListening: Bool { state.withLock { $0.tap != nil } }

    func start(_ makeTap: () -> PointerTap?) {
        guard !state.withLock({ $0.hasEnded }), let tap = makeTap() else { return }
        let isKept = state.withLock { state -> Bool in
            guard !state.hasEnded else { return false }
            state.tap = tap
            return true
        }
        if !isKept { tap.stop() }
    }

    func end() {
        let tap = state.withLock { state -> PointerTap? in
            state.hasEnded = true
            defer { state.tap = nil }
            return state.tap
        }
        tap?.stop()
    }
}

private func heard(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let userInfo { Unmanaged<PointerTap>.fromOpaque(userInfo).takeUnretainedValue().hear(type, event) }
    return Unmanaged.passUnretained(event)
}

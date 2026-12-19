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
    /// The recorded display, to follow it if it moves on the global grid while recording.
    private let display: CGDirectDisplayID?
    private let clock: RecordingClock
    private let offer: @Sendable (InputEvent) -> Void
    private let isStopped = Atomic(false)
    /// Set once, before the thread starts, and not changed after.
    nonisolated(unsafe) private var port: CFMachPort?

    /// Starts listening. Returns `nil` if the system refuses a tap, for example because
    /// the user has not allowed ClipCut to monitor input; the recording goes on without
    /// pointer events then.
    static func start(
        mapping: PointerTracker.Mapping, display: CGDirectDisplayID? = nil, interval: MediaTime,
        clock: RecordingClock, offer: @escaping @Sendable (InputEvent) -> Void
    ) -> PointerTap? {
        let tap = PointerTap(
            tracker: PointerTracker(mapping: mapping, interval: interval), display: display, clock: clock,
            offer: offer)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: eventsOfInterest, callback: heard,
                userInfo: Unmanaged.passUnretained(tap).toOpaque())
        else { return nil }
        tap.port = port
        // How often a held move is checked: no less often than moves may go out, and at
        // least ten times a second so a stop ends the thread soon.
        let period = min(max(interval.seconds, 0.001), 0.1)
        let thread = Thread { tap.listen(period: period) }
        thread.name = "ClipCut pointer"
        thread.qualityOfService = .userInteractive
        thread.start()
        return tap
    }

    private init(
        tracker: PointerTracker, display: CGDirectDisplayID?, clock: RecordingClock,
        offer: @escaping @Sendable (InputEvent) -> Void
    ) {
        self.tracker = Mutex(tracker)
        self.display = display
        self.clock = clock
        self.offer = offer
    }

    /// Offers a move or scroll still held back, for a recording that is about to stop.
    func flush() {
        guard !isStopped.load(ordering: .sequentiallyConsistent) else { return }
        send(tracker.withLock { $0.flush() })
    }

    /// Stops listening at once. The thread ends at its next tick.
    func stop() {
        guard !isStopped.exchange(true, ordering: .sequentiallyConsistent), let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
    }

    /// The thread's body. Holds the tap, and so this object, until `stop()`.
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
        CFRunLoopAddTimer(loop, timer, .commonModes)
        while !isStopped.load(ordering: .sequentiallyConsistent) {
            _ = CFRunLoopRunInMode(.defaultMode, 1, false)
        }
        CFRunLoopTimerInvalidate(timer)
        CFRunLoopRemoveSource(loop, source, .commonModes)
        CFMachPortInvalidate(port)
    }

    private func tick() {
        let time = clock.time(at: DisplayCaptureSource.StreamOutput.now())
        let pointer = CGEvent(source: nil).map { (x: Double($0.location.x), y: Double($0.location.y)) }
        let origin = display.map { CGDisplayBounds($0).origin }
        send(
            tracker.withLock { tracker in
                if let origin {
                    tracker.mapping.originX = Double(origin.x)
                    tracker.mapping.originY = Double(origin.y)
                }
                return tracker.tick(at: time, pointer: pointer)
            })
    }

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
                dy: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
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

    func flush() {
        state.withLock { $0.tap }?.flush()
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

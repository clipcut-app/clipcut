import AppKit
import ClipCutCore
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct PointerListenerTests {
    static let everywhere = PointerTracker.Mapping(originX: 0, originY: 0, scale: 1, width: 1e5, height: 1e5)

    @Test func listensForNoKeys() throws {
        #expect(
            PointerListener.eventsOfInterest.isDisjoint(with: [.keyDown, .keyUp, .flagsChanged, .systemDefined]))
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] { #expect(PointerListener.input(type, key) == nil) }
    }

    @Test func readsButtonsAndScrolls() throws {
        func mouse(_ type: CGEventType, _ button: CGMouseButton) throws -> PointerTracker.Input? {
            let event = try #require(
                CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 10.5, y: -20),
                    mouseButton: button))
            return PointerListener.input(type, event)
        }
        #expect(try mouse(.leftMouseDown, .left) == .press(.left, x: 10.5, y: -20))
        #expect(try mouse(.rightMouseUp, .right) == .release(.right, x: 10.5, y: -20))
        #expect(try mouse(.otherMouseDown, .center) == .press(.other, x: 10.5, y: -20))
        // Where the pointer goes is read, not heard.
        #expect(try mouse(.mouseMoved, .left) == nil)
        let scroll = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -3, wheel2: 4, wheel3: 0))
        let input = PointerListener.input(.scrollWheel, scroll)
        guard case .scroll(let dx, let dy, _, _) = input else {
            Issue.record("\(String(describing: input))")
            return
        }
        #expect(dx == 4)
        #expect(dy == -3)
    }

    @Test func readsTheButtonsThatAreDown() {
        #expect(PointerListener.buttons(0).isEmpty)
        #expect(PointerListener.buttons(1) == [.left])
        #expect(PointerListener.buttons(2) == [.right])
        #expect(PointerListener.buttons(1 << 2 | 1 << 4) == [.other])
        #expect(PointerListener.buttons(0b111) == [.left, .right, .other])
    }

    @Test func anEventsOwnTimeIsUsedOnlyIfItCouldBeTrue() {
        let now: Int64 = 100_000_000_000
        #expect(PointerListener.time(of: 99.5, heardAt: now) == 99_500_000_000)
        #expect(PointerListener.time(of: 100, heardAt: now) == now)
        for unlikely in [100.001, 89, 0, -5, .infinity, -.infinity, .nan] as [TimeInterval] {
            #expect(PointerListener.time(of: unlikely, heardAt: now) == nil, "\(unlikely)")
        }
    }

    @Test func theThirdReadIsJustPastTheInterval() {
        for rate in [24, 30, 60, 120, 240] as [Int64] {
            let interval = 1_000_000_000 / rate
            let period = PointerListener.period(for: MediaTime(nanoseconds: interval)).nanoseconds
            #expect(period * 3 > interval && period * 2 < interval, "at \(rate) frames a second")
        }
        #expect(PointerListener.period(for: .zero) == .milliseconds(1))
        #expect(PointerListener.period(for: .milliseconds(1_000)) == .milliseconds(50))
    }

    @Test func anEndedRecordingStartsNoListener() {
        let slot = PointerSlot()
        slot.end()
        slot.start {
            Issue.record("a listener was made")
            return PointerListener.start(
                mapping: Self.everywhere, interval: .milliseconds(16), clock: RecordingClock(), offer: { _ in })
        }
        #expect(!slot.isListening)
    }

    /// Needs a session with a pointer, so it runs with the real-screen tests.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func aListenerPlacesTheStillPointerAndStops() async throws {
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = Mutex<[InputEvent]>([])
        let listener = PointerListener.start(mapping: Self.everywhere, interval: .milliseconds(16), clock: clock) {
            event in heard.withLock { $0.append(event) }
        }
        try await Task.sleep(for: .milliseconds(300))
        listener.stop()
        let first = try #require(heard.withLock { $0.first })
        #expect(first.time == .zero)
        if case .move = first.kind {} else { Issue.record("the first event is \(first)") }
        #expect(first.isValid)
        // A read under way at the stop may still finish; after it, nothing comes.
        try await Task.sleep(for: .milliseconds(50))
        let count = heard.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(100))
        #expect(heard.withLock { $0.count } == count)
    }

    /// Clicks and scrolls posted to the system reach the recording, over a window of this
    /// process and beside it, each click once. Posting needs a permission that CI has.
    @Test(.enabled(if: RealCapture.isAskedFor && CGPreflightPostEventAccess()), .timeLimit(.minutes(1)))
    func postedClicksAndScrollsAreHeard() async throws {
        let pad = await ClickPad()
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = Mutex<[InputEvent]>([])
        let listener = PointerListener.start(
            mapping: Self.everywhere, interval: MediaTime(nanoseconds: 16_666_666), clock: clock
        ) { event in heard.withLock { $0.append(event) } }
        await ClickPad.runEvents(for: .milliseconds(200))

        for (place, point) in [("own window", await pad.inside), ("beside it", await pad.beside)] {
            heard.withLock { $0 = [] }
            // Held long enough to be read, then too short to be.
            for held in [Duration.milliseconds(60), .zero] {
                try Self.post(.mouseMoved, at: point)
                await ClickPad.runEvents(for: .milliseconds(60))
                try Self.post(.leftMouseDown, at: point)
                if held > .zero { await ClickPad.runEvents(for: held) }
                try Self.post(.leftMouseUp, at: point)
                await ClickPad.runEvents(for: .milliseconds(150))
            }
            let scroll = try #require(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0))
            scroll.location = point
            scroll.post(tap: .cghidEventTap)
            await ClickPad.runEvents(for: .milliseconds(200))

            let events = heard.withLock { $0 }
            print("QA pointer, \(place) at \(point): \(events.map { "\($0.time.nanoseconds / 1_000) us \($0.kind)" })")
            var (presses, releases, scrolled) = (0, 0, 0.0)
            for event in events {
                switch event.kind {
                case .press(.left, let x, let y):
                    presses += 1
                    #expect(abs(x - point.x) <= 1 && abs(y - point.y) <= 1, "\(place)")
                case .release(.left, _, _): releases += 1
                case .scroll(_, let dy): scrolled += dy
                default: break
                }
            }
            #expect(presses == 2, "\(place)")
            #expect(releases == 2, "\(place)")
            #expect(scrolled == -7, "\(place)")
            #expect(zip(events, events.dropFirst()).allSatisfy { $0.time <= $1.time })
        }
        listener.stop()
        await pad.close()
    }

    static func post(_ type: CGEventType, at point: CGPoint) throws {
        let event = try #require(
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
        event.post(tap: .cghidEventTap)
    }

    /// Stops land at random points of a listener's life, some from two places at once.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func listenersStoppedAtAnyMomentEndCleanly() async throws {
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        weak var last: PointerListener?
        for round in 0..<150 {
            let listener = PointerListener.start(
                mapping: Self.everywhere, interval: .milliseconds(1), clock: clock, offer: { _ in })
            last = listener
            try await Task.sleep(for: .microseconds(Int.random(in: 0...3_000)))
            if round.isMultiple(of: 3) {
                async let other: Void = Task.detached { listener.stop() }.value
                listener.stop()
                await other
            } else {
                listener.stop()
            }
        }
        // Nothing holds a stopped listener: its timer and its monitors have let it go.
        for _ in 0..<40 where last != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(last == nil)
    }
}

/// A small window to click in, near the bottom left of the main display and above others,
/// and a second one's worth of space beside it.
@MainActor private final class ClickPad {
    let window: NSWindow
    /// Points on the system's global grid, from the main display's top left.
    let inside: CGPoint
    let beside: CGPoint

    init() {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
        app.finishLaunching()
        let screen = NSScreen.screens[0].frame
        let frame = NSRect(x: 40, y: screen.midY, width: 80, height: 80)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .gray
        window.level = .screenSaver
        window.orderFrontRegardless()
        window.display()
        CATransaction.flush()
        inside = CGPoint(x: 80, y: screen.height - frame.midY)
        beside = CGPoint(x: 200, y: screen.height - frame.midY)
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }

    /// Hands out this process's events for a while, as a running app does all the time: a
    /// test process does not, and monitors only hear events that are handed out.
    static func runEvents(for duration: Duration) async {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            while let event = NSApplication.shared.nextEvent(
                matching: .any, until: Date(timeIntervalSinceNow: 0.002), inMode: .default, dequeue: true)
            {
                NSApplication.shared.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

import ClipCutCore
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite struct PointerTapTests {
    @Test func listensForNoKeys() throws {
        let keys: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        for type in keys { #expect(PointerTap.eventsOfInterest & (1 << CGEventMask(type.rawValue)) == 0) }
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        for type in keys { #expect(PointerTap.input(type, key) == nil) }
    }

    @Test func readsButtonsMovesAndScrolls() throws {
        func mouse(_ type: CGEventType, _ button: CGMouseButton) throws -> PointerTracker.Input? {
            let event = try #require(
                CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 10.5, y: -20),
                    mouseButton: button))
            return PointerTap.input(type, event)
        }
        #expect(try mouse(.mouseMoved, .left) == .move(x: 10.5, y: -20))
        #expect(try mouse(.rightMouseDragged, .right) == .move(x: 10.5, y: -20))
        #expect(try mouse(.leftMouseDown, .left) == .press(.left, x: 10.5, y: -20))
        #expect(try mouse(.rightMouseUp, .right) == .release(.right, x: 10.5, y: -20))
        #expect(try mouse(.otherMouseDown, .center) == .press(.other, x: 10.5, y: -20))
        let scroll = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -3, wheel2: 4, wheel3: 0))
        let input = PointerTap.input(.scrollWheel, scroll)
        guard case .scroll(let dx, let dy, _, _) = input else {
            Issue.record("\(String(describing: input))")
            return
        }
        #expect(dx == 4)
        #expect(dy == -3)
    }

    @Test func anEndedRecordingStartsNoTap() {
        let slot = PointerSlot()
        slot.end()
        let asked = Atomic(false)
        slot.start {
            asked.store(true, ordering: .relaxed)
            return nil
        }
        let wasAsked = asked.load(ordering: .relaxed)
        #expect(!wasAsked)
        #expect(!slot.isListening)
    }

    /// Needs a session with a pointer, so it runs with the real-screen tests.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func aTapPlacesTheStillPointerAndStops() async throws {
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = Mutex<[InputEvent]>([])
        let mapping = PointerTracker.Mapping(originX: 0, originY: 0, scale: 1, width: 1e5, height: 1e5)
        let tap = PointerTap.start(mapping: mapping, interval: .milliseconds(16), clock: clock) { event in
            heard.withLock { $0.append(event) }
        }
        print("QA pointer tap: \(tap == nil ? "refused by the system" : "listening")")
        guard let tap else { return }
        try await Task.sleep(for: .milliseconds(300))
        tap.stop()
        let events = heard.withLock { $0 }
        // Nothing moved it, so the one event is where it rests, at the first frame.
        let first = try #require(events.first)
        #expect(first.time == .zero)
        if case .move = first.kind {} else { Issue.record("the first event is \(first)") }
        #expect(first.isValid)
    }
}

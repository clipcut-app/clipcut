import ClipCutCore
import Testing

@testable import ClipCutCapture

@Suite struct PointerTrackerTests {
    static let frame = MediaTime(nanoseconds: 16_000_000)

    func tracker(interval: MediaTime = frame) -> PointerTracker {
        PointerTracker(mapping: .init(originX: 0, originY: 0, scale: 1), interval: interval)
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }

    @Test func positionsArePixelsOnTheRecordedAreaToAQuarterPixel() {
        // A display left of and above the main one, at two pixels a point.
        var tracker = PointerTracker(mapping: .init(originX: -1440, originY: -900, scale: 2), interval: Self.frame)
        let out = tracker.take(.press(.right, x: -1379.7, y: -800.1), at: ms(5))
        #expect(out.map(\.kind) == [.move(x: 120.5, y: 199.75), .press(.right, x: 120.5, y: 199.75)])
        // Off the recorded area is still where the pointer was.
        #expect(
            tracker.take(.release(.right, x: -1500, y: 0), at: ms(6)).map(\.kind) == [
                .release(.right, x: -120, y: 1800)
            ])
    }

    @Test func theFirstEventIsWhereThePointerWasAtTheFirstFrame() {
        var tracker = tracker()
        // Before the first frame nothing is delivered, but the position is kept.
        #expect(tracker.take(.move(x: 3, y: 4), at: nil).isEmpty)
        #expect(tracker.take(.press(.left, x: 5, y: 6), at: ms(-2)).isEmpty)
        #expect(tracker.tick(at: nil, pointer: (x: 9, y: 9)).isEmpty)
        let out = tracker.take(.move(x: 40, y: 50), at: ms(30))
        #expect(
            out == [
                InputEvent(time: .zero, kind: .move(x: 5, y: 6)),
                InputEvent(time: ms(30), kind: .move(x: 40, y: 50)),
            ])
    }

    @Test func aStillPointerIsPlacedByTheFirstTick() {
        var tracker = tracker()
        #expect(tracker.tick(at: ms(-1), pointer: (x: 7, y: 8)).isEmpty)
        #expect(tracker.tick(at: ms(1), pointer: nil).isEmpty)
        #expect(tracker.tick(at: ms(2), pointer: (x: 7, y: 8)) == [InputEvent(time: .zero, kind: .move(x: 7, y: 8))])
        #expect(tracker.tick(at: ms(400), pointer: (x: 7, y: 8)).isEmpty)
        // Small shakes that round to the same quarter pixel go nowhere.
        #expect(tracker.take(.move(x: 7.05, y: 7.97), at: ms(500)).isEmpty)
        #expect(tracker.tick(at: ms(600), pointer: nil).isEmpty)
    }

    @Test func aFastMouseIsCoalescedToOneMoveAFrame() {
        var tracker = tracker()
        var out: [InputEvent] = []
        // One second of a 1000 Hz mouse, with a tick every millisecond.
        for step in Int64(0)...1000 {
            out += tracker.take(.move(x: Double(step), y: 0), at: ms(step))
            out += tracker.tick(at: ms(step), pointer: nil)
        }
        out += tracker.tick(at: ms(2000), pointer: nil)
        #expect(out.count <= 1000 / 16 + 2)
        #expect(out.count >= 1000 / 16 - 2)
        // The pointer ends where it stopped, at the time it got there.
        #expect(out.last == InputEvent(time: ms(1000), kind: .move(x: 1000, y: 0)))
        #expect(zip(out, out.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    @Test func aPressComesAfterTheMoveHeldBackBeforeIt() {
        var tracker = tracker()
        #expect(tracker.take(.move(x: 1, y: 1), at: ms(0)).count == 1)
        #expect(tracker.take(.move(x: 2, y: 1), at: ms(4)).isEmpty)
        #expect(tracker.take(.move(x: 3, y: 1), at: ms(8)).isEmpty)
        #expect(
            tracker.take(.press(.left, x: 3, y: 1), at: ms(9)) == [
                InputEvent(time: ms(8), kind: .move(x: 3, y: 1)),
                InputEvent(time: ms(9), kind: .press(.left, x: 3, y: 1)),
            ])
        // A release where the pointer already is still goes out.
        #expect(tracker.take(.release(.left, x: 3, y: 1), at: ms(10)).count == 1)
        // A move back to the last place delivered, while held, goes nowhere.
        #expect(tracker.take(.move(x: 3, y: 1), at: ms(11)).isEmpty)
        #expect(tracker.take(.move(x: 4, y: 1), at: ms(12)).isEmpty)
        #expect(tracker.take(.move(x: 3, y: 1), at: ms(13)).isEmpty)
        #expect(tracker.tick(at: ms(40), pointer: nil).isEmpty)
    }

    @Test func scrollsInOneFrameAreAddedUp() {
        var tracker = tracker()
        #expect(
            tracker.take(.scroll(dx: 0, dy: -3), at: ms(0)) == [InputEvent(time: ms(0), kind: .scroll(dx: 0, dy: -3))])
        #expect(tracker.take(.scroll(dx: 0, dy: -2), at: ms(4)).isEmpty)
        #expect(tracker.take(.scroll(dx: 1, dy: -2), at: ms(8)).isEmpty)
        #expect(tracker.tick(at: ms(12), pointer: nil).isEmpty)
        #expect(tracker.tick(at: ms(16), pointer: nil) == [InputEvent(time: ms(8), kind: .scroll(dx: 1, dy: -4))])
        // A move after a held scroll sends the scroll first.
        #expect(tracker.take(.scroll(dx: 0, dy: 1), at: ms(20)).isEmpty)
        #expect(tracker.take(.move(x: 9, y: 9), at: ms(21)) == [InputEvent(time: ms(20), kind: .scroll(dx: 0, dy: 1))])
        #expect(tracker.tick(at: ms(36), pointer: nil) == [InputEvent(time: ms(21), kind: .move(x: 9, y: 9))])
        // A scroll of nothing is nothing.
        #expect(tracker.take(.scroll(dx: 0, dy: 0), at: ms(60)).isEmpty)
        #expect(tracker.tick(at: ms(90), pointer: nil).isEmpty)
    }

    @Test func aStopSendsTheMoveHeldBack() {
        var tracker = tracker()
        #expect(tracker.take(.move(x: 1, y: 1), at: ms(0)).count == 1)
        #expect(tracker.take(.move(x: 5, y: 1), at: ms(3)).isEmpty)
        #expect(tracker.flush() == [InputEvent(time: ms(3), kind: .move(x: 5, y: 1))])
        #expect(tracker.flush().isEmpty)
    }

    @Test func timesThatCannotBeSubtractedDoNotTrap() {
        var tracker = tracker(interval: MediaTime(nanoseconds: .max))
        _ = tracker.take(.move(x: 1, y: 1), at: MediaTime(nanoseconds: .max))
        _ = tracker.take(.move(x: 2, y: 1), at: .zero)
        _ = tracker.tick(at: MediaTime(nanoseconds: .max), pointer: nil)
        var negative = PointerTracker(mapping: .init(originX: 0, originY: 0, scale: 1), interval: ms(-5))
        #expect(negative.interval == .zero)
        #expect(negative.take(.move(x: 1, y: 1), at: ms(1)).count == 1)
    }
}

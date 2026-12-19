import ClipCutCore
import Testing

@testable import ClipCutCapture

@Suite struct PointerTrackerTests {
    static let frame = MediaTime(nanoseconds: 16_000_000)

    func tracker(interval: MediaTime = frame) -> PointerTracker {
        PointerTracker(mapping: .init(originX: 0, originY: 0, scale: 1, width: 1e5, height: 1e5), interval: interval)
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }

    @Test func positionsArePixelsOnTheRecordedAreaToAQuarterPixel() {
        // A display left of and above the main one, at two pixels a point.
        var tracker = PointerTracker(
            mapping: .init(originX: -1440, originY: -900, scale: 2, width: 10_000, height: 10_000), interval: Self.frame
        )
        let out = tracker.take(.press(.right, x: -1379.7, y: -800.1), at: ms(5))
        #expect(out.map(\.kind) == [.move(x: 120.5, y: 199.75), .press(.right, x: 120.5, y: 199.75)])
        // A button pressed inside is released at the edge the pointer left by.
        #expect(
            tracker.take(.release(.right, x: -1500, y: 0), at: ms(6)).map(\.kind) == [
                .move(x: -1, y: 1800), .release(.right, x: -1, y: 1800),
            ])
    }

    func area() -> PointerTracker {
        PointerTracker(mapping: .init(originX: 0, originY: 0, scale: 1, width: 100, height: 50), interval: Self.frame)
    }

    @Test func outsideTheAreaOnlyTheWayOutIsKept() {
        var tracker = area()
        #expect(tracker.take(.move(x: 10, y: 10), at: ms(0)).count == 1)
        // Leaving: one move to just past the edge.
        #expect(
            tracker.take(.move(x: 400, y: 20), at: ms(20)) == [InputEvent(time: ms(20), kind: .move(x: 100, y: 20))])
        // Then nothing: moves, scrolls, presses and releases on another display.
        #expect(tracker.take(.move(x: 600, y: -300), at: ms(40)).isEmpty)
        #expect(tracker.take(.scroll(dx: 0, dy: -3, x: 600, y: -300), at: ms(41)).isEmpty)
        #expect(tracker.take(.press(.left, x: 620, y: -310), at: ms(42)).isEmpty)
        #expect(tracker.take(.release(.left, x: 620, y: -310), at: ms(43)).isEmpty)
        #expect(tracker.tick(at: ms(200), pointer: (x: 600, y: -300)).isEmpty)
        // Coming back: where the pointer is goes first, before the press that brought it.
        #expect(
            tracker.take(.press(.left, x: 30, y: 40), at: ms(300)) == [
                InputEvent(time: ms(300), kind: .move(x: 30, y: 40)),
                InputEvent(time: ms(300), kind: .press(.left, x: 30, y: 40)),
            ])
        // Dragging out still releases, at the edge.
        #expect(
            tracker.take(.move(x: 50, y: 90), at: ms(320)) == [InputEvent(time: ms(320), kind: .move(x: 50, y: 50))])
        #expect(
            tracker.take(.release(.left, x: 55, y: 95), at: ms(330)) == [
                InputEvent(time: ms(330), kind: .release(.left, x: 50, y: 50))
            ])
        #expect(
            tracker.take(.move(x: 20, y: 20), at: ms(340)) == [InputEvent(time: ms(340), kind: .move(x: 20, y: 20))])
    }

    @Test func crossingTheEdgeIsCoalescedLikeAnyMove() {
        var tracker = area()
        var out: [InputEvent] = []
        // One second of a 1000 Hz mouse going back and forth across the right edge.
        for step in Int64(0)...1000 {
            out += tracker.take(.move(x: step.isMultiple(of: 2) ? 99.5 : 100.5, y: 25), at: ms(step))
            out += tracker.tick(at: ms(step), pointer: nil)
        }
        out += tracker.tick(at: ms(2000), pointer: nil)
        #expect(out.count <= 1000 / 16 + 3)
        #expect(out.allSatisfy { if case .move(let x, _) = $0.kind { (-1...100).contains(x) } else { false } })
    }

    @Test func comingBackPlacesThePointerBeforeAScroll() {
        var tracker = area()
        #expect(tracker.take(.move(x: 10, y: 10), at: ms(0)).count == 1)
        #expect(tracker.take(.move(x: 300, y: 10), at: ms(20)).count == 1)
        #expect(tracker.take(.move(x: 40, y: 10), at: ms(25)).isEmpty)
        // The scroll could go now, but the move back inside is not due yet, so both wait.
        #expect(tracker.take(.scroll(dx: 0, dy: -2, x: 40, y: 10), at: ms(26)).isEmpty)
        #expect(tracker.tick(at: ms(30), pointer: nil).isEmpty)
        #expect(
            tracker.tick(at: ms(36), pointer: nil) == [
                InputEvent(time: ms(25), kind: .move(x: 40, y: 10)),
                InputEvent(time: ms(26), kind: .scroll(dx: 0, dy: -2)),
            ])
        // Coming back by a scroll alone: the move comes first, at the same time.
        #expect(tracker.take(.move(x: 300, y: 10), at: ms(60)).count == 1)
        #expect(tracker.take(.scroll(dx: 0, dy: 1, x: 45, y: 10), at: ms(100)).isEmpty)
        let back = tracker.tick(at: ms(120), pointer: nil)
        #expect(back.map(\.kind) == [.move(x: 45, y: 10), .scroll(dx: 0, dy: 1)])
    }

    @Test func aPressInsideBeforeTheWayOutHasGoneIsWhereThePointerIs() {
        var tracker = area()
        #expect(tracker.take(.move(x: 10, y: 10), at: ms(0)).count == 1)
        // The way out is held, then a click inside with no move before it.
        #expect(tracker.take(.move(x: 300, y: 10), at: ms(5)).isEmpty)
        #expect(
            tracker.take(.press(.left, x: 40, y: 20), at: ms(8)) == [
                InputEvent(time: ms(8), kind: .move(x: 40, y: 20)),
                InputEvent(time: ms(8), kind: .press(.left, x: 40, y: 20)),
            ])
        #expect(tracker.tick(at: ms(100), pointer: nil).isEmpty)
    }

    @Test func aScrollInsideBeforeTheWayOutHasGoneLeavesThePointerInside() {
        var tracker = area()
        #expect(tracker.take(.move(x: 10, y: 10), at: ms(0)).count == 1)
        #expect(tracker.take(.move(x: 300, y: 10), at: ms(5)).isEmpty)
        var out = tracker.take(.scroll(dx: 0, dy: 2, x: 40, y: 20), at: ms(30))
        out += tracker.tick(at: ms(100), pointer: nil)
        #expect(out.map(\.kind).contains(.scroll(dx: 0, dy: 2)))
        let moves = out.compactMap { event -> (Double, Double)? in
            if case .move(let x, let y) = event.kind { (x, y) } else { nil }
        }
        // The way out never goes, and the recording ends with the pointer where it is.
        #expect(moves.count == 1)
        #expect(moves.last.map { $0 == (40, 20) } == true)
        // Then leaving works as before.
        #expect(
            tracker.take(.move(x: 300, y: 10), at: ms(200)) == [InputEvent(time: ms(200), kind: .move(x: 100, y: 10))])
    }

    @Test func aWayBackThatHasNotGoneIsDroppedWhenThePointerLeavesAgain() {
        var tracker = area()
        #expect(tracker.take(.move(x: 10, y: 10), at: ms(0)).count == 1)
        #expect(tracker.take(.move(x: 300, y: 10), at: ms(20)).count == 1)
        #expect(tracker.take(.move(x: 40, y: 10), at: ms(25)).isEmpty)
        #expect(tracker.take(.move(x: 50, y: 300), at: ms(30)).isEmpty)
        #expect(tracker.tick(at: ms(100), pointer: nil).isEmpty)
    }

    @Test func aPointerThatStartsOutsideIsPlacedAtTheEdge() {
        var tracker = area()
        #expect(tracker.take(.move(x: -800, y: 30), at: nil).isEmpty)
        #expect(
            tracker.tick(at: ms(1), pointer: (x: -900, y: 30)) == [InputEvent(time: .zero, kind: .move(x: -1, y: 30))])
        #expect(tracker.take(.move(x: -700, y: 20), at: ms(30)).isEmpty)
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
        // A scroll first still places the pointer, where the scroll was.
        #expect(
            tracker.take(.scroll(dx: 0, dy: -3, x: 5, y: 5), at: ms(0)) == [
                InputEvent(time: .zero, kind: .move(x: 5, y: 5)),
                InputEvent(time: ms(0), kind: .scroll(dx: 0, dy: -3)),
            ])
        #expect(tracker.take(.scroll(dx: 0, dy: -2, x: 5, y: 5), at: ms(4)).isEmpty)
        #expect(tracker.take(.scroll(dx: 1, dy: -2, x: 5, y: 5), at: ms(8)).isEmpty)
        #expect(tracker.tick(at: ms(12), pointer: nil).isEmpty)
        #expect(tracker.tick(at: ms(16), pointer: nil) == [InputEvent(time: ms(8), kind: .scroll(dx: 1, dy: -4))])
        // A scroll of nothing is nothing.
        #expect(tracker.take(.scroll(dx: 0, dy: 0, x: 5, y: 5), at: ms(60)).isEmpty)
        #expect(tracker.tick(at: ms(90), pointer: nil).isEmpty)
        // Scrolls held in one frame that cancel out send nothing, and the next one is its own amount.
        #expect(tracker.take(.scroll(dx: 0, dy: -3, x: 5, y: 5), at: ms(100)).count == 1)
        #expect(tracker.take(.scroll(dx: 0, dy: -2, x: 5, y: 5), at: ms(102)).isEmpty)
        #expect(tracker.take(.scroll(dx: 0, dy: 2, x: 5, y: 5), at: ms(104)).isEmpty)
        #expect(tracker.tick(at: ms(120), pointer: nil).isEmpty)
        #expect(
            tracker.take(.scroll(dx: 0, dy: 1, x: 5, y: 5), at: ms(121)) == [
                InputEvent(time: ms(121), kind: .scroll(dx: 0, dy: 1))
            ])
    }

    @Test func movingWhileScrollingSendsOneOfEachAFrame() {
        var tracker = tracker()
        var out: [InputEvent] = []
        // One second of a 1000 Hz mouse that moves and scrolls at once.
        for step in Int64(0)...1000 {
            out += tracker.take(.move(x: Double(step), y: 0), at: ms(step))
            out += tracker.take(.scroll(dx: 0, dy: -1, x: Double(step), y: 0), at: ms(step))
            out += tracker.tick(at: ms(step), pointer: nil)
        }
        out += tracker.tick(at: ms(2000), pointer: nil)
        let moves = out.filter { if case .move = $0.kind { true } else { false } }
        let scrolls = out.compactMap { if case .scroll(_, let dy) = $0.kind { dy } else { nil } }
        #expect(moves.count <= 1000 / 16 + 2)
        #expect(scrolls.count <= 1000 / 16 + 2)
        // No scrolling is lost, and the pointer ends where it stopped.
        #expect(scrolls.reduce(0, +) == -1001)
        #expect(moves.last == InputEvent(time: ms(1000), kind: .move(x: 1000, y: 0)))
        #expect(zip(out, out.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    @Test func aPressSendsTheHeldMoveAndScrollInTimeOrder() {
        var tracker = tracker()
        #expect(tracker.take(.move(x: 1, y: 1), at: ms(0)).count == 1)
        #expect(tracker.take(.scroll(dx: 0, dy: -1, x: 1, y: 1), at: ms(1)).count == 1)
        #expect(tracker.take(.scroll(dx: 0, dy: -1, x: 1, y: 1), at: ms(3)).isEmpty)
        #expect(tracker.take(.move(x: 2, y: 1), at: ms(4)).isEmpty)
        #expect(
            tracker.take(.press(.left, x: 2, y: 1), at: ms(9)) == [
                InputEvent(time: ms(3), kind: .scroll(dx: 0, dy: -1)),
                InputEvent(time: ms(4), kind: .move(x: 2, y: 1)),
                InputEvent(time: ms(9), kind: .press(.left, x: 2, y: 1)),
            ])
    }

    @Test func aHeldScrollNeverGoesOutBeforeAMoveSentSince() {
        var tracker = tracker()
        var out = tracker.take(.move(x: 10, y: 10), at: ms(0))
        out += tracker.take(.scroll(dx: 0, dy: 1, x: 10, y: 10), at: ms(2))
        out += tracker.take(.scroll(dx: 0, dy: 1, x: 10, y: 10), at: ms(10))
        out += tracker.take(.move(x: 20, y: 10), at: ms(20))
        out += tracker.tick(at: ms(20), pointer: nil)
        // The events file leaves out an event earlier than the one before it.
        #expect(out.map(\.time) == [ms(0), ms(2), ms(20), ms(20)])
        #expect(out.last?.kind == .scroll(dx: 0, dy: 1))
    }

    @Test func aScrollHeldInsideGoesBeforeTheWayOut() {
        var tracker = area()
        var out = tracker.take(.move(x: 10, y: 10), at: ms(0))
        out += tracker.take(.scroll(dx: 0, dy: 1, x: 10, y: 10), at: ms(1))
        out += tracker.take(.scroll(dx: 0, dy: 1, x: 10, y: 10), at: ms(5))
        out += tracker.take(.move(x: 300, y: 10), at: ms(20))
        out += tracker.tick(at: ms(100), pointer: nil)
        #expect(
            out.map(\.kind) == [
                .move(x: 10, y: 10), .scroll(dx: 0, dy: 1), .scroll(dx: 0, dy: 1), .move(x: 100, y: 10),
            ])
        #expect(out.map(\.time) == [ms(0), ms(1), ms(5), ms(20)])
    }

    @Test func timesThatCannotBeSubtractedDoNotTrap() {
        var tracker = tracker(interval: MediaTime(nanoseconds: .max))
        _ = tracker.take(.move(x: 1, y: 1), at: MediaTime(nanoseconds: .max))
        _ = tracker.take(.move(x: 2, y: 1), at: .zero)
        _ = tracker.tick(at: MediaTime(nanoseconds: .max), pointer: nil)
        var negative = PointerTracker(
            mapping: .init(originX: 0, originY: 0, scale: 1, width: 1e5, height: 1e5), interval: ms(-5))
        #expect(negative.interval == .zero)
        #expect(negative.take(.move(x: 1, y: 1), at: ms(1)).count == 1)
    }
}

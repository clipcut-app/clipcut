import ClipCutCore
import Testing

@testable import ClipCutCapture

/// The pointer read a few times a frame, mixed with clicks and scrolls heard as they happen.
@Suite struct PointerFeedTests {
    typealias Heard = PointerFeed.Heard

    static let interval = MediaTime(nanoseconds: 16_666_666)
    static let rest = (x: 10.0, y: 20.0)

    func feed(width: Double = 1e5, height: Double = 1e5) -> PointerFeed {
        PointerFeed(
            tracker: PointerTracker(
                mapping: .init(originX: 0, originY: 0, scale: 1, width: width, height: height),
                interval: Self.interval))
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }

    func press(_ time: MediaTime?, _ button: InputEvent.MouseButton = .left) -> Heard {
        Heard(input: .press(button, x: Self.rest.x, y: Self.rest.y), time: time)
    }

    func release(_ time: MediaTime?, _ button: InputEvent.MouseButton = .left) -> Heard {
        Heard(input: .release(button, x: Self.rest.x, y: Self.rest.y), time: time)
    }

    func pressed(_ time: MediaTime, _ button: InputEvent.MouseButton = .left) -> InputEvent {
        InputEvent(time: time, kind: .press(button, x: Self.rest.x, y: Self.rest.y))
    }

    func released(_ time: MediaTime, _ button: InputEvent.MouseButton = .left) -> InputEvent {
        InputEvent(time: time, kind: .release(button, x: Self.rest.x, y: Self.rest.y))
    }

    /// A feed with the pointer at rest from the first frame.
    func resting() -> PointerFeed {
        var feed = feed()
        #expect(
            feed.tick(heard: [], pointer: Self.rest, buttons: [], at: .zero) == [
                InputEvent(time: .zero, kind: .move(x: 10, y: 20))
            ])
        return feed
    }

    @Test func aClickThatIsOnlyReadIsRecorded() {
        var feed = resting()
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(6)) == [pressed(ms(6))])
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(12)).isEmpty)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(18)) == [released(ms(18))])
    }

    @Test func aClickShorterThanTheTimeBetweenReadsIsRecorded() {
        var feed = resting()
        #expect(
            feed.tick(heard: [press(ms(2)), release(ms(4))], pointer: Self.rest, buttons: [], at: ms(6)) == [
                pressed(ms(2)), released(ms(4)),
            ])
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(12)).isEmpty)
    }

    @Test func aClickBothHeardAndReadIsRecordedOnce() {
        var feed = resting()
        // Heard first.
        #expect(
            feed.tick(heard: [press(ms(5))], pointer: Self.rest, buttons: [.left], at: ms(6)) == [pressed(ms(5))])
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(12)).isEmpty)
        #expect(
            feed.tick(heard: [release(ms(17))], pointer: Self.rest, buttons: [], at: ms(18)) == [released(ms(17))])
        // Read first, and heard by the next read.
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(24)) == [pressed(ms(24))])
        #expect(feed.tick(heard: [press(ms(23))], pointer: Self.rest, buttons: [.left], at: ms(30)).isEmpty)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(36)) == [released(ms(36))])
        #expect(feed.tick(heard: [release(ms(35))], pointer: Self.rest, buttons: [], at: ms(42)).isEmpty)
    }

    /// The main thread was busy for the whole click, so both halves are heard after it is over.
    @Test func aClickHeardLongAfterItWasReadIsRecordedOnce() {
        var feed = resting()
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(6)).count == 1)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(90)).count == 1)
        #expect(
            feed.tick(heard: [press(ms(4)), release(ms(88))], pointer: Self.rest, buttons: [], at: ms(2_000))
                .isEmpty)
        // A click after it is a new one.
        #expect(
            feed.tick(heard: [press(ms(2_100)), release(ms(2_103))], pointer: Self.rest, buttons: [], at: ms(2_106))
                == [pressed(ms(2_100)), released(ms(2_103))])
    }

    /// A click read but never heard, as while a menu is open, does not hide a later one.
    @Test func aClickNeverHeardDoesNotHideALaterOne() {
        var feed = resting()
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(6)).count == 1)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(12)).count == 1)
        #expect(
            feed.tick(heard: [press(ms(100)), release(ms(103))], pointer: Self.rest, buttons: [], at: ms(106))
                == [pressed(ms(100)), released(ms(103))])
    }

    /// Input whose own time cannot be used is timed when it is heard, after it was read.
    @Test func aClickWithNoTimeOfItsOwnIsRecordedOnce() {
        var feed = resting()
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(6)) == [pressed(ms(6))])
        var late = press(ms(9))
        late.slack = PointerFeed.untimedSlack
        #expect(feed.tick(heard: [late], pointer: Self.rest, buttons: [.left], at: ms(12)).isEmpty)
    }

    /// Scrolls heard all at once, after the main thread was busy, keep their own times.
    @Test func scrollsHeardLateKeepTheirTimes() {
        var feed = resting()
        let late = (1...20).map { step in
            Heard(input: .scroll(dx: 0, dy: -1, x: 10, y: 20), time: ms(Int64(step) * 20))
        }
        let out = feed.tick(heard: late, pointer: Self.rest, buttons: [], at: ms(500))
        #expect(out == late.map { InputEvent(time: $0.time ?? .zero, kind: .scroll(dx: 0, dy: -1)) })
    }

    /// Clicked in one place before the first frame, and moved on from there.
    @Test func theRecordingStartsWhereThePointerWasLastRead() {
        var feed = feed()
        #expect(feed.tick(heard: [press(nil), release(nil)], pointer: Self.rest, buttons: [], at: nil).isEmpty)
        #expect(feed.tick(heard: [], pointer: (x: 70, y: 80), buttons: [], at: nil).isEmpty)
        #expect(
            feed.tick(heard: [], pointer: (x: 70, y: 80), buttons: [], at: ms(3)) == [
                InputEvent(time: .zero, kind: .move(x: 70, y: 80))
            ])
    }

    /// The button can change again between being heard and being read. The change waits to be
    /// heard, or for the next read, so it is not taken for a second click.
    @Test func aButtonJustHeardIsNotReadAtTheSameTime() {
        var feed = resting()
        #expect(feed.tick(heard: [press(ms(5))], pointer: Self.rest, buttons: [], at: ms(6)) == [pressed(ms(5))])
        #expect(
            feed.tick(heard: [release(ms(7))], pointer: Self.rest, buttons: [], at: ms(12)) == [released(ms(7))])
        // Never heard: the next read releases it.
        #expect(feed.tick(heard: [press(ms(17))], pointer: Self.rest, buttons: [], at: ms(18)).count == 1)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(24)) == [released(ms(24))])
    }

    @Test func aButtonDownAtTheFirstFrameIsPressedThere() {
        var feed = feed()
        #expect(feed.tick(heard: [press(nil)], pointer: Self.rest, buttons: [.right], at: nil).isEmpty)
        #expect(
            feed.tick(heard: [], pointer: Self.rest, buttons: [.right], at: ms(3)) == [
                InputEvent(time: .zero, kind: .move(x: 10, y: 20)), pressed(ms(3), .right),
            ])
        // One let go before the first frame was never pressed in the recording.
        var other = self.feed()
        #expect(other.tick(heard: [press(nil)], pointer: Self.rest, buttons: [.left], at: nil).isEmpty)
        #expect(
            other.tick(heard: [release(ms(1))], pointer: Self.rest, buttons: [], at: ms(3)) == [
                InputEvent(time: .zero, kind: .move(x: 10, y: 20))
            ])
    }

    @Test func buttonsAreFollowedApart() {
        var feed = resting()
        #expect(
            feed.tick(heard: [press(ms(5), .right)], pointer: Self.rest, buttons: [.left, .right], at: ms(6)) == [
                pressed(ms(5), .right), pressed(ms(6)),
            ])
        #expect(
            feed.tick(heard: [press(ms(7))], pointer: Self.rest, buttons: [.left], at: ms(12)) == [
                released(ms(12), .right)
            ])
    }

    @Test func clicksOutsideTheAreaAreNotRecorded() {
        var feed = feed(width: 100, height: 100)
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: .zero).count == 1)
        #expect(
            feed.tick(heard: [], pointer: (x: 400, y: 20), buttons: [.left], at: ms(20)) == [
                InputEvent(time: ms(20), kind: .move(x: 100, y: 20))
            ])
        // Dragged in with the button down: no press, since it was pressed outside.
        #expect(
            feed.tick(heard: [], pointer: Self.rest, buttons: [.left], at: ms(40)) == [
                InputEvent(time: ms(40), kind: .move(x: 10, y: 20))
            ])
        // Let go inside, so the release is recorded.
        #expect(feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(46)) == [released(ms(46))])
    }

    /// A second of a moving pointer read every 0.35 of a frame, a little early or late, while
    /// a wheel scrolls 250 times a second and is heard in between.
    @Test func oneMoveAndOneScrollAFrameWhileBothGoOn() {
        var feed = feed()
        var out: [InputEvent] = []
        let period = Self.interval.nanoseconds / 20 * 7
        let rounds = 1_000_000_000 / period
        var wheel: Int64 = 0
        for round in 0...rounds {
            // Up to 0.3 ms off, never the same way twice in a row.
            let time = MediaTime(nanoseconds: max(0, round * period + [0, 300_000, -300_000, 150_000][Int(round % 4)]))
            var heard: [Heard] = []
            while wheel * 4_000_000 < time.nanoseconds {
                heard.append(
                    Heard(
                        input: .scroll(dx: 0, dy: -1, x: Double(round), y: 0),
                        time: MediaTime(nanoseconds: wheel * 4_000_000)))
                wheel += 1
            }
            out += feed.tick(heard: heard, pointer: (x: Double(round), y: 0), buttons: [], at: time)
        }
        var moves: [MediaTime] = []
        var scrolls: [MediaTime] = []
        for event in out {
            if case .move = event.kind { moves.append(event.time) }
            if case .scroll = event.kind { scrolls.append(event.time) }
        }
        #expect(moves.count <= 61 && moves.count >= 55, "\(moves.count) moves")
        #expect(scrolls.count <= 61 && scrolls.count >= 40, "\(scrolls.count) scrolls")
        #expect(zip(out, out.dropFirst()).allSatisfy { $0.time <= $1.time })
        // No move waits for a fourth read.
        let longest = zip(moves, moves.dropFirst()).map { $1.nanoseconds - $0.nanoseconds }.max() ?? 0
        #expect(longest < 20_000_000, "\(longest) ns between two moves")
    }

    /// A pointer that stops while its last move is held back got there when it was first seen.
    @Test func aHeldMoveKeepsTheTimeItWasMadeAt() {
        var feed = resting()
        #expect(feed.tick(heard: [], pointer: (x: 11, y: 20), buttons: [], at: ms(17)).count == 1)
        #expect(feed.tick(heard: [], pointer: (x: 12, y: 20), buttons: [], at: ms(23)).isEmpty)
        #expect(feed.tick(heard: [], pointer: (x: 12, y: 20), buttons: [], at: ms(29)).isEmpty)
        #expect(
            feed.tick(heard: [], pointer: (x: 12, y: 20), buttons: [], at: ms(35)) == [
                InputEvent(time: ms(23), kind: .move(x: 12, y: 20))
            ])
        #expect(feed.tick(heard: [], pointer: (x: 12, y: 20), buttons: [], at: ms(60)).isEmpty)
    }

    /// The recorded window moved away from under a pointer that is still.
    @Test func aWindowThatMovesTakesTheStillPointerWithIt() {
        var feed = resting()
        feed.tracker.mapping.originX = -5
        #expect(
            feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(20)) == [
                InputEvent(time: ms(20), kind: .move(x: 15, y: 20))
            ])
    }

    /// The main thread was busy while the recorded window moved, so the click is heard after.
    @Test func aClickHeardLateIsPlacedWhereTheWindowWasAtTheTime() {
        var feed = feed(width: 100, height: 100)
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: .zero)
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(100))
        // The pointer is outside the window's new place, and was inside the old one.
        feed.tracker.mapping.originX = 500
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(200))
        let events = feed.tick(
            heard: [press(ms(50)), release(ms(60))], pointer: Self.rest, buttons: [], at: ms(300))
        #expect(
            events.map(\.kind).filter { if case .move = $0 { false } else { true } } == [
                .press(.left, x: 10, y: 20), .release(.left, x: 10, y: 20),
            ])
        #expect(feed.tracker.mapping.originX == 500)
    }

    @Test func aClickThatWasBesideTheWindowIsLeftOutWhereverTheWindowIsNow() {
        var feed = feed(width: 100, height: 100)
        feed.tracker.mapping.originX = 500
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: .zero)
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(100))
        feed.tracker.mapping.originX = 0
        _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(200))
        #expect(
            feed.tick(heard: [press(ms(50)), release(ms(60))], pointer: Self.rest, buttons: [], at: ms(300))
                .isEmpty)
        // One made since the window came here counts.
        #expect(
            feed.tick(heard: [press(ms(350)), release(ms(360))], pointer: Self.rest, buttons: [], at: ms(400)) == [
                pressed(ms(350)), released(ms(360)),
            ])
    }

    /// A click can minimise, close or move the window it is on. The window's place is read
    /// every 100 ms, so the next reading has it where the click sent it.
    @Test(arguments: [105, 400]) func aClickThatMovesTheWindowIsPlacedWhereTheWindowWas(heardAt: Int64) {
        for clickedAt in stride(from: Int64(1), through: 93, by: 4) {
            var feed = feed(width: 100, height: 100)
            // Read about every 6 ms, as a recording does.
            for time in stride(from: Int64(0), to: 100, by: 6) {
                _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(time))
            }
            // The next reading of the window finds it elsewhere.
            feed.tracker.mapping.originX = 500
            for time in stride(from: Int64(100), to: heardAt, by: 6) {
                _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(time))
            }
            let events = feed.tick(
                heard: [press(ms(clickedAt)), release(ms(clickedAt + 2))], pointer: Self.rest, buttons: [],
                at: ms(heardAt))
            // Not their times: events stay in order, so these come after the pointer's moves.
            let clicks = events.map(\.kind).filter { if case .move = $0 { false } else { true } }
            #expect(
                clicks == [.press(.left, x: 10, y: 20), .release(.left, x: 10, y: 20)], "clicked at \(clickedAt) ms")
        }
    }

    /// Made since the last read, it is placed as the window is read now, as the pointer is.
    @Test func aClickHeardOnTimeIsPlacedWhereTheWindowIsNow() {
        var feed = resting()
        feed.tracker.mapping.originX = -5
        let events = feed.tick(heard: [press(ms(2))], pointer: Self.rest, buttons: [.left], at: ms(6))
        #expect(events.contains(InputEvent(time: ms(2), kind: .press(.left, x: 15, y: 20))))
    }

    @Test func aClickOlderThanEveryPlaceKeptUsesTheOldest() {
        var feed = resting()
        // Moves one point each time.
        for step in 1...200 {
            feed.tracker.mapping.originX = -Double(step)
            _ = feed.tick(heard: [], pointer: Self.rest, buttons: [], at: ms(100 * Int64(step)))
        }
        let events = feed.tick(heard: [press(ms(150))], pointer: Self.rest, buttons: [.left], at: ms(20_050))
        let presses = events.compactMap { event -> Double? in
            if case .press(_, let x, _) = event.kind { x } else { nil }
        }
        #expect(presses == [10 + Double(200 - PointerFeed.mostPlaces + 1)])
    }
}

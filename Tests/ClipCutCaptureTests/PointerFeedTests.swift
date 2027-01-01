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

    static func isClick(_ event: InputEvent) -> Bool {
        switch event.kind {
        case .press, .release: true
        default: false
        }
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }
    func us(_ value: Int64) -> MediaTime { MediaTime(nanoseconds: value * 1_000) }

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

    typealias Counts = PointerFeed.PerButton<UInt32>

    func counts(left: UInt32 = 0, right: UInt32 = 0) -> Counts {
        var counts = Counts(1_000)
        counts.left += left
        counts.right += right
        return counts
    }

    /// The same, with the system's counts read from the start.
    func restingAndCounting() -> PointerFeed {
        var feed = feed()
        #expect(feed.tick(heard: [], counts: counts(), pointer: Self.rest, buttons: [], at: .zero).count == 1)
        return feed
    }

    /// The presses and releases of reads at `times`, with nothing heard and the pointer at rest.
    func clicks(
        _ feed: inout PointerFeed, _ counts: Counts, _ buttons: Set<InputEvent.MouseButton> = [], at times: [Int64]
    ) -> [InputEvent] {
        times.flatMap { feed.tick(heard: [], counts: counts, pointer: Self.rest, buttons: buttons, at: ms($0)) }
    }

    @Test func aShortClickThatIsNeverHeardIsRecordedWhereItWasCounted() {
        var feed = restingAndCounting()
        let away = (x: 50.0, y: 20.0)
        #expect(clicks(&feed, counts(right: 1), at: [6]).isEmpty)
        // The pointer moves on while the click is waited for.
        var out: [InputEvent] = []
        for time in stride(from: Int64(12), through: 36, by: 6) {
            out += feed.tick(heard: [], counts: counts(right: 1), pointer: away, buttons: [], at: ms(time))
        }
        // The move waited too, so the cursor doesn't go back for the click.
        #expect(
            out == [
                pressed(ms(6), .right), released(ms(6), .right), InputEvent(time: ms(36), kind: .move(x: 50, y: 20)),
            ])
        // Heard after all, long after.
        #expect(
            feed.tick(
                heard: [press(ms(3), .right), release(ms(10), .right)], counts: counts(right: 1), pointer: away,
                buttons: [], at: ms(2_000)
            ).isEmpty)
    }

    /// The exact place and time are worth a short wait.
    @Test(arguments: [6, 12, 30]) func aCountedClickThatIsHeardSoonIsRecordedAsHeard(heardAt: Int64) {
        var feed = restingAndCounting()
        #expect(clicks(&feed, counts(left: 1), at: Array(stride(from: 6, to: heardAt, by: 6))).isEmpty)
        let heard = [
            Heard(input: .press(.left, x: 14, y: 20), time: ms(3)),
            Heard(input: .release(.left, x: 15, y: 20), time: ms(5)),
        ]
        let out = feed.tick(heard: heard, counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(heardAt))
        #expect(out.contains(InputEvent(time: ms(3), kind: .press(.left, x: 14, y: 20))))
        #expect(out.contains(InputEvent(time: ms(5), kind: .release(.left, x: 15, y: 20))))
        #expect(
            clicks(&feed, counts(left: 1), at: [40, 60, 80]).allSatisfy {
                if case .move = $0.kind { true } else { false }
            })
    }

    /// The app that posted it gave it no time that can be true, so only when it was heard is known.
    @Test func aCountedClickThatIsHeardWithNoTimeIsRecordedOnce() {
        var feed = restingAndCounting()
        #expect(clicks(&feed, counts(left: 1), at: [6, 12]).isEmpty)
        let heard = [
            Heard(input: .press(.left, x: 10, y: 20), time: ms(17), slack: PointerFeed.untimedSlack),
            Heard(input: .release(.left, x: 10, y: 20), time: ms(17), slack: PointerFeed.untimedSlack),
        ]
        #expect(
            feed.tick(heard: heard, counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(18)) == [
                pressed(ms(17)), released(ms(17)),
            ])
        #expect(clicks(&feed, counts(left: 1), at: [24, 40, 60]).isEmpty)
    }

    /// The window is gone by the read that counts the click.
    @Test func aShortClickThatClosesTheWindowIsPlacedWhereTheWindowWas() {
        var feed = restingAndCounting()
        feed.tracker.mapping.visible = (0, 0)
        #expect(clicks(&feed, counts(left: 1), at: [6, 12, 18, 40]).prefix(2) == [pressed(ms(6)), released(ms(6))])
    }

    /// A read can come right after a late one, before the button reads as down or the count tells.
    @Test func theCountAndTheButtonsMayDisagreeForAWhile() {
        var feed = restingAndCounting()
        #expect(clicks(&feed, counts(left: 1), at: [6, 7]).isEmpty)
        #expect(clicks(&feed, counts(left: 1), [.left], at: [12, 18, 40, 60]) == [pressed(ms(12))])
        #expect(clicks(&feed, counts(left: 1), at: [66]) == [released(ms(66))])
        #expect(clicks(&feed, counts(left: 1), [.left], at: [100, 101, 102]) == [pressed(ms(100))])
        #expect(clicks(&feed, counts(left: 2), [.left], at: [108, 114, 150]).isEmpty)
        #expect(clicks(&feed, counts(left: 2), at: [156, 200]) == [released(ms(156))])
    }

    /// Let go and pressed again between two reads, so it reads as down all along.
    @Test func aSecondPressBetweenTwoReadsIsRecorded() {
        var feed = restingAndCounting()
        #expect(clicks(&feed, counts(left: 1), [.left], at: [6, 40]) == [pressed(ms(6))])
        #expect(
            clicks(&feed, counts(left: 2), [.left], at: [46, 52, 80]) == [released(ms(46)), pressed(ms(46))])
        #expect(clicks(&feed, counts(left: 2), at: [86, 120]) == [released(ms(86))])
    }

    /// The same, with only the release heard at first.
    @Test func aSecondPressWhoseReleaseIsHeardFirstIsRecordedOnce() {
        for releaseHeardAt in [12, 36] as [Int64] {
            var feed = restingAndCounting()
            #expect(clicks(&feed, counts(left: 1), [.left], at: [-6, 1]) == [pressed(ms(1))])
            var out = clicks(&feed, counts(left: 2), [.left], at: Array(stride(from: 6, to: releaseHeardAt, by: 6)))
            out += feed.tick(
                heard: [release(ms(4))], counts: counts(left: 2), pointer: Self.rest, buttons: [.left],
                at: ms(releaseHeardAt))
            out += feed.tick(
                heard: [press(ms(5))], counts: counts(left: 2), pointer: Self.rest, buttons: [.left],
                at: ms(releaseHeardAt + 6))
            out += clicks(&feed, counts(left: 2), [.left], at: [60, 90])
            let kinds = out.map(\.kind)
            #expect(kinds == [.release(.left, x: 10, y: 20), .press(.left, x: 10, y: 20)], "at \(releaseHeardAt)")
        }
    }

    /// A right click that is counted during a drag, and never heard. What comes next is
    /// recorded after it, so the cursor never goes back to the click.
    @Test(arguments: [true, false]) func nothingIsRecordedBeforeAnOlderClickOfAnotherButton(isHeard: Bool) {
        var feed = restingAndCounting()
        var out = feed.tick(heard: [], counts: counts(left: 1), pointer: Self.rest, buttons: [.left], at: ms(6))
        out += feed.tick(
            heard: [], counts: counts(left: 1, right: 1), pointer: Self.rest, buttons: [.left], at: ms(12))
        let far = (x: 50.0, y: 20.0)
        let up = Heard(input: .release(.left, x: far.x, y: far.y), time: ms(17))
        for time in [18, 24, 30, 36, 42] as [Int64] {
            out += feed.tick(
                heard: isHeard && time == 18 ? [up] : [], counts: counts(left: 1, right: 1), pointer: far, buttons: [],
                at: ms(time))
        }
        #expect(
            out.filter(Self.isClick) == [
                pressed(ms(6)), pressed(ms(12), .right), released(ms(12), .right),
                InputEvent(time: ms(isHeard ? 17 : 18), kind: .release(.left, x: far.x, y: far.y)),
            ])
        // Once it is at the far place it stays there.
        let places = out.compactMap { event -> Double? in if case .move(let x, _) = event.kind { x } else { nil } }
        #expect(places == places.sorted())
    }

    @Test func aScrollIsRecordedAfterAnOlderClickThatWasMissed() {
        var feed = restingAndCounting()
        var out = feed.tick(heard: [], counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(6))
        let scroll = Heard(input: .scroll(dx: 0, dy: -7, x: 10, y: 20), time: ms(11))
        out += feed.tick(heard: [scroll], counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(12))
        out += feed.tick(heard: [], counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(60))
        #expect(
            out.filter { if case .move = $0.kind { false } else { true } } == [
                pressed(ms(6)), released(ms(6)), InputEvent(time: ms(11), kind: .scroll(dx: 0, dy: -7)),
            ])
    }

    @Test func missedClicksOfTwoButtonsAreRecordedInTheOrderTheyWereCounted() {
        var feed = restingAndCounting()
        var out = feed.tick(heard: [], counts: counts(right: 1), pointer: Self.rest, buttons: [], at: ms(6))
        out += feed.tick(heard: [], counts: counts(left: 1, right: 1), pointer: Self.rest, buttons: [], at: ms(12))
        out += feed.tick(heard: [], counts: counts(left: 1, right: 1), pointer: Self.rest, buttons: [], at: ms(60))
        #expect(
            out.filter(Self.isClick) == [
                pressed(ms(6), .right), released(ms(6), .right), pressed(ms(12)), released(ms(12)),
            ])
    }

    /// Every button past the second reads as the same one.
    @Test func anotherExtraButtonPressedWhileOneIsDownIsNotRecorded() {
        for isHeard in [true, false] {
            var feed = restingAndCounting()
            var counts = counts()
            counts.other += 1
            #expect(clicks(&feed, counts, [.other], at: [6, 40]) == [pressed(ms(6), .other)])
            counts.other += 1
            let heard = isHeard ? [press(ms(45), .other)] : []
            #expect(
                feed.tick(heard: heard, counts: counts, pointer: Self.rest, buttons: [.other], at: ms(46)).isEmpty)
            #expect(clicks(&feed, counts, [.other], at: [52, 80, 120]).isEmpty)
            #expect(clicks(&feed, counts, at: [126, 160]) == [released(ms(126), .other)])
        }
    }

    @Test func onlyCountsSinceTheFirstFrameAreClicks() {
        var feed = feed()
        #expect(feed.tick(heard: [], counts: counts(), pointer: Self.rest, buttons: [], at: nil).isEmpty)
        #expect(feed.tick(heard: [], counts: counts(left: 3), pointer: Self.rest, buttons: [], at: nil).isEmpty)
        #expect(
            feed.tick(heard: [], counts: counts(left: 4), pointer: Self.rest, buttons: [], at: .zero).count == 1)
        // A count that began anew, or jumped, says nothing.
        for (step, count) in [Counts(0), Counts(500), Counts(.max), counts()].enumerated() {
            let start = Int64(step + 1) * 100
            #expect(clicks(&feed, count, at: [start, start + 50]).isEmpty)
        }
        // Past the largest count it starts over at zero.
        #expect(clicks(&feed, Counts(.max), at: [600]).isEmpty)
        #expect(clicks(&feed, Counts(0), at: [606, 640]).count == 6)
    }

    @Test func aButtonPressedAsTheFirstFrameComesIsPressedOnce() {
        var feed = feed()
        #expect(feed.tick(heard: [], counts: counts(), pointer: Self.rest, buttons: [], at: nil).isEmpty)
        #expect(feed.tick(heard: [], counts: counts(), pointer: Self.rest, buttons: [.left], at: .zero).count == 2)
        #expect(clicks(&feed, counts(left: 1), [.left], at: [6, 12, 40, 80]).isEmpty)
    }

    /// The pointer's position can't be read when a click is heard.
    @Test func aClickHeardWithoutAPositionIsRecordedOnce() {
        var feed = restingAndCounting()
        #expect(
            feed.tick(
                heard: [press(ms(3)), release(ms(5))], counts: counts(left: 1), pointer: nil, buttons: [], at: ms(6))
                == [pressed(ms(3)), released(ms(5))])
        #expect(clicks(&feed, counts(left: 1), at: [12, 18, 50, 90]).isEmpty)
    }

    /// Made while the pointer crossed the edge, it is recorded only if it is heard, late or not,
    /// which tells the side it was on.
    @Test(arguments: [true, false]) func aShortClickAtTheEdgeIsRecordedOnlyIfItIsHeardInside(isLeaving: Bool) {
        let outside = (x: 400.0, y: 20.0)
        func isClick(_ event: InputEvent) -> Bool { if case .move = event.kind { false } else { true } }
        for clickX in [10.0, 400] {
            var feed = feed(width: 100, height: 100)
            _ = feed.tick(
                heard: [], counts: counts(), pointer: isLeaving ? Self.rest : outside, buttons: [], at: .zero)
            let pointer = isLeaving ? outside : Self.rest
            for time in [6, 12, 40] as [Int64] {
                let out = feed.tick(heard: [], counts: counts(left: 1), pointer: pointer, buttons: [], at: ms(time))
                #expect(!out.contains(where: isClick))
            }
            let heard = [
                Heard(input: .press(.left, x: clickX, y: 20), time: ms(3)),
                Heard(input: .release(.left, x: clickX, y: 20), time: ms(4)),
            ]
            let out = feed.tick(heard: heard, counts: counts(left: 1), pointer: pointer, buttons: [], at: ms(90))
            #expect(out.count(where: isClick) == (clickX == 10 ? 2 : 0))
        }
    }

    /// A busy system can be late to count a press that was read or heard at once.
    @Test(arguments: [6, 23, 100, 240]) func aPressCountedManyReadsLateIsRecordedOnce(late: Int64) {
        for isHeard in [true, false] {
            var feed = restingAndCounting()
            var out = feed.tick(
                heard: isHeard ? [press(ms(5))] : [], counts: counts(), pointer: Self.rest, buttons: [.left], at: ms(6))
            for time in stride(from: Int64(12), through: late + 60, by: 6) {
                let counts = counts(left: time < 6 + late ? 0 : 1)
                out += clicks(&feed, counts, time < 18 ? [.left] : [], at: [time])
            }
            #expect(out == [pressed(ms(isHeard ? 5 : 6)), released(ms(18))], "heard: \(isHeard)")
            // The next one is a click of its own, though it is only counted.
            let next = late + 72
            #expect(
                clicks(&feed, counts(left: 2), at: [next, next + 30]) == [pressed(ms(next)), released(ms(next))],
                "heard: \(isHeard)")
        }
    }

    /// The system can be late with all it tells of a click, by more than the click took. The times
    /// are those of a click that was recorded twice: heard at the read that counted it, or after.
    @Test(arguments: [0, 1, 3] as [Int64]) func aClickTheSystemIsLateToTellOfIsRecordedOnce(readsLater: Int64) {
        var feed = restingAndCounting()
        let heard = [press(us(2_176_773)), release(us(2_198_061))]
        let out = (-10...20 as ClosedRange<Int64>).flatMap { read in
            feed.tick(
                heard: read == readsLater ? heard : [], counts: counts(left: read < 0 ? 0 : 1), pointer: Self.rest,
                buttons: [], at: us(2_199_892 + read * 5_833))
        }
        #expect(out == [pressed(us(2_176_773)), released(us(2_198_061))])
    }

    /// A click at the edge that is heard after it was given up was counted before, so it must not
    /// stand for the next one.
    @Test func aClickHeardAfterItWasGivenUpDoesNotHideTheNext() {
        var feed = feed(width: 100, height: 100)
        _ = feed.tick(heard: [], counts: counts(), pointer: (x: 400, y: 20), buttons: [], at: .zero)
        #expect(clicks(&feed, counts(left: 1), at: [6, 40]).allSatisfy { !Self.isClick($0) })
        let heard = [press(ms(3)), release(ms(4))]
        _ = feed.tick(heard: heard, counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(46))
        #expect(clicks(&feed, counts(left: 2), at: [100, 130]) == [pressed(ms(100)), released(ms(100))])
    }

    /// One with no time of its own, heard after a click that was given up, waits for its own count.
    @Test func aClickWithNoTimeIsNotTakenForOneGivenUpBefore() {
        var feed = feed(width: 100, height: 100)
        _ = feed.tick(heard: [], counts: counts(), pointer: (x: 400, y: 20), buttons: [], at: .zero)
        #expect(clicks(&feed, counts(left: 1), at: [6, 40]).allSatisfy { !Self.isClick($0) })
        let heard = [press(ms(299)), release(ms(299))].map { item in
            Heard(input: item.input, time: item.time, slack: PointerFeed.untimedSlack)
        }
        #expect(
            feed.tick(heard: heard, counts: counts(left: 1), pointer: Self.rest, buttons: [], at: ms(300)) == [
                pressed(ms(299)), released(ms(299)),
            ])
        #expect(clicks(&feed, counts(left: 2), at: [306, 340]).isEmpty)
    }

    /// A button that is down at the first read is in the first count, so the next count is another
    /// click's. The same after a count that began anew.
    @Test func aPressThatIsNotWaitedForDoesNotHideTheNext() {
        var feed = feed()
        _ = feed.tick(heard: [], counts: counts(), pointer: Self.rest, buttons: [.left], at: ms(3))
        #expect(clicks(&feed, counts(), at: [12, 18]) == [released(ms(12))])
        #expect(clicks(&feed, counts(left: 1), at: [60, 90]) == [pressed(ms(60)), released(ms(60))])
        #expect(clicks(&feed, counts(left: 1), [.left], at: [120]) == [pressed(ms(120))])
        #expect(clicks(&feed, Counts(0), at: [126]) == [released(ms(126))])
        var anew = Counts(0)
        anew.left = 1
        #expect(clicks(&feed, anew, at: [180, 210]) == [pressed(ms(180)), released(ms(180))])
    }

    /// Clicks of every length, heard at once, late, or never, and counted a little late:
    /// each is recorded once, and the button is never pressed or let go twice in a row.
    /// So too while the system is behind, and tells of a click only some time after it.
    @Test(arguments: [false, true]) func everyClickIsRecordedOnceHoweverItIsNoticed(isBehind: Bool) {
        for seed in 0..<400 as Range<UInt64> {
            var random = Random(seed: seed)
            var feed = restingAndCounting()
            /// In microseconds.
            var clicks: [(down: Int64, up: Int64, heardAt: Int64?, countedAt: Int64)] = []
            /// When each reads as down and as up.
            var reads: [(down: Int64, up: Int64)] = []
            var time: Int64 = 1_000
            for _ in 0..<40 {
                // Two clicks in less than a read apart come from no device.
                time += random.next(in: 12_000...80_000)
                let held = random.next(in: 0...2) == 0 ? random.next(in: 7_000...90_000) : random.next(in: 0...6_500)
                let delay: Int64? =
                    switch random.next(in: 0...3) {
                    case 0: nil
                    case 1: random.next(in: 0...400_000)
                    default: random.next(in: 0...3_000)
                    }
                // It takes what happened in order.
                let down = max(time + (isBehind ? random.next(in: 0...60_000) : 0), reads.last?.up ?? 0)
                let up = max(time + held, down)
                reads.append((down, up))
                clicks.append((time, time + held, delay.map { up + $0 }, down + random.next(in: 0...3_000)))
                time += held
            }
            // The main thread hands events over in the order they came.
            var latest: Int64 = 0
            for index in clicks.indices {
                guard let heardAt = clicks[index].heardAt else { continue }
                latest = max(latest, heardAt)
                clicks[index].heardAt = latest
            }
            var out: [InputEvent] = []
            var last: Int64 = 0
            while last < time + 600_000 {
                // Now and then a read is late, and the next comes right after it.
                let now = last + (random.next(in: 0...9) == 0 ? random.next(in: 500...11_000) : 5_833)
                var heard: [Heard] = []
                for click in clicks {
                    guard let heardAt = click.heardAt, heardAt > last, heardAt <= now else { continue }
                    heard += [press(us(click.down)), release(us(click.up))]
                }
                let counted = clicks.count { $0.countedAt <= now }
                let isDown = reads.contains { $0.down <= now && now < $0.up }
                out += feed.tick(
                    heard: heard, counts: counts(left: UInt32(counted)), pointer: Self.rest,
                    buttons: isDown ? [.left] : [], at: us(now))
                last = now
            }
            let kinds = out.compactMap { event -> Bool? in
                switch event.kind {
                case .press: true
                case .release: false
                default: nil
                }
            }
            #expect(kinds == (0..<80).map { $0 % 2 == 0 }, "seed \(seed)")
        }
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

/// The same numbers for the same seed.
private struct Random {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next(in range: ClosedRange<Int64>) -> Int64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return range.lowerBound + Int64((mixed ^ (mixed >> 31)) % UInt64(range.upperBound - range.lowerBound + 1))
    }
}

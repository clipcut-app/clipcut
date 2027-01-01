import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineRulesTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }
    func mark(_ start: Double, _ end: Double) -> TimelineMark { TimelineMark(start: seconds(start), end: seconds(end)) }

    /// 42 s recorded, 2 s trimmed from each end, 10 s to 14 s cut: 40 s of film with the
    /// handles at 2 s and 34 s and a splice at 10 s.
    func film() -> TimelineFilm {
        TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 38), cuts: [cut(10, 14)]))
    }

    func cut(_ start: Double, _ end: Double) -> Timeline.Cut { Timeline.Cut(id: "cut-1", range: range(start, end)) }

    // MARK: Trim

    @Test func aHandleFollowsThePointerAndTrimsToTheMomentUnderIt() {
        #expect(TimelineRules.trim(.start, movedTo: seconds(5), on: film()) == range(5, 38))
        #expect(TimelineRules.trim(.end, movedTo: seconds(20), on: film()) == range(2, 24))
        // Outward gives footage back, as far as the edge of the recording.
        #expect(TimelineRules.trim(.start, movedTo: seconds(-3), on: film()) == range(0, 38))
        #expect(TimelineRules.trim(.end, movedTo: seconds(99), on: film()) == range(2, 42))
        // A handle left where it is changes nothing.
        #expect(TimelineRules.trim(.start, movedTo: seconds(2), on: film()) == nil)
        #expect(TimelineRules.trim(.end, movedTo: seconds(34), on: film()) == nil)
    }

    @Test func aHandleStopsHalfASecondFromTheOther() {
        #expect(TimelineRules.handlePosition(.start, movedTo: seconds(40), on: film()) == seconds(33.5))
        #expect(TimelineRules.handlePosition(.end, movedTo: seconds(0), on: film()) == seconds(2.5))
        #expect(TimelineRules.trim(.start, movedTo: seconds(40), on: film()) == range(37.5, 38))
        #expect(TimelineRules.trim(.end, movedTo: seconds(0), on: film()) == range(2, 2.5))
    }

    @Test func aHandleOnASpliceLeavesTheCutInTheTrimmedEnd() {
        #expect(TimelineRules.trim(.start, movedTo: seconds(10), on: film()) == range(14, 38))
        #expect(TimelineRules.trim(.end, movedTo: seconds(10), on: film()) == range(2, 10))
    }

    @Test func handlesOfAVeryShortRecordingDoNotMove() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(0.5)))
        #expect(TimelineRules.isTooShort(film))
        #expect(TimelineRules.trim(.start, movedTo: seconds(0.2), on: film) == nil)
        #expect(TimelineRules.trim(.end, movedTo: seconds(0.2), on: film) == nil)
        #expect(TimelineRules.cut(mark(0.1, 0.3), on: film) == nil)
        #expect(!TimelineRules.isTooShort(TimelineFilm(Timeline(sourceDuration: seconds(0.6)))))
    }

    @Test func handlesThatAlreadyLeaveTooLittleOnlyMoveOutward() {
        // Set from outside the editor: 0.2 s between the handles.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(10, 10.2)))
        #expect(TimelineRules.handlePosition(.start, movedTo: seconds(10.1), on: film) == seconds(10))
        #expect(TimelineRules.handlePosition(.end, movedTo: seconds(10.1), on: film) == seconds(10.2))
        #expect(TimelineRules.trim(.start, movedTo: seconds(4), on: film) == range(4, 10.2))
        #expect(TimelineRules.trim(.end, movedTo: seconds(30), on: film) == range(10, 30))
    }

    @Test func aHandleInsideACutKeepsTheOtherEndsOwnTime() {
        // The right handle was set inside a cut from outside the editor.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(60), trim: range(8, 55), cuts: [cut(50, 58)]))
        #expect(TimelineRules.trim(.start, movedTo: seconds(20), on: film) == range(20, 55))
    }

    @Test func doubleClickGivesAnEndBack() {
        #expect(TimelineRules.trimReset(.start, on: film()) == range(0, 38))
        #expect(TimelineRules.trimReset(.end, on: film()) == range(2, 42))
        let untouched = TimelineFilm(Timeline(sourceDuration: seconds(42)))
        #expect(TimelineRules.trimReset(.start, on: untouched) == nil)
        #expect(TimelineRules.trimReset(.end, on: untouched) == nil)
    }

    // MARK: Mark

    @Test func aMarkStaysInsideTheHandlesAndAShortOneIsDropped() {
        #expect(TimelineRules.mark(from: seconds(12), to: seconds(16.2), on: film()) == mark(12, 16.2))
        #expect(TimelineRules.mark(from: seconds(16.2), to: seconds(12), on: film()) == mark(12, 16.2))
        #expect(TimelineRules.mark(from: seconds(0), to: seconds(50), on: film()) == mark(2, 34))
        #expect(TimelineRules.mark(from: seconds(12), to: seconds(12.1), on: film()) == mark(12, 12.1))
        #expect(TimelineRules.mark(from: seconds(12), to: seconds(12.099), on: film()) == nil)
        #expect(TimelineRules.mark(from: seconds(0), to: seconds(1), on: film()) == nil)
    }

    @Test func draggingAnEdgeOfAMarkLeavesTheOtherWhereItIs() {
        let marked = mark(12, 16)
        #expect(TimelineRules.mark(marked, moving: .start, to: seconds(8), on: film()) == mark(8, 16))
        #expect(TimelineRules.mark(marked, moving: .end, to: seconds(20), on: film()) == mark(12, 20))
        #expect(TimelineRules.mark(marked, moving: .start, to: seconds(30), on: film()) == mark(15.9, 16))
        #expect(TimelineRules.mark(marked, moving: .end, to: seconds(1), on: film()) == mark(12, 12.1))
        #expect(TimelineRules.mark(marked, moving: .start, to: seconds(0), on: film()) == mark(2, 16))
        #expect(TimelineRules.mark(marked, moving: .end, to: seconds(40), on: film()) == mark(12, 34))
    }

    @Test func iAndOMarkAtThePlayhead() {
        // I alone runs to the right handle, O alone from the left one.
        #expect(TimelineRules.mark(nil, setting: .start, at: seconds(12), on: film()) == mark(12, 34))
        #expect(TimelineRules.mark(nil, setting: .end, at: seconds(12), on: film()) == mark(2, 12))
        // Pressed again, each moves its own edge and keeps the other.
        #expect(TimelineRules.mark(mark(12, 20), setting: .start, at: seconds(15), on: film()) == mark(15, 20))
        #expect(TimelineRules.mark(mark(12, 20), setting: .end, at: seconds(15), on: film()) == mark(12, 15))
        // Past the other edge, the mark starts again from the playhead.
        #expect(TimelineRules.mark(mark(12, 20), setting: .start, at: seconds(25), on: film()) == mark(25, 34))
        #expect(TimelineRules.mark(mark(12, 20), setting: .end, at: seconds(5), on: film()) == mark(2, 5))
        // Nothing to mark right at a handle.
        #expect(TimelineRules.mark(nil, setting: .start, at: seconds(34), on: film()) == nil)
        #expect(TimelineRules.mark(nil, setting: .end, at: seconds(2), on: film()) == nil)
        // A place far off the strip counts as the handle on that side.
        let far = MediaTime(nanoseconds: .max)
        let farBack = MediaTime(nanoseconds: .min)
        #expect(TimelineRules.mark(nil, setting: .start, at: farBack, on: film()) == mark(2, 34))
        #expect(TimelineRules.mark(mark(12, 20), setting: .end, at: far, on: film()) == mark(12, 34))
        #expect(TimelineRules.mark(mark(12, 20), setting: .start, at: far, on: film()) == nil)
        #expect(TimelineRules.mark(mark(12, 20), setting: .end, at: farBack, on: film()) == nil)
    }

    // MARK: Cut

    @Test func cuttingAMarkRemovesTheFootageUnderIt() {
        // Film 20 s to 24 s is the recording's 24 s to 28 s, after the 4 s cut.
        #expect(TimelineRules.cut(mark(20, 24), on: film()) == range(24, 28))
        #expect(TimelineRules.cut(mark(4, 6), on: film()) == range(4, 6))
    }

    @Test func aMarkAcrossOrOnASpliceJoinsIt() throws {
        #expect(TimelineRules.cut(mark(8, 12), on: film()) == range(8, 16))
        #expect(TimelineRules.cut(mark(10, 12), on: film()) == range(10, 16))
        #expect(TimelineRules.cut(mark(8, 10), on: film()) == range(8, 14))
        // The project then has one splice there, with the total.
        var timeline = Timeline(sourceDuration: seconds(42), trim: range(2, 38), cuts: [cut(10, 14)])
        timeline.cuts.append(Timeline.Cut(id: "cut-2", range: try #require(TimelineRules.cut(mark(8, 12), on: film()))))
        let joined = TimelineFilm(timeline)
        #expect(joined.splices.map(\.removed) == [range(8, 16)])
        #expect(joined.splices[0].cuts == ["cut-2", "cut-1"])
        #expect(joined.splices[0].position == seconds(8))
    }

    @Test func aCutThatLeavesUnderHalfASecondIsRefused() {
        #expect(TimelineRules.leavesTooLittle(mark(2, 33.6), on: film()))
        #expect(TimelineRules.cut(mark(2, 33.6), on: film()) == nil)
        #expect(!TimelineRules.leavesTooLittle(mark(2, 33.5), on: film()))
        #expect(TimelineRules.cut(mark(2, 33.5), on: film()) == range(2, 37.5))
    }

    // MARK: Moving about

    @Test func aMarkReachingPastAHandleCountsOnlyBetweenTheHandles() {
        // Made before a trim, say. Only 20 s to 34 s of it is film that would go.
        #expect(!TimelineRules.leavesTooLittle(mark(20, 50), on: film()))
        #expect(TimelineRules.cut(mark(20, 50), on: film()) == range(24, 38))
        #expect(TimelineRules.leavesTooLittle(mark(-5, 33.8), on: film()))
        #expect(TimelineRules.cut(mark(-5, 33.8), on: film()) == nil)
        // Wholly in a trimmed end: nothing to cut.
        #expect(TimelineRules.cut(mark(35, 37), on: film()) == nil)
        // A dragged edge stays between the handles too.
        #expect(TimelineRules.mark(mark(0, 2.05), moving: .start, to: seconds(1), on: film()) == mark(2, 2.05))
        #expect(TimelineRules.mark(mark(33.95, 40), moving: .end, to: seconds(39), on: film()) == mark(33.95, 34))
    }

    @Test func snappingTakesTheNearestPlaceInsideTheDistance() {
        let places = [seconds(10), seconds(10.3), seconds(20)]
        #expect(TimelineRules.snap(seconds(10.1), to: places, within: seconds(0.2)) == seconds(10))
        #expect(TimelineRules.snap(seconds(10.2), to: places, within: seconds(0.2)) == seconds(10.3))
        #expect(TimelineRules.snap(seconds(19.8), to: places, within: seconds(0.2)) == seconds(19.8))
        #expect(TimelineRules.snap(seconds(15), to: places, within: seconds(0.2)) == seconds(15))
        #expect(TimelineRules.snap(seconds(15), to: [], within: seconds(0.2)) == seconds(15))
        #expect(TimelineRules.snap(seconds(15), to: places, within: .zero) == seconds(15))
    }

    @Test func arrowsStepBetweenTheHandlesAndSplices() {
        // In the finished video: 0 s, the splice at 8 s, the end at 32 s.
        #expect(TimelineRules.stops(on: film()) == [.zero, seconds(8), seconds(32)])
        let frame = MediaTime(nanoseconds: 16_666_667)
        #expect(TimelineRules.stop(after: .zero, frame: frame, on: film()) == seconds(8))
        #expect(TimelineRules.stop(after: seconds(8), frame: frame, on: film()) == seconds(32))
        #expect(TimelineRules.stop(before: seconds(8), on: film()) == .zero)
        #expect(TimelineRules.stop(before: .zero, on: film()) == nil)
        // A playhead sent to the splice sits on the frame at or before it, here 10 ms
        // early: the next stop is the end, not the same splice again, and the one before
        // is the start.
        #expect(TimelineRules.stop(after: seconds(7.99), frame: frame, on: film()) == seconds(32))
        #expect(TimelineRules.stop(before: seconds(7.99), on: film()) == .zero)
        // A whole frame before it, the splice is still ahead.
        #expect(TimelineRules.stop(after: seconds(7.98), frame: frame, on: film()) == seconds(8))
        // On the last frame there is nowhere further.
        #expect(TimelineRules.stop(after: seconds(31.99), frame: frame, on: film()) == nil)
    }

    @Test func placesFarOffTheStripDoNotOverflow() {
        let far = MediaTime(nanoseconds: .max)
        let farBack = MediaTime(nanoseconds: .min)
        let places = [seconds(10), seconds(20), far, farBack]
        #expect(TimelineRules.snap(far, to: places, within: seconds(1)) == far)
        #expect(TimelineRules.snap(farBack, to: places, within: far) == farBack)
        #expect(TimelineRules.snap(seconds(10.5), to: places, within: far) == seconds(10))
        let frame = MediaTime(nanoseconds: 16_666_666)
        #expect(TimelineRules.stop(after: farBack, frame: frame, on: film()) == seconds(8))
        #expect(TimelineRules.stop(after: far, frame: frame, on: film()) == nil)
        #expect(TimelineRules.stop(before: far, on: film()) == seconds(8))
        #expect(TimelineRules.stop(before: farBack, on: film()) == nil)
    }

    @Test func aSpliceOnAHandleIsNotAStopOfItsOwn() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 38), cuts: [cut(2, 4)]))
        #expect(film.splices.count == 1)
        #expect(TimelineRules.stops(on: film) == [.zero, seconds(34)])
    }

    @Test func deletingAPieceIsACutAndAtAnEndATrim() {
        // Played from 2 s to 34 s, with the splice at 10 s and a split at 20 s.
        let film = TimelineFilm(
            Timeline(
                sourceDuration: seconds(42), trim: range(2, 38), cuts: [cut(10, 14)],
                splits: [Timeline.Split(id: "split-1", time: seconds(24))]))
        #expect(film.playedPieces == [mark(2, 10), mark(10, 20), mark(20, 34)])
        // The splice beside a middle piece joins its cut, and the first piece takes it along.
        #expect(TimelineRules.delete(mark(10, 20), on: film) == .cut(range(10, 24)))
        #expect(TimelineRules.delete(mark(2, 10), on: film) == .trim(range(14, 38)))
        #expect(TimelineRules.delete(mark(20, 34), on: film) == .trim(range(2, 24)))
        #expect(TimelineRules.stops(on: film) == [.zero, seconds(8), seconds(18), seconds(32)])
    }

    @Test func aPieceStaysWhenLessThanHalfASecondWouldBeLeft() {
        let film = TimelineFilm(
            Timeline(sourceDuration: seconds(10), splits: [Timeline.Split(id: "split-1", time: seconds(0.4))]))
        #expect(TimelineRules.delete(mark(0.4, 10), on: film) == nil)
        #expect(TimelineRules.delete(mark(0, 0.4), on: film) == .trim(range(0.4, 10)))
    }

    @Test func aLineIsNearWhenItIsLessThanAFrameAway() {
        let frame = MediaTime(nanoseconds: 16_666_666)
        for place in [2.0, 2.01, 9.99, 10.01, 33.99, 34] {
            #expect(TimelineRules.isLine(near: seconds(place), frame: frame, on: film()))
        }
        for place in [2.02, 9.98, 10.02, 33.98] {
            #expect(!TimelineRules.isLine(near: seconds(place), frame: frame, on: film()))
        }
    }
}

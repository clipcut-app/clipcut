import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineMotionTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }
    func cut(_ id: String, _ start: Double, _ end: Double) -> Timeline.Cut {
        Timeline.Cut(id: id, range: range(start, end))
    }
    func timeline(_ cuts: [Timeline.Cut], trim: TimeRange? = nil) -> Timeline {
        Timeline(sourceDuration: seconds(40), trim: trim, cuts: cuts)
    }

    @Test func theFilmClosesOverACutFromItsStart() throws {
        let (old, new) = (timeline([cut("cut-1", 2, 4)]), timeline([cut("cut-1", 2, 4), cut("cut-2", 10, 14)]))
        let motion = try #require(TimelineMotion(from: old, to: new))
        #expect(motion.closes)
        // It starts as it was and ends as it is.
        #expect(motion.timeline(at: 0) == old)
        #expect(motion.timeline(at: 1).keptSegments == new.keptSegments)
        // Half way, half the span is gone from its start: the film after it has slid 2 s.
        let half = motion.timeline(at: 0.5)
        #expect(half.keptSegments == [range(0, 2), range(4, 10), range(12, 40)])
        #expect(half.outputDuration == seconds(36))
        // The splice of the span on the move is known, so its line can wait; the old one is not.
        let splices = TimelineFilm(half).splices
        #expect(splices.count == 2)
        #expect(splices.filter { motion.moving.contains($0.id) }.map(\.position) == [seconds(8)])
        // A step that is not a number shows the film as it is now.
        #expect(motion.timeline(at: .nan).keptSegments == new.keptSegments)
        #expect(motion.timeline(at: -3) == old)
    }

    @Test func theFilmOpensAfterAPutBackTheOtherWayRound() throws {
        // Two cuts that made one splice are put back in one step.
        let old = timeline([cut("cut-1", 10, 14), cut("cut-2", 13, 18), cut("cut-3", 30, 31)])
        let new = timeline([cut("cut-3", 30, 31)])
        let motion = try #require(TimelineMotion(from: old, to: new))
        #expect(!motion.closes)
        #expect(motion.timeline(at: 0).keptSegments == old.keptSegments)
        #expect(motion.timeline(at: 1) == new)
        #expect(motion.timeline(at: 0.25).keptSegments == [range(0, 10), range(16, 30), range(31, 40)])
    }

    @Test func aCutThatGrowsAnOlderOneMovesOnlyWhatIsNew() throws {
        // Core merges a cut over an older one: the splice at 10 s was there and stays.
        let (old, new) = (timeline([cut("cut-1", 10, 12)]), timeline([cut("cut-1", 8, 16)]))
        let motion = try #require(TimelineMotion(from: old, to: new))
        let half = motion.timeline(at: 0.5)
        #expect(half.keptSegments == [range(0, 8), range(9, 10), range(14, 40)])
        #expect(motion.moving.count == 2)
        // Ids for the moving spans never match a cut the project has, whatever it is called.
        let named = TimelineMotion(
            from: timeline([cut("moving-0", 1, 2)]), to: timeline([cut("moving-0", 1, 2), cut("x", 5, 6)]))
        #expect(try #require(named).moving.isDisjoint(with: ["moving-0"]))
    }

    @Test func otherChangesJustLand() {
        let plain = timeline([])
        // Nothing changed, a trim, or footage both going and coming.
        #expect(TimelineMotion(from: plain, to: plain) == nil)
        #expect(TimelineMotion(from: plain, to: timeline([], trim: range(2, 40))) == nil)
        #expect(TimelineMotion(from: timeline([cut("a", 2, 4)]), to: timeline([cut("b", 6, 8)])) == nil)
        #expect(TimelineMotion(from: plain, to: Timeline(sourceDuration: seconds(41))) == nil)
        // A cut in a trimmed end changes nothing that shows.
        let trimmed = timeline([], trim: range(5, 40))
        #expect(TimelineMotion(from: trimmed, to: timeline([cut("a", 1, 2)], trim: range(5, 40))) == nil)
        // Past 32 spans at once nothing slides.
        let many = (0..<33).map { cut("cut-\($0)", Double($0), Double($0) + 0.5) }
        #expect(TimelineMotion(from: plain, to: timeline(many)) == nil)
        #expect(TimelineMotion(from: plain, to: timeline(Array(many.prefix(32)))) != nil)
    }
}

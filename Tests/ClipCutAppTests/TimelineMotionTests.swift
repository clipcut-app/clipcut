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

    /// 35 pt a second, and a frame every 70 pt. Zoomed in, so the scale stays while the film slides.
    let scale = TimelineScale(pointsPerSecond: 35, origin: 0)

    func places(_ motion: TimelineMotion, at progress: Double) -> [FilmFramePlace] {
        let film = TimelineFilm(motion.timeline(at: progress))
        return FilmFrameLayout.places(
            on: film, runs: motion.runs(of: film), scale: scale, frameWidth: 70, from: -12, to: 1412)
    }

    func landed(_ timeline: Timeline) -> [FilmFramePlace] {
        FilmFrameLayout.places(on: TimelineFilm(timeline), scale: scale, frameWidth: 70, from: -12, to: 1412)
    }

    @Test func theFilmAfterACutSlidesLeftWithItsFramesAndLandsWithoutAJump() throws {
        let (old, new) = (timeline([]), timeline([cut("cut-1", 10, 15)]))
        let motion = try #require(TimelineMotion(from: old, to: new))
        let end = landed(new)
        let after = try #require(end.first { $0.x > 350 })
        #expect(after.x == 356)
        // The first frame after the cut keeps its moment and moves by the film still to go.
        for progress in [0.0, 0.25, 0.5, 0.75] {
            let film = TimelineFilm(motion.timeline(at: progress))
            let run = try #require(motion.runs(of: film).last)
            #expect(run.origin == run.start)
            #expect(film.sourceTime(at: run.start, side: .latest) == seconds(15))
            let x = 356 + (1 - progress) * 5 * 35
            let place = try #require(places(motion, at: progress).first { abs($0.x - x) < 0.001 })
            #expect(place.moment == after.moment)
            // No picture from the footage going out shows there, from the first step on.
            #expect(place.uncutFrom == seconds(15))
            #expect(place.width == 68)
        }
        // The film before the cut stays where it is.
        let before = end.filter { $0.x < 350 }.map(\.x)
        #expect(places(motion, at: 0.5).filter { $0.x < 350 }.map(\.x) == before)
        #expect(places(motion, at: 1).map(\.x) == end.map(\.x))
    }

    @Test func theFootageGoingOutGoesUnderTheSplice() throws {
        let motion = try #require(TimelineMotion(from: timeline([]), to: timeline([cut("cut-1", 10, 15)])))
        // Half way, 2.5 s of it is left, from the splice at 350 pt to 437.5. Its frames are
        // the ones it had: at 356 and 426 before, and now 87.5 pt further left.
        let film = TimelineFilm(motion.timeline(at: 0.5))
        let runs = motion.runs(of: film)
        #expect(runs.count == 3)
        #expect(runs[1].start == seconds(10) && runs[1].end == seconds(12.5))
        #expect(runs[1].origin == seconds(-2.5))
        let going = places(motion, at: 0.5).filter { $0.x > 350 && $0.x < 437 }
        #expect(going.map { $0.x - $0.hidden } == [338.5, 408.5])
        #expect(going[0].x == 356)
        #expect(going[0].hidden == 17.5)
        #expect(going[0].width == 50.5)
        #expect(going.map(\.moment) == [seconds(12), seconds(14)])
        // It keeps the pictures it had.
        #expect(going.allSatisfy { $0.uncutFrom == .zero })
        // Both end at the last frame before the film that stays.
        #expect(going[1].x + going[1].width == 431.5)
    }

    @Test func theFilmThatOpensIsCountedAsItWillBeOnceItIsThere() throws {
        let (old, new) = (timeline([cut("cut-1", 10, 15)]), timeline([]))
        let motion = try #require(TimelineMotion(from: old, to: new))
        let end = landed(new)
        // What comes back and the film after it are one run, counted from the film's start.
        let half = places(motion, at: 0.5)
        for place in half where place.x > 356 {
            let x = place.x + 2.5 * 35
            let there = end.first { abs($0.x - x) < 0.001 }
            #expect(there?.moment == place.moment, "\(place)")
        }
        #expect(places(motion, at: 1).map(\.x) == end.map(\.x))
    }
}

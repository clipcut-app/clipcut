import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct RecentFramesTests {
    func time(_ milliseconds: Int64) -> MediaTime { .milliseconds(milliseconds) }

    @Test func aFrameShownForATimeStandsForEveryTimeFromItsStartToThere() {
        var recent = RecentFrames<String>(budget: 100, most: 10)
        #expect(recent.frame(at: time(1250)) == nil)
        // Shown for 1.25 s, the frame starting at 1.2 s.
        recent.keep("12", shownAt: time(1200), askedFor: time(1250), bytes: 10)
        #expect(recent.frame(at: time(1200))?.picture == "12")
        #expect(recent.frame(at: time(1250))?.time == time(1200))
        #expect(recent.frame(at: time(1190)) == nil)
        // Nothing yet says it lasts past 1.25 s.
        #expect(recent.frame(at: time(1260)) == nil)
        // Shown again for 1.29 s, it stretches to there, and is kept once.
        recent.keep("12", shownAt: time(1200), askedFor: time(1290), bytes: 10)
        #expect(recent.frame(at: time(1270))?.picture == "12")
        #expect(recent.count == 1)
        #expect(recent.bytes == 10)
        // Asked for nearer its start again, it keeps the stretch it has.
        recent.keep("12", shownAt: time(1200), askedFor: time(1210), bytes: 10)
        #expect(recent.frame(at: time(1290))?.picture == "12")
    }

    @Test func aFrameIsKeptOnlyForATimeItIsSurelyTheOneFor() {
        // From a drag to 1.2 s and on to 5 s: the frame at 5 s.
        let asked = [time(1200), time(5000)]
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(4950), asked: asked) == time(5000))
        // The one for 1.2 s, handed over late, or one still on screen at 5 s: 1.2 s is sure.
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(1150), asked: asked) == time(1200))
        // Dragged back, the late one is for the time asked for before.
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(4950), asked: asked.reversed()) == time(5000))
        // A splice at 3 s: a frame said to start before it can be the rest of one cut there.
        let spans = [time(0), time(3000)]
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(1150), asked: asked, spans: spans) == nil)
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(3000), asked: asked, spans: spans) == time(5000))
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(1150), asked: [time(1200)], spans: spans) == time(1200))
        // One that starts after them all is for none.
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(5050), asked: asked) == nil)
        #expect(PreviewMovieRules.lastKnownTime(shownAt: time(0), asked: []) == nil)
    }

    @Test func theFramesUsedLeastLatelyGoFirstPastTheBudgetOrTheMost() {
        var recent = RecentFrames<Int>(budget: 30, most: 10)
        for frame in 0..<3 {
            recent.keep(frame, shownAt: time(Int64(frame) * 100), askedFor: time(Int64(frame) * 100), bytes: 10)
        }
        // Frame 0 is looked at, so frame 1 is the one used least lately.
        #expect(recent.frame(at: time(0))?.picture == 0)
        recent.keep(3, shownAt: time(300), askedFor: time(300), bytes: 10)
        #expect(recent.frame(at: time(100)) == nil)
        #expect(recent.count == 3)
        #expect(recent.bytes == 30)
        // A frame bigger than the whole budget is not kept, and nothing goes for it.
        recent.keep(9, shownAt: time(900), askedFor: time(900), bytes: 31)
        #expect(recent.frame(at: time(900)) == nil)
        #expect(recent.count == 3)
        // Never more than the most, whatever the bytes.
        var few = RecentFrames<Int>(budget: 1000, most: 2)
        for frame in 0..<5 { few.keep(frame, shownAt: time(Int64(frame)), askedFor: time(Int64(frame)), bytes: 1) }
        #expect(few.count == 2)
        #expect(few.frame(at: time(4))?.picture == 4)
        #expect(few.frame(at: time(2)) == nil)
    }

    @Test func framesThatDoNotAddUpAreNotKept() {
        var recent = RecentFrames<String>(budget: 100, most: 10)
        // Said to start after the time it was shown for.
        recent.keep("late", shownAt: time(500), askedFor: time(400), bytes: 10)
        #expect(recent.count == 0)
        recent.keep("bad", shownAt: time(0), askedFor: time(0), bytes: -1)
        #expect(recent.count == 0)
        // Two stretches that cross: only the newer is kept.
        recent.keep("a", shownAt: time(100), askedFor: time(300), bytes: 10)
        recent.keep("b", shownAt: time(200), askedFor: time(250), bytes: 10)
        #expect(recent.frame(at: time(120)) == nil)
        #expect(recent.frame(at: time(220))?.picture == "b")
        #expect(recent.bytes == 10)
        // Neighbours that touch only at an end each stay.
        recent.keep("c", shownAt: time(251), askedFor: time(260), bytes: 10)
        #expect(recent.count == 2)
        recent.removeAll()
        #expect(recent.count == 0)
        #expect(recent.bytes == 0)
        #expect(recent.frame(at: time(220)) == nil)
    }
}

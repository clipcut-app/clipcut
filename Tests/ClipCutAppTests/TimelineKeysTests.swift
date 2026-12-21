import ClipCutCore
import Testing

@testable import ClipCutApp

extension TimelineModelTests {
    @Test func keysAreReadByPlaceOrByWhatTheyType() {
        #expect(TimelineKey(keyCode: 126, characters: "\u{F700}") == .up)
        #expect(TimelineKey(keyCode: 125, characters: "\u{F701}") == .down)
        #expect(TimelineKey(keyCode: 51, characters: "\u{7F}") == .delete)
        #expect(TimelineKey(keyCode: 117, characters: "\u{F728}") == .delete)
        #expect(TimelineKey(keyCode: 53, characters: "\u{1B}") == .escape)
        // The letters follow the layout: C is wherever the keyboard has it.
        #expect(TimelineKey(keyCode: 8, characters: "c") == .cut)
        #expect(TimelineKey(keyCode: 34, characters: "c") == .cut)
        #expect(TimelineKey(keyCode: 34, characters: "I") == .markStart)
        #expect(TimelineKey(keyCode: 31, characters: "o") == .markEnd)
        #expect(TimelineKey(keyCode: 33, characters: "[") == .trimStart)
        #expect(TimelineKey(keyCode: 30, characters: "]") == .trimEnd)
        // Where the brackets need ⌥, the keys that have them on a US keyboard stand in.
        #expect(TimelineKey(keyCode: 33, characters: "ü") == .trimStart)
        #expect(TimelineKey(keyCode: 30, characters: "+") == .trimEnd)
        #expect(TimelineKey(keyCode: 33, characters: nil) == .trimStart)
        #expect(TimelineKey(keyCode: 30, characters: "o") == .markEnd)
        #expect(TimelineKey(keyCode: 33, characters: "å") == .trimStart)
        #expect(TimelineKey(keyCode: 30, characters: "¨") == .trimEnd)
        #expect(TimelineKey(keyCode: 30, characters: "$") == .trimEnd)
        // Dvorak types / and = there, and has the brackets on other keys.
        #expect(TimelineKey(keyCode: 33, characters: "/") == nil)
        #expect(TimelineKey(keyCode: 30, characters: "=") == nil)
        #expect(TimelineKey(keyCode: 0, characters: "a") == nil)
        #expect(TimelineKey(keyCode: 0, characters: nil) == nil)
    }

    @Test func iOAndCMarkAndCutAndDeletePutsTheSpliceBack() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(10))
        #expect(timeline.press(.markStart))
        timeline.movePlayhead(to: seconds(14))
        #expect(timeline.press(.markEnd))
        #expect(timeline.mark == TimelineMark(start: seconds(10), end: seconds(14)))
        #expect(timeline.press(.cut))
        #expect(cuts(timeline) == [range(10, 14)])

        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        #expect(timeline.press(.delete))
        #expect(cuts(timeline).isEmpty)

        timeline.markSpan(from: seconds(20), to: seconds(22))
        #expect(timeline.press(.delete))
        #expect(cuts(timeline) == [range(20, 22)])
    }

    @Test func bracketsTrimAndTheArrowsStepBetweenStops() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(5))
        #expect(timeline.press(.trimStart))
        timeline.movePlayhead(to: seconds(30))
        #expect(timeline.press(.trimEnd))
        #expect(timeline.editor.project.timeline.trim == range(5, 30))
        #expect(timeline.press(.up))
        #expect(try playhead(timeline) == .zero)
        #expect(timeline.press(.down))
        #expect(try playhead(timeline) == (try #require(timeline.editor.playback)).lastFrameTime)
    }

    @Test func escLetsGoOfTheSelectionAndIsNotTakenWithoutOne() throws {
        let timeline = try makeTimeline()
        #expect(!timeline.press(.escape))
        timeline.markSpan(from: seconds(12), to: seconds(16))
        #expect(timeline.press(.escape))
        #expect(timeline.selection == nil)
        #expect(!timeline.press(.escape))
    }

    @Test func theEditMenuActsOnTheTimelineInFrontAndIsOffWithoutOne() throws {
        let focus = EditorFocus()
        #expect(!focus.canCut)
        #expect(!focus.canPutBack)
        #expect(!focus.canTrim)
        focus.cut()
        focus.putBack()
        focus.trimToPlayhead(.start)

        let timeline = try makeTimeline()
        focus.model = timeline.editor
        focus.timeline = timeline
        #expect(focus.canTrim)
        #expect(!focus.canCut)
        timeline.markSpan(from: seconds(10), to: seconds(14))
        #expect(focus.canCut)
        focus.cut()
        #expect(cuts(timeline) == [range(10, 14)])
        #expect(!focus.canPutBack)
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        #expect(focus.canPutBack)
        focus.putBack()
        #expect(cuts(timeline).isEmpty)
        timeline.movePlayhead(to: seconds(30))
        focus.trimToPlayhead(.end)
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
    }
}

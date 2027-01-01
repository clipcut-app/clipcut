import ClipCutCore
import Testing

@testable import ClipCutApp

extension TimelineModelTests {
    @Test func whatVoiceOverIsToldReadsAsSentences() {
        let marked = TimelineSpeech.marked(length: seconds(4.2), from: seconds(12.4), to: seconds(16.6), canCut: true)
        #expect(marked.text == "Marked 4.2 seconds, from 12.4 to 16.6. Press C to cut.")
        // A mark that can't be cut does not offer C: the status line says why.
        let tooLong = TimelineSpeech.marked(length: seconds(41.8), from: .zero, to: seconds(41.8), canCut: false)
        #expect(tooLong.text == "Marked 41.8 seconds, from 0 to 41.8.")
        // From a minute up the places carry their units.
        let late = TimelineSpeech.marked(length: seconds(7), from: seconds(58), to: seconds(65), canCut: true)
        #expect(late.text == "Marked 7 seconds, from 58 seconds to 1 minute 5 seconds. Press C to cut.")
        #expect(TimelineSpeech.cut(length: seconds(4.2), left: seconds(31)).text == "Cut 4.2 seconds. 31 seconds left.")
        #expect(TimelineSpeech.putBack(length: seconds(1)).text == "Put back 1 second.")
        #expect(TimelineSpeech.trimmed(.start, length: seconds(1.8)).text == "Trimmed 1.8 seconds from the start.")
        #expect(TimelineSpeech.trimmed(.end, length: seconds(75)).text == "Trimmed 1 minute 15 seconds from the end.")
        #expect(TimelineSpeech.trimmed(.end, length: .zero).text == "Nothing is trimmed from the end.")
    }

    @Test func thePartsOfTheTimelineHaveValuesToRead() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.trim(range(2, 42)))
        try timeline.editor.apply(.cut(range(10, 14)))
        timeline.movePlayhead(to: seconds(14.4))
        #expect(timeline.spokenPlayhead == "12.4 seconds of 36 seconds")
        #expect(timeline.spokenTrim(.start) == "2 seconds removed")
        #expect(timeline.spokenTrim(.end) == "0 seconds removed")
        let splice = try #require(timeline.film.splices.first)
        #expect(
            timeline.spokenSplice(splice) == "Splice at 8 seconds, 4 seconds removed. Press Delete to put it back.")
    }

    @Test func aMarkIsSaidWhenIAndOSetItOrADragSettles() throws {
        let timeline = try makeTimeline()
        #expect(timeline.said == nil)
        timeline.movePlayhead(to: seconds(10))
        timeline.markAtPlayhead(.start)
        timeline.movePlayhead(to: seconds(14))
        timeline.markAtPlayhead(.end)
        #expect(timeline.said?.speech.text == "Marked 4 seconds, from 10 to 14. Press C to cut.")
        // A drag says nothing as it goes, and its span once when it is let go.
        let number = try #require(timeline.said).number
        timeline.markSpan(from: seconds(20), to: seconds(22))
        timeline.moveMark(.end, to: seconds(23.5))
        #expect(timeline.said?.number == number)
        timeline.markSettled()
        #expect(timeline.said?.speech.text == "Marked 3.5 seconds, from 20 to 23.5. Press C to cut.")
        #expect(timeline.said?.number == number + 1)
        // Nothing marked, nothing said.
        timeline.clearSelection()
        timeline.markSettled()
        #expect(timeline.said?.number == number + 1)
    }

    @Test func aCutAndAPutBackAreEachSaidOnce() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(10), to: seconds(14.2))
        timeline.cut()
        #expect(timeline.said?.speech == .cut(length: seconds(4.2), left: seconds(37.8)))
        #expect(timeline.said?.speech.text == "Cut 4.2 seconds. 37.8 seconds left.")
        let number = try #require(timeline.said).number
        // A cut that is refused says nothing.
        timeline.cut()
        #expect(timeline.said?.number == number)
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        timeline.putBack()
        #expect(timeline.said?.speech.text == "Put back 4.2 seconds.")
        #expect(timeline.said?.number == number + 1)
    }

    @Test func aFinishedTrimIsSaidOnce() throws {
        let timeline = try makeTimeline()
        timeline.beginTrim(.start)
        timeline.dragTrim(to: seconds(1))
        timeline.dragTrim(to: seconds(1.8))
        #expect(timeline.said == nil)
        timeline.endTrim()
        #expect(timeline.said?.speech.text == "Trimmed 1.8 seconds from the start.")
        let number = try #require(timeline.said).number
        // Letting go again, or a press that moved nothing, says nothing more.
        timeline.endTrim()
        timeline.beginTrim(.end)
        timeline.endTrim()
        #expect(timeline.said?.number == number)

        timeline.movePlayhead(to: seconds(30))
        timeline.trimToPlayhead(.end)
        #expect(timeline.said?.speech.text == "Trimmed 12 seconds from the end.")
        timeline.resetTrim(.end)
        #expect(timeline.said?.speech.text == "Nothing is trimmed from the end.")
        #expect(timeline.said?.number == number + 2)
        // Arrow keys on a handle say nothing here: VoiceOver reads the handle's new value.
        timeline.nudgeTrim(.end, frames: -1)
        #expect(timeline.said?.number == number + 2)
    }

    @Test func arrowsOnAFocusedHandleMoveItAFrameOrASecondWithShift() throws {
        let timeline = try makeTimeline()
        let frame = MediaTime(nanoseconds: 1_000_000_000 / 60)
        timeline.pressArrow(on: .start, forward: true, wholeSecond: false)
        #expect(timeline.film.trimmedFromStart == frame)
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true)
        #expect(timeline.film.trimmedFromStart == frame + seconds(1))
        timeline.pressArrow(on: .start, forward: false, wholeSecond: true)
        timeline.pressArrow(on: .start, forward: false, wholeSecond: false)
        #expect(timeline.film.trimmedFromStart == .zero)
        timeline.pressArrow(on: .end, forward: false, wholeSecond: true)
        #expect(timeline.film.trimmedFromEnd == seconds(1))
    }

    @Test func anArrowHeldOnAHandleIsOneStepForUndo() throws {
        let timeline = try makeTimeline()
        func hold(_ end: TimelineRules.End, forward: Bool, wholeSecond: Bool = false, times: Int) {
            for press in 0..<times {
                timeline.pressArrow(on: end, forward: forward, wholeSecond: wholeSecond, isRepeat: press > 0)
            }
        }
        try timeline.editor.apply(.cut(range(20, 22)))
        hold(.start, forward: true, times: 150)
        let trimmed = timeline.film.trimmedFromStart
        #expect(trimmed > seconds(2.4))
        // Pressed again and held with Shift: a step of its own.
        hold(.start, forward: true, wholeSecond: true, times: 3)
        #expect(timeline.film.trimmedFromStart == trimmed + seconds(3))
        timeline.editor.undo()
        #expect(timeline.film.trimmedFromStart == trimmed)
        // A repeat after Undo joins nothing, nor does one after another edit.
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true, isRepeat: true)
        try timeline.editor.apply(.setPadding(0.1))
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true, isRepeat: true)
        timeline.editor.undo()
        #expect(timeline.editor.project.style.padding == 0.1)
        #expect(timeline.film.trimmedFromStart == trimmed + seconds(1))
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(timeline.film.trimmedFromStart == trimmed)
        // The whole first hold goes in one, and the cut before it is still there.
        timeline.editor.undo()
        #expect(timeline.film.trimmedFromStart == .zero)
        #expect(timeline.film.splices.count == 1)
    }

    /// The press does nothing while the MP4 saves, but the key may still be down afterwards.
    @Test func aKeyPressedDuringASaveDoesNotJoinTheHoldBeforeIt() async throws {
        let fake = MP4SaverTests.FakeExport()
        let timeline = try TimelineModelTests().makeTimeline(exporting: fake.make())
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true)
        timeline.editor.saveMP4()
        while !fake.isRunning { await Task.yield() }
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true)
        #expect(timeline.film.trimmedFromStart == seconds(1))
        fake.end(.failure(.cancelled))
        while timeline.editor.saver.isSaving { await Task.yield() }
        timeline.pressArrow(on: .start, forward: true, wholeSecond: true, isRepeat: true)
        #expect(timeline.film.trimmedFromStart == seconds(2))
        timeline.editor.undo()
        #expect(timeline.film.trimmedFromStart == seconds(1))
    }

    @Test func deleteOnAFocusedSplicePutsItBackChosenOrNot() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.cut(range(10, 14)))
        try timeline.editor.apply(.cut(range(20, 22)))
        let splices = timeline.filmParts.filter { !$0.isPiece }
        #expect(splices.count == 2)
        timeline.delete(part: splices[1])
        #expect(cuts(timeline) == [range(10, 14)])
        // One that is already chosen is not let go first.
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        timeline.delete(part: splices[0])
        #expect(cuts(timeline).isEmpty)
        // One that is no longer there.
        timeline.delete(part: splices[1])
        #expect(timeline.said?.speech.text == "Put back 4 seconds.")
    }

    @Test func voiceOverMovesThePlayheadASecondAtATime() throws {
        let timeline = try makeTimeline()
        timeline.stepPlayhead(seconds: 1)
        timeline.stepPlayhead(seconds: 1)
        #expect(try playhead(timeline) == seconds(2))
        timeline.stepPlayhead(seconds: -1)
        #expect(timeline.spokenPlayhead == "1 second of 42 seconds")
    }

    @Test func aZoomIsNamedAndRemovingItIsSaid() throws {
        let span = TimeRange(start: .milliseconds(7_900), end: .milliseconds(10_500))
        let timeline = try TimelineModelTests().makeTimeline(zooms: [ZoomRegion(id: "zoom-1", range: span, scale: 1.6)])
        let zoom = try #require(timeline.zooms.first)
        #expect(
            timeline.spokenZoom(zoom) == "Zoom at 7.9 seconds, 2.6 seconds long, 1.6 times. Press Delete to remove it.")
        timeline.remove(zoom: "zoom-1")
        #expect(timeline.said?.speech.text == "Zoom removed. None left.")
        #expect(TimelineSpeech.zoomRemoved(left: 4).text == "Zoom removed. 4 left.")
    }
}

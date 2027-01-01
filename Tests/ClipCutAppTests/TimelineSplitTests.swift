import ClipCutCore
import Testing

@testable import ClipCutApp

/// Cutting at the playhead, and the pieces that leaves.
extension TimelineModelTests {
    func splits(_ timeline: TimelineModel) -> [MediaTime] { timeline.editor.project.timeline.splits.map(\.time) }

    /// A timeline cut at these places.
    func makeSplitTimeline(_ places: Double..., length: Double = 42) throws -> TimelineModel {
        let timeline = try makeTimeline(length: length)
        for place in places { try timeline.editor.apply(.split(at: seconds(place))) }
        return timeline
    }

    @Test func cuttingAtThePlayheadRemovesNothing() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(14.9))
        timeline.cut()
        #expect(splits(timeline) == [seconds(14.9)])
        #expect(timeline.total == "00:42.00")
        #expect(timeline.selection == nil)
        #expect(timeline.readout.text == "Cut at 00:14.90. Nothing removed.")
        #expect(timeline.said?.speech.text == "Cut at 14.9 seconds. Nothing removed.")
        #expect(timeline.motion == nil)
        // Again in the same place does nothing, and nothing is left to undo after one step.
        timeline.cut()
        #expect(splits(timeline).count == 1)
        timeline.editor.undo()
        #expect(splits(timeline).isEmpty)
        #expect(!timeline.editor.canUndo)
    }

    @Test func cuttingWhilePlayingPlaysOn() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        playback.togglePlay(clock: 0)
        playback.tick(clock: 5)
        timeline.cut()
        playback.tick(clock: 8)
        timeline.cut()
        #expect(playback.isPlaying)
        #expect(splits(timeline) == [seconds(5), seconds(8)])
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(5), end: seconds(8)))
    }

    @Test func aFrameIsTheLeastBetweenTwoCuts() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        #expect(timeline.isLineAtPlayhead)
        timeline.cut()
        #expect(splits(timeline).isEmpty)
        // The last frame counts as the right handle.
        timeline.stepToStop(forward: true)
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(timeline.isLineAtPlayhead)
        timeline.movePlayhead(to: seconds(10))
        timeline.cut()
        #expect(timeline.isLineAtPlayhead)
        for frames in [1, -2] {
            playback.step(frames: frames)
            #expect(!timeline.isLineAtPlayhead)
            timeline.cut()
        }
        #expect(splits(timeline).count == 3)
    }

    @Test func cutCutDeleteTakesOutThePieceBetween() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(19.1))
        timeline.cut()
        timeline.movePlayhead(to: seconds(14.9))
        timeline.cut()
        #expect(timeline.readout.text == "4.2 s selected, 00:14.90 to 00:19.10")
        #expect(
            timeline.said?.speech.text
                == "Cut at 14.9 seconds. Nothing removed. 4.2 seconds selected. Press Delete to remove it.")
        timeline.delete()
        #expect(cuts(timeline) == [range(14.9, 19.1)])
        #expect(timeline.film.lines == [seconds(14.9)])
        #expect(try playhead(timeline) == seconds(14.9))
        #expect(timeline.readout.text == "Cut 4.2 s. 0:38 left.")
        #expect(timeline.motion?.motion.closes == true)
        // Undo gives the two pieces' lines back in one step.
        timeline.editor.undo()
        #expect(timeline.film.splits.count == 2)
    }

    @Test func theSecondCutSelectsOnlyAfterTheFirst() throws {
        // Something else was edited in between.
        let edited = try makeTimeline()
        edited.movePlayhead(to: seconds(10))
        edited.cut()
        try edited.editor.apply(.setPadding(0))
        edited.movePlayhead(to: seconds(20))
        edited.cut()
        #expect(edited.selection == nil)
        // The next one pairs with that.
        edited.movePlayhead(to: seconds(25))
        edited.cut()
        #expect(edited.selectedPiece == TimelineMark(start: seconds(20), end: seconds(25)))
        // Another line lies between the two.
        let crossed = try makeSplitTimeline(15)
        crossed.movePlayhead(to: seconds(10))
        crossed.cut()
        crossed.movePlayhead(to: seconds(20))
        crossed.cut()
        #expect(crossed.selection == nil)
        #expect(crossed.readout.text == "Cut at 00:20.00. Nothing removed.")
    }

    @Test func aSecondCutInTheWrongPlaceCanBeUndoneAndMadeAgain() throws {
        let timeline = try makeTimeline()
        for place in [10.0, 30] {
            timeline.movePlayhead(to: seconds(place))
            timeline.cut()
        }
        timeline.editor.undo()
        timeline.movePlayhead(to: seconds(20))
        timeline.cut()
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(10), end: seconds(20)))
        // With both undone there is no first cut to pair with.
        timeline.editor.undo()
        timeline.editor.undo()
        timeline.movePlayhead(to: seconds(25))
        timeline.cut()
        #expect(timeline.selection == nil)
    }

    @Test func aClickSelectsAPieceOnceThereAreSeveral() throws {
        let whole = try makeTimeline()
        whole.clickFilm(at: seconds(20))
        #expect(whole.selection == nil)
        #expect(try playhead(whole) == seconds(20))

        let timeline = try makeSplitTimeline(10, 20)
        let middle = TimelineMark(start: seconds(10), end: seconds(20))
        timeline.clickFilm(at: seconds(12))
        #expect(timeline.selectedPiece == middle)
        #expect(try playhead(timeline) == seconds(12))
        timeline.clickFilm(at: seconds(15))
        #expect(timeline.selectedPiece == middle)
        // C still cuts a selected piece in two.
        timeline.cut()
        #expect(splits(timeline).contains(seconds(15)))
        #expect(timeline.selection == nil)
        timeline.clickFilm(at: seconds(42))
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(20), end: seconds(42)))
        timeline.clearSelection()
        #expect(timeline.selection == nil)
    }

    @Test func deletingAnEndPieceTrims() throws {
        let timeline = try makeSplitTimeline(10, 30)
        timeline.clickFilm(at: seconds(35))
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
        #expect(timeline.readout.text == "Cut 12.0 s. 0:30 left.")
        timeline.clickFilm(at: seconds(5))
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(10, 30))
        #expect(cuts(timeline).isEmpty)
        #expect(try playhead(timeline) == .zero)
        #expect(timeline.film.playedPieces.count == 1)
    }

    @Test func aPieceThatHasToStaySaysWhy() throws {
        let timeline = try makeSplitTimeline(0.4)
        timeline.clickFilm(at: seconds(20))
        #expect(!timeline.canDeletePiece)
        #expect(timeline.status == .tooLittleLeft)
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(0, 42))
        timeline.clickFilm(at: seconds(0.2))
        #expect(timeline.canDeletePiece)
        #expect(timeline.status == nil)
    }

    @Test func aSplitCanBeJoinedAgain() throws {
        let timeline = try makeSplitTimeline(10)
        let id = try #require(timeline.film.splits.first).id
        timeline.selectSplit(id)
        #expect(timeline.readout.text == "Cut here, nothing removed")
        #expect(try playhead(timeline) == seconds(10))
        timeline.selectSplit(id)
        #expect(timeline.selection == nil)
        timeline.selectSplit(id)
        #expect(timeline.canJoin)
        timeline.editor.playback?.togglePlay(clock: 0)
        timeline.delete()
        #expect(splits(timeline).isEmpty)
        #expect(timeline.editor.playback?.isPlaying == true)
        #expect(timeline.said?.speech.text == "Joined at 10 seconds.")
        timeline.selectSplit(id)
        #expect(timeline.selection == nil)
    }

    @Test func aClickOnALineIsToldFromOneOnAPiece() throws {
        let timeline = try makeSplitTimeline(10, 11)
        try timeline.editor.apply(.cut(range(20, 24)))
        // 10 pt a second: the piece between the splits is 10 pt wide.
        let scale = TimelineScale(pointsPerSecond: 10, origin: 0)
        let splits = timeline.film.splits
        #expect(timeline.line(atX: 90, scale: scale) == .split(splits[0].id))
        #expect(timeline.line(atX: 105, scale: scale) == nil)
        #expect(timeline.line(atX: 112, scale: scale) == .split(splits[1].id))
        #expect(timeline.line(atX: 195, scale: scale) == .splice("cut-1"))
        #expect(timeline.line(atX: 300, scale: scale) == nil)
    }

    @Test func cutIsOffAtALineUnlessTheVideoPlaysOrASpanIsMarked() throws {
        let timeline = try makeSplitTimeline(10)
        #expect(!timeline.canCut)
        #expect(timeline.cutTip == "Move the playhead to where you want to cut.")
        timeline.editor.playback?.toEnd()
        #expect(!timeline.canCut)
        #expect(timeline.cutTip == "Move the playhead to where you want to cut.")
        timeline.movePlayhead(to: seconds(10))
        #expect(!timeline.canCut)
        #expect(timeline.cutTip == "The film is already cut here.")
        timeline.editor.playback?.togglePlay(clock: 0)
        #expect(timeline.canCut)
        timeline.editor.playback?.pause()
        timeline.markSpan(from: seconds(8), to: seconds(12))
        #expect(timeline.canCut)
        timeline.clearSelection()
        timeline.movePlayhead(to: seconds(9))
        #expect(timeline.canCut)
    }

    @Test func theEditMenuNamesWhatCutDoesAndHasDeleteAndJoin() throws {
        let focus = EditorFocus()
        #expect(focus.cutTitle == "Cut at Playhead")
        #expect(!focus.canDeletePiece)
        #expect(!focus.canJoin)
        let timeline = try makeSplitTimeline(10, 20)
        focus.timeline = timeline
        timeline.markSpan(from: seconds(12), to: seconds(14))
        #expect(focus.cutTitle == "Cut Marked Span")
        timeline.selectSplit(try #require(timeline.film.splits.first).id)
        #expect(focus.cutTitle == "Cut at Playhead")
        #expect(focus.canJoin)
        focus.join()
        #expect(splits(timeline) == [seconds(20)])
        timeline.clickFilm(at: seconds(30))
        #expect(focus.canDeletePiece)
        focus.deletePiece()
        #expect(timeline.editor.project.timeline.trim == range(0, 20))
    }

    @Test func edgesSnapToSplits() throws {
        let timeline = try makeSplitTimeline(10)
        #expect(timeline.snapped(seconds(10.1), within: seconds(0.2)) == seconds(10))
    }

    @Test func nothingIsCutOrSelectedInAShortRecordingOrDuringASave() async throws {
        let short = try makeTimeline(length: 0.4)
        short.movePlayhead(to: seconds(0.2))
        short.cut()
        #expect(splits(short).isEmpty)

        let fake = MP4SaverTests.FakeExport()
        let timeline = try makeTimeline(exporting: fake.make())
        try timeline.editor.apply(.split(at: seconds(10)))
        timeline.movePlayhead(to: seconds(20))
        timeline.editor.saveMP4()
        timeline.cut()
        timeline.clickFilm(at: seconds(5))
        timeline.selectSplit(try #require(timeline.film.splits.first).id)
        #expect(timeline.selection == nil)
        #expect(splits(timeline) == [seconds(10)])
        await settleSave()
        fake.end(.failure(.cancelled))
        await settleSave()
    }

    private func settleSave() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

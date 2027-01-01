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
        timeline.cutAtPlayhead()
        #expect(splits(timeline) == [seconds(14.9)])
        #expect(timeline.total == "00:42.00")
        #expect(timeline.selection == nil)
        #expect(timeline.readout.text == "Cut at 00:14.90. Nothing removed.")
        #expect(timeline.said?.speech.text == "Cut at 14.9 seconds. Nothing removed.")
        #expect(timeline.motion == nil)
        // Again in the same place does nothing, and nothing is left to undo after one step.
        timeline.cutAtPlayhead()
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
        timeline.cutAtPlayhead()
        playback.tick(clock: 8)
        timeline.cutAtPlayhead()
        #expect(playback.isPlaying)
        #expect(splits(timeline) == [seconds(5), seconds(8)])
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(5), end: seconds(8)))
    }

    @Test func aFrameIsTheLeastBetweenTwoCuts() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        #expect(timeline.isLineAtPlayhead)
        timeline.cutAtPlayhead()
        #expect(splits(timeline).isEmpty)
        // The last frame counts as the right handle.
        timeline.stepToStop(forward: true)
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(timeline.isLineAtPlayhead)
        timeline.movePlayhead(to: seconds(10))
        timeline.cutAtPlayhead()
        #expect(timeline.isLineAtPlayhead)
        for frames in [1, -2] {
            playback.step(frames: frames)
            #expect(!timeline.isLineAtPlayhead)
            timeline.cutAtPlayhead()
        }
        #expect(splits(timeline).count == 3)
    }

    @Test func cutCutDeleteTakesOutThePieceBetween() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(19.1))
        timeline.cutAtPlayhead()
        timeline.movePlayhead(to: seconds(14.9))
        timeline.cutAtPlayhead()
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
        edited.cutAtPlayhead()
        try edited.editor.apply(.setPadding(0))
        edited.movePlayhead(to: seconds(20))
        edited.cutAtPlayhead()
        #expect(edited.selection == nil)
        // The next one pairs with that.
        edited.movePlayhead(to: seconds(25))
        edited.cutAtPlayhead()
        #expect(edited.selectedPiece == TimelineMark(start: seconds(20), end: seconds(25)))
        // Another line lies between the two.
        let crossed = try makeSplitTimeline(15)
        crossed.movePlayhead(to: seconds(10))
        crossed.cutAtPlayhead()
        crossed.movePlayhead(to: seconds(20))
        crossed.cutAtPlayhead()
        #expect(crossed.selection == nil)
        #expect(crossed.readout.text == "Cut at 00:20.00. Nothing removed.")
    }

    @Test func aClickSelectsAPieceOnceThereAreSeveral() throws {
        let whole = try makeTimeline()
        whole.clickPiece(at: seconds(20))
        #expect(whole.selection == nil)
        #expect(try playhead(whole) == seconds(20))

        let timeline = try makeSplitTimeline(10, 20)
        let middle = TimelineMark(start: seconds(10), end: seconds(20))
        timeline.clickPiece(at: seconds(12))
        #expect(timeline.selectedPiece == middle)
        #expect(try playhead(timeline) == seconds(12))
        timeline.clickPiece(at: seconds(15))
        #expect(timeline.selectedPiece == middle)
        // C still cuts a selected piece in two.
        timeline.cutAtPlayhead()
        #expect(splits(timeline).contains(seconds(15)))
        #expect(timeline.selection == nil)
        timeline.clickPiece(at: seconds(42))
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(20), end: seconds(42)))
        timeline.clearSelection()
        #expect(timeline.selection == nil)
    }

    @Test func deletingAnEndPieceTrims() throws {
        let timeline = try makeSplitTimeline(10, 30)
        timeline.clickPiece(at: seconds(35))
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
        #expect(timeline.readout.text == "Cut 12.0 s. 0:30 left.")
        timeline.clickPiece(at: seconds(5))
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(10, 30))
        #expect(cuts(timeline).isEmpty)
        #expect(try playhead(timeline) == .zero)
        #expect(timeline.film.playedPieces.count == 1)
    }

    @Test func aPieceThatHasToStaySaysWhy() throws {
        let timeline = try makeSplitTimeline(0.4)
        timeline.clickPiece(at: seconds(20))
        #expect(!timeline.canDeletePiece)
        #expect(timeline.status == .tooLittleLeft)
        timeline.delete()
        #expect(timeline.editor.project.timeline.trim == range(0, 42))
        timeline.clickPiece(at: seconds(0.2))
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

    @Test func edgesSnapToSplits() throws {
        let timeline = try makeSplitTimeline(10)
        #expect(timeline.snapped(seconds(10.1), within: seconds(0.2)) == seconds(10))
    }

    @Test func nothingIsCutOrSelectedInAShortRecordingOrDuringASave() async throws {
        let short = try makeTimeline(length: 0.4)
        short.movePlayhead(to: seconds(0.2))
        short.cutAtPlayhead()
        #expect(splits(short).isEmpty)

        let fake = MP4SaverTests.FakeExport()
        let timeline = try makeTimeline(exporting: fake.make())
        try timeline.editor.apply(.split(at: seconds(10)))
        timeline.movePlayhead(to: seconds(20))
        timeline.editor.saveMP4()
        timeline.cutAtPlayhead()
        timeline.clickPiece(at: seconds(5))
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

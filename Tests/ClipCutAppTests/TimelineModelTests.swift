import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct TimelineModelTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "TimelineModelTests-\(UUID().uuidString)")

    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }

    /// A timeline over a recording of `length` seconds, 42 unless told, saved at 60 FPS.
    func makeTimeline(
        length: Double = 42, pixels: (width: Int, height: Int) = (1920, 1080), exporting: MP4Saver.Exporting? = nil,
        zooms: [ZoomRegion] = []
    ) throws -> TimelineModel {
        let package = folder.appendingPathComponent("Recording \(UUID().uuidString).clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: pixels.width, pixelHeight: pixels.height),
            duration: seconds(length), zoom: ZoomSettings(isEnabled: true, regions: zooms))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let autosave = ProjectAutosave(write: { _ in }, wait: {})
        let editor = EditorModel(
            try EditorPackage.open(package), autosave: autosave, folderName: "~/Movies/ClipCut", exporting: exporting,
            savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/ClipCut"), "~/Movies/ClipCut") })
        return TimelineModel(editor: editor)
    }

    func cuts(_ timeline: TimelineModel) -> [TimeRange] { timeline.editor.project.timeline.cuts.map(\.range) }
    func playhead(_ timeline: TimelineModel) throws -> MediaTime { try #require(timeline.editor.playback).playhead }

    @Test func startsWithNothingSelectedAndTheHint() throws {
        let timeline = try makeTimeline()
        #expect(timeline.selection == nil)
        #expect(timeline.readout == .hint)
        #expect(timeline.timecode == "00:00.00")
        #expect(timeline.total == "00:42.00")
        #expect(!timeline.canCut)
        #expect(!timeline.canPutBack)
        #expect(!timeline.cutLeavesTooLittle)
    }

    @Test func theFramesOnTheFilmHaveTheRecordingsShapeWithinReason() throws {
        #expect(try makeTimeline().frameAspect == 1920.0 / 1080)
        // A recording of a thin strip of screen still gets frames that can be seen.
        #expect(try makeTimeline(pixels: (4000, 200)).frameAspect == 4)
        #expect(try makeTimeline(pixels: (200, 4000)).frameAspect == 0.25)
    }

    @Test func theTimelineZoomsScrollsAndFitsAgain() throws {
        let timeline = try makeTimeline(length: 40)
        // Until the strip is on screen there is no width to zoom in.
        #expect(!timeline.canZoomIn)
        timeline.zoomIn()
        #expect(!timeline.canZoomOut)
        timeline.stripResized(to: 1400)
        #expect(timeline.scale == TimelineScale(pointsPerSecond: 35, origin: 0))
        #expect(timeline.canZoomIn)
        #expect(!timeline.canZoomOut)
        // The menu zooms around the playhead.
        timeline.movePlayhead(to: seconds(20))
        timeline.zoomIn()
        #expect(timeline.scale == TimelineScale(pointsPerSecond: 70, origin: -700))
        #expect(timeline.canZoomOut)
        // A pinch or a ⌘-scroll zooms around the pointer: 10 s of film is at the left edge.
        #expect(timeline.scrolled(.zoom(by: 2), atX: 0))
        #expect(timeline.scale == TimelineScale(pointsPerSecond: 140, origin: -1400))
        // A scroll moves along the film until its end, and then is not taken.
        #expect(timeline.scrolled(.move(by: 400), atX: 700))
        #expect(timeline.scale.origin == -1000)
        #expect(timeline.scrolled(.move(by: 5000), atX: 700))
        #expect(timeline.scale.origin == 0)
        #expect(!timeline.scrolled(.move(by: 5000), atX: 700))
        // A pointer past the strip's end counts as on it.
        #expect(timeline.place(atX: 2000) == seconds(10))
        #expect(timeline.place(atX: -50) == .zero)
        for _ in 0..<4 { timeline.zoomIn() }
        #expect(timeline.scale.pointsPerSecond == 600)
        #expect(!timeline.canZoomIn)
        timeline.fitTimeline()
        #expect(!timeline.canZoomOut)
        #expect(!timeline.scrolled(.move(by: -100), atX: 700))
        #expect(timeline.scale == TimelineScale(pointsPerSecond: 35, origin: 0))
    }

    @Test func aJumpOfThePlayheadOutOfViewBringsItToTheMiddleAndAPointerDoesNot() throws {
        let timeline = try makeTimeline(length: 40)
        timeline.stripResized(to: 1400)
        // 140 pt a second: the first 10 s show.
        #expect(timeline.scrolled(.zoom(by: 4), atX: 0))
        // A click in the ruler or on the film never moves the film under the pointer.
        timeline.movePlayhead(to: seconds(35))
        #expect(timeline.scale.origin == 0)
        // ↑ goes to the left handle, which shows: nothing moves. A cut out of view does.
        timeline.stepToStop(forward: false)
        #expect(timeline.scale.origin == 0)
        timeline.markSpan(from: seconds(30), to: seconds(32))
        timeline.cut()
        #expect(try playhead(timeline) == seconds(30))
        #expect(timeline.scale.x(of: timeline.playhead) == 700)
        // The keyboard moves the right handle, which is out of view: it is brought in, with
        // the second it trimmed between it and the right edge.
        timeline.nudgeTrim(.end, frames: -60)
        #expect(timeline.film.end == seconds(37))
        #expect(timeline.scale.x(of: timeline.film.end) == 1260)
        timeline.reveal(.zero)
        #expect(timeline.scale.origin == 0)
    }

    @Test(.timeLimit(.minutes(1))) func theZoomsButtonsFollowOnceTheFilmStandsStill() async throws {
        let timeline = try makeTimeline()
        timeline.stripResized(to: 1000)
        let fitted = timeline.viewport
        timeline.zoomIn()
        let closer = timeline.viewport
        #expect(timeline.scrolled(.move(by: -20), atX: 500))
        #expect(timeline.scrolled(.move(by: -20), atX: 500))
        #expect(timeline.restingViewport == fitted)
        // The end of the wait after a step that others followed changes nothing.
        timeline.viewStoodStill(1)
        #expect(timeline.restingViewport == fitted)
        timeline.viewStoodStill(3)
        #expect(timeline.restingViewport == timeline.viewport)
        #expect(timeline.restingViewport != closer)

        timeline.fitTimeline()
        #expect(timeline.restingViewport != fitted)
        while timeline.restingViewport != fitted { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The film jumps there once, and VoiceOver's outline is where the button is.
    @Test func theZoomsButtonsFollowAtOnceWhenTheKeyboardOrVoiceOverBringsOneIntoView() throws {
        let timeline = try makeTimeline()
        timeline.stripResized(to: 1000)
        #expect(timeline.scrolled(.zoom(by: 8), atX: 0))
        let before = timeline.viewport
        timeline.reveal(seconds(40))
        #expect(timeline.viewport != before)
        #expect(timeline.restingViewport == timeline.viewport)
        // Also one already in view: just after zooming in, more of its neighbours have room for
        // a button, and Tab must not pass them over.
        timeline.zoomIn()
        let closer = timeline.viewport
        #expect(timeline.restingViewport != closer)
        timeline.reveal(timeline.playhead)
        #expect(timeline.viewport == closer)
        #expect(timeline.restingViewport == closer)
        // And in the middle of a scroll.
        timeline.reveal(seconds(40))
        #expect(timeline.scrolled(.move(by: 5), atX: 500))
        #expect(timeline.restingViewport != timeline.viewport)
        timeline.reveal(seconds(40))
        #expect(timeline.restingViewport == timeline.viewport)
    }

    @Test func aPlayingPlayheadTurnsThePageUnlessTheFilmWasScrolledAwayFromIt() throws {
        let timeline = try makeTimeline(length: 40)
        let playback = try #require(timeline.editor.playback)
        timeline.stripResized(to: 1400)
        #expect(timeline.scrolled(.zoom(by: 4), atX: 0))
        // Playing from 9.5 s, half a second from the right edge of the first page.
        timeline.movePlayhead(to: seconds(9.5))
        playback.togglePlay(clock: 100)
        var old = timeline.playhead
        playback.tick(clock: 100.25)
        timeline.playheadPlayed(from: old)
        #expect(timeline.scale.origin == 0)
        old = timeline.playhead
        playback.tick(clock: 100.5)
        timeline.playheadPlayed(from: old)
        #expect(timeline.scale.origin == -1400)
        #expect(timeline.scale.x(of: timeline.playhead) == 0)
        // Two fingers move the film away to look at something else: it stays there.
        #expect(timeline.scrolled(.move(by: -2000), atX: 700))
        old = timeline.playhead
        playback.tick(clock: 101)
        timeline.playheadPlayed(from: old)
        #expect(timeline.scale.origin == -3400)
        // Nor is one the pointer holds in the ruler, or carries with a trim handle.
        timeline.reveal(timeline.playhead)
        let origin = timeline.scale.origin
        timeline.isPlayheadHeld = true
        old = timeline.playhead
        timeline.movePlayhead(to: timeline.place(atX: 1400))
        timeline.playheadPlayed(from: old)
        #expect(timeline.scale.origin == origin)
        timeline.isPlayheadHeld = false
        // Paused, a move of the playhead is not followed this way at all, and pausing
        // leaves the film where it is.
        playback.pause()
        timeline.playingChanged(false)
        #expect(timeline.scale.origin == origin)
        old = timeline.playhead
        timeline.movePlayhead(to: seconds(1))
        timeline.playheadPlayed(from: old)
        #expect(timeline.scale.origin == origin)
    }

    @Test func playingBringsThePlayheadIntoViewHoweverItStarts() throws {
        let timeline = try makeTimeline(length: 40)
        let playback = try #require(timeline.editor.playback)
        timeline.stripResized(to: 1400)
        #expect(timeline.scrolled(.zoom(by: 4), atX: 0))
        timeline.movePlayhead(to: seconds(2))
        #expect(timeline.scrolled(.move(by: -2800), atX: 700))
        #expect(timeline.scale.x(of: timeline.playhead) < 0)
        // The bar's Play or a click on the preview starts playing without a key.
        playback.togglePlay(clock: 100)
        timeline.playingChanged(playback.isPlaying)
        let x = timeline.scale.x(of: timeline.playhead)
        #expect(x >= 0 && x < 1400)
    }

    @Test func cuttingAMarkClosesTheFilmAndLandsThePlayheadOnTheSplice() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(16.2), to: seconds(12))
        #expect(timeline.mark == TimelineMark(start: seconds(12), end: seconds(16.2)))
        #expect(timeline.readout.text == "4.2 s marked, 00:12.00 to 00:16.20")
        #expect(timeline.canCut)
        timeline.cut()
        #expect(cuts(timeline) == [range(12, 16.2)])
        #expect(timeline.film.splices.map(\.position) == [seconds(12)])
        #expect(timeline.selection == nil)
        #expect(try playhead(timeline) == seconds(12))
        #expect(timeline.readout.text == "Cut 4.2 s. 0:38 left.")
        #expect(timeline.total == "00:37.80")
        // One step for Undo.
        timeline.editor.undo()
        #expect(cuts(timeline).isEmpty)
        #expect(!timeline.editor.canUndo)
    }

    @Test func aCutAndAPutBackSetTheFilmMovingAndOtherEditsDoNot() throws {
        let timeline = try makeTimeline()
        #expect(timeline.motion == nil)
        timeline.markSpan(from: seconds(10), to: seconds(14))
        timeline.cut()
        let closing = try #require(timeline.motion)
        #expect(closing.number == 1)
        #expect(closing.motion.closes)
        // Half way through, half of the 4 s is still on the film.
        #expect(closing.motion.timeline(at: 0.5).outputDuration == seconds(40))
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        timeline.putBack()
        let opening = try #require(timeline.motion)
        #expect(opening.number == 2)
        #expect(!opening.motion.closes)
        #expect(opening.motion.timeline(at: 1) == timeline.editor.project.timeline)
        // A trim and an Undo land where they are, and end a move that was on its way.
        timeline.movePlayhead(to: seconds(30))
        timeline.trimToPlayhead(.end)
        #expect(timeline.motion == nil)
        timeline.editor.undo()
        #expect(timeline.motion == nil)
        // The next move is a new one.
        timeline.markSpan(from: seconds(20), to: seconds(22))
        timeline.cut()
        #expect(timeline.motion?.number == 3)
        timeline.editor.undo()
        #expect(timeline.motion == nil)
    }

    @Test func theLineAboutACutGoesWhenItsTimeIsUpUnlessALaterCutReplacedIt() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.cut()
        timeline.markSpan(from: seconds(20), to: seconds(22))
        #expect(timeline.readout.text == "2.0 s marked, 00:20.00 to 00:22.00")
        timeline.cut()
        #expect(timeline.readout.text == "Cut 2.0 s. 0:36 left.")
        timeline.noticeEnded(1)
        #expect(timeline.readout.text == "Cut 2.0 s. 0:36 left.")
        timeline.noticeEnded(2)
        #expect(timeline.readout == .hint)
    }

    @Test func theLineAboutACutGoesWithTheCut() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.cut()
        timeline.editor.undo()
        #expect(timeline.readout == .hint)
    }

    @Test func aMarkAcrossASpliceJoinsItAndPutBackIsOneStepForUndo() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.cut(range(10, 14)))
        timeline.markSpan(from: seconds(8), to: seconds(12))
        timeline.cut()
        #expect(cuts(timeline) == [range(10, 14), range(8, 16)])
        let splice = try #require(timeline.film.splices.first)
        #expect(timeline.film.splices.count == 1)
        #expect(splice.removed == range(8, 16))

        timeline.selectSplice(splice.id)
        #expect(timeline.selection == .splice(splice.id))
        #expect(timeline.readout.text == "8.0 s cut here")
        #expect(timeline.canPutBack)
        #expect(try playhead(timeline) == seconds(8))

        timeline.putBack()
        #expect(cuts(timeline).isEmpty)
        #expect(timeline.selection == nil)
        #expect(try playhead(timeline) == seconds(8))
        timeline.editor.undo()
        #expect(cuts(timeline).count == 2)
        timeline.editor.undo()
        #expect(cuts(timeline) == [range(10, 14)])
    }

    @Test func deleteCutsAMarkOrPutsBackASplice() throws {
        let timeline = try makeTimeline()
        timeline.delete()
        #expect(!timeline.editor.canUndo)
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.delete()
        #expect(cuts(timeline) == [range(12, 16)])
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        timeline.delete()
        #expect(cuts(timeline).isEmpty)
    }

    @Test func aSecondClickOnASpliceOrAClickOnTheFilmLetsGo() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.cut(range(10, 14)))
        let id = try #require(timeline.film.splices.first).id
        timeline.selectSplice(id)
        timeline.selectSplice(id)
        #expect(timeline.selection == nil)
        timeline.selectSplice(id)
        // The film is in two pieces, so the click selects the one it is in.
        timeline.clickFilm(at: seconds(20))
        let piece = TimelineModel.Selection.piece(TimelineMark(start: seconds(10), end: seconds(38)))
        #expect(timeline.selection == piece)
        #expect(timeline.selectedSplice == nil)
        #expect(try playhead(timeline) == seconds(20))
        timeline.selectSplice("cut-99")
        #expect(timeline.selection == piece)
    }

    @Test func aCutThatLeavesTooLittleIsRefusedAndSaysWhy() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(0), to: seconds(41.8))
        #expect(!timeline.canCut)
        #expect(timeline.cutLeavesTooLittle)
        timeline.cut()
        #expect(cuts(timeline).isEmpty)
        #expect(timeline.mark != nil)
        timeline.moveMark(.end, to: seconds(41.5))
        #expect(timeline.canCut)
        #expect(!timeline.cutLeavesTooLittle)
    }

    @Test func theStatusLineSaysWhyCutIsOffUntilASaveHasSomethingNewer() async throws {
        let fake = MP4SaverTests.FakeExport()
        let timeline = try makeTimeline(exporting: fake.make())
        #expect(timeline.status == nil)
        #expect(timeline.cutTip == "Move the playhead to where you want to cut.")
        timeline.movePlayhead(to: seconds(20))
        #expect(timeline.cutTip == "Cut at the playhead (C)")
        timeline.markSpan(from: seconds(0), to: seconds(41.8))
        #expect(timeline.status == .tooLittleLeft)
        #expect(timeline.cutTip == "At least 0.5 s has to stay.")
        // A save has the line while it runs and when it ends, although the mark is still there.
        timeline.editor.saveMP4()
        #expect(!timeline.cutLeavesTooLittle)
        #expect(timeline.status == timeline.editor.saver.status)
        #expect(timeline.status?.text.hasPrefix("Saving ") == true)
        for _ in 0..<20 { await Task.yield() }
        fake.end(.failure(.cancelled))
        for _ in 0..<20 { await Task.yield() }
        #expect(timeline.mark != nil)
        #expect(timeline.status == .stopped)
        // Marking again is the newer thing, and a mark short enough gives the line back.
        timeline.moveMark(.end, to: seconds(41.7))
        #expect(timeline.status == .tooLittleLeft)
        timeline.moveMark(.end, to: seconds(41))
        #expect(timeline.status == .stopped)
        #expect(timeline.cutTip == "Cut out the marked span (C)")
    }

    @Test func iAndOMarkAtThePlayheadAndEscLetsGo() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(12))
        timeline.markAtPlayhead(.start)
        #expect(timeline.mark == TimelineMark(start: seconds(12), end: seconds(42)))
        timeline.movePlayhead(to: seconds(16))
        timeline.markAtPlayhead(.end)
        #expect(timeline.mark == TimelineMark(start: seconds(12), end: seconds(16)))
        timeline.clearSelection()
        #expect(timeline.selection == nil)
        #expect(!timeline.editor.canUndo)
    }

    @Test func iAndOMarkWhereThePlayheadIsOnAFilmWithATrimmedStart() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.trim(range(10, 42)))
        // 5 s into the finished video is 15 s along the film.
        try #require(timeline.editor.playback).seek(to: seconds(5))
        timeline.markAtPlayhead(.start)
        try #require(timeline.editor.playback).seek(to: seconds(8))
        timeline.markAtPlayhead(.end)
        #expect(timeline.mark == TimelineMark(start: seconds(15), end: seconds(18)))
        timeline.cut()
        #expect(cuts(timeline) == [range(15, 18)])
    }

    @Test func aMarkIsLetGoWhenTheTrimOrTheCutsChange() throws {
        let timeline = try makeTimeline()
        timeline.markSpan(from: seconds(12), to: seconds(16))
        try timeline.editor.apply(.trim(range(0, 41)))
        #expect(timeline.selection == nil)
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.editor.undo()
        #expect(timeline.selection == nil)
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.editor.redo()
        #expect(timeline.selection == nil)
    }

    @Test func editsToTheLookLeaveTheSelectionAndTheCutLineAlone() throws {
        let timeline = try makeTimeline()
        let mark = TimelineMark(start: seconds(12), end: seconds(16))
        timeline.markSpan(from: mark.start, to: mark.end)
        try timeline.editor.apply(.setPadding(0.1))
        #expect(timeline.mark == mark)
        timeline.editor.undo()
        #expect(timeline.mark == mark)
        // C still cuts it, and the line about the cut outlasts a change of padding.
        timeline.cut()
        #expect(cuts(timeline) == [range(12, 16)])
        try timeline.editor.apply(.setPadding(0.2))
        #expect(timeline.readout.text == "Cut 4.0 s. 0:38 left.")

        let splice = try #require(timeline.film.splices.first).id
        timeline.selectSplice(splice)
        try timeline.editor.apply(.setPadding(0.05))
        #expect(timeline.selection == .splice(splice))
        #expect(timeline.canPutBack)
    }

    @Test func aCutLandsOnTheFirstFrameAfterTheSplice() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        // 12.005 s is between two frames at 60 FPS.
        timeline.markSpan(from: seconds(12.005), to: seconds(16))
        timeline.cut()
        #expect(playback.playhead == playback.plan.time(ofFrame: 721))
        #expect(playback.playhead > seconds(12.005))
        // That frame shows the recording from after the cut.
        #expect(playback.sourceTime >= seconds(16))
        #expect(!playback.isPlaying)
    }

    @Test func aHandleDragIsOneStepAndThePlayheadKeepsItsPlaceOnTheFilm() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(20))
        timeline.markSpan(from: seconds(30), to: seconds(32))
        timeline.beginTrim(.start)
        #expect(timeline.selection == nil)
        #expect(timeline.trimming == .start)
        #expect(timeline.readout == .hint)
        timeline.dragTrim(to: seconds(1))
        timeline.dragTrim(to: seconds(5))
        #expect(timeline.editor.project.timeline.trim == range(5, 42))
        #expect(timeline.readout.text == "5.0 s trimmed from the start")
        // The same frame of the recording, 5 s earlier in the finished video.
        #expect(try playhead(timeline) == seconds(15))
        #expect(timeline.playhead == seconds(20))
        // A trim that passes the playhead takes it along.
        timeline.dragTrim(to: seconds(30))
        #expect(try playhead(timeline) == .zero)
        #expect(timeline.playhead == seconds(30))
        // And lets it go back when the handle returns.
        timeline.dragTrim(to: seconds(5))
        #expect(timeline.playhead == seconds(20))
        timeline.endTrim()
        #expect(timeline.trimming == nil)
        #expect(timeline.readout == .hint)
        timeline.editor.undo()
        #expect(timeline.editor.project.timeline.trim == range(0, 42))
        #expect(!timeline.editor.canUndo)
    }

    @Test func aHandleThatCarriesThePlayheadStillFollowsThePointer() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(20))
        let within = seconds(0.2)
        timeline.beginTrim(.start)
        // Near where the playhead was at the press, the handle snaps there.
        timeline.dragTrim(to: timeline.snapped(seconds(19.9), within: within))
        #expect(timeline.editor.project.timeline.trim == range(20, 42))
        // Past it, the handle carries the playhead and is not held on it.
        timeline.dragTrim(to: timeline.snapped(seconds(25), within: within))
        #expect(timeline.playhead == seconds(25))
        timeline.dragTrim(to: timeline.snapped(seconds(25.1), within: within))
        #expect(timeline.editor.project.timeline.trim == range(25.1, 42))
        timeline.endTrim()
        // With no handle held, the playhead where it is now is a place to snap to.
        #expect(timeline.snapped(seconds(25.15), within: within) == seconds(25.1))
        // The end handle the same way: dragged in past the playhead, it does not stick.
        timeline.editor.undo()
        timeline.movePlayhead(to: seconds(30))
        timeline.beginTrim(.end)
        timeline.dragTrim(to: timeline.snapped(seconds(28), within: within))
        timeline.dragTrim(to: timeline.snapped(seconds(27.9), within: within))
        #expect(timeline.editor.project.timeline.trim == range(0, 27.9))
        timeline.endTrim()
    }

    @Test func thePictureShowsTheEdgeUnderAHeldHandleAndThenThePlayheadAgain() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        timeline.movePlayhead(to: seconds(20))
        #expect(playback.pictureTime == seconds(20))
        // The left handle: the picture is the video's first frame, wherever the drag puts it.
        timeline.beginTrim(.start)
        #expect(playback.held == .firstFrame)
        #expect(playback.pictureTime == .zero)
        timeline.dragTrim(to: seconds(5))
        #expect(playback.pictureTime == .zero)
        #expect(playback.playhead == seconds(15))
        timeline.endTrim()
        #expect(playback.held == nil)
        #expect(playback.pictureTime == seconds(15))
        // The right handle: the last frame, which moves with the handle.
        timeline.beginTrim(.end)
        #expect(playback.pictureTime == playback.lastFrameTime)
        timeline.dragTrim(to: seconds(30))
        #expect(playback.lastFrameTime < seconds(25))
        #expect(playback.pictureTime == playback.lastFrameTime)
        #expect(playback.playhead == seconds(15))
        // A second release and Play both give the playhead back.
        timeline.endTrim()
        timeline.endTrim()
        #expect(playback.pictureTime == seconds(15))
        timeline.beginTrim(.end)
        playback.togglePlay(clock: 0)
        #expect(playback.held == nil)
        playback.pause()
        timeline.endTrim()
    }

    @Test func thePictureShowsTheFrameUnderADraggedEndOfTheMark() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        try timeline.editor.apply(.trim(range(2, 40)))
        timeline.movePlayhead(to: seconds(20))
        // A drag across the film: the picture follows the end that moves. Times in the
        // picture count from the left handle, 2 s into the film.
        timeline.markSpan(from: seconds(10), to: seconds(10.05))
        #expect(playback.held == nil)
        timeline.markSpan(from: seconds(10), to: seconds(14))
        #expect(playback.pictureTime == seconds(12))
        timeline.markSpan(from: seconds(10), to: seconds(6))
        #expect(playback.pictureTime == seconds(4))
        #expect(playback.playhead == seconds(18))
        timeline.markReleased()
        #expect(playback.held == nil)
        #expect(playback.pictureTime == seconds(18))
        // An edge of the mark: the frame under it, kept inside the video.
        timeline.moveMark(.end, to: seconds(30))
        #expect(playback.pictureTime == seconds(28))
        timeline.moveMark(.end, to: seconds(41))
        #expect(playback.pictureTime == playback.lastFrameTime)
        timeline.moveMark(.start, to: seconds(1))
        #expect(playback.pictureTime == .zero)
        timeline.markReleased()
        #expect(playback.pictureTime == seconds(18))
        // While it plays the picture is the video's, and a held handle is not let go by this.
        playback.togglePlay(clock: 0)
        timeline.moveMark(.end, to: seconds(20))
        #expect(playback.held == nil)
        playback.pause()
        timeline.beginTrim(.start)
        timeline.markReleased()
        #expect(playback.held == .firstFrame)
        timeline.endTrim()
    }

    @Test func aHandleThatCannotBeHeldLeavesThePictureAlone() async throws {
        let fake = MP4SaverTests.FakeExport()
        let timeline = try makeTimeline(exporting: fake.make())
        let playback = try #require(timeline.editor.playback)
        timeline.editor.saveMP4()
        timeline.beginTrim(.end)
        #expect(playback.held == nil)
        for _ in 0..<20 { await Task.yield() }
        fake.end(.failure(.cancelled))
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func aTrimTooSmallToReadAsATenthStillShowsTheHint() throws {
        let timeline = try makeTimeline()
        timeline.beginTrim(.start)
        timeline.dragTrim(to: seconds(0.04))
        #expect(timeline.editor.project.timeline.trim == range(0.04, 42))
        // Not "0.0 s trimmed from the start".
        #expect(timeline.readout == .hint)
        timeline.dragTrim(to: seconds(0.05))
        #expect(timeline.readout.text == "0.1 s trimmed from the start")
        timeline.endTrim()
    }

    @Test func aKeyPressedDuringAHandlesDragIsAStepOfItsOwn() throws {
        let span = TimeRange(start: seconds(20), end: seconds(22))
        let timeline = try makeTimeline(zooms: [ZoomRegion(id: "zoom-1", range: span, scale: 1.6)])
        timeline.beginTrim(.start)
        timeline.dragTrim(to: seconds(3))
        try timeline.editor.apply(.removeZoom(id: "zoom-1"))
        timeline.dragTrim(to: seconds(4))
        timeline.dragTrim(to: seconds(5))
        timeline.endTrim()
        timeline.editor.undo()
        #expect(timeline.editor.project.timeline.trim == range(3, 42))
        #expect(timeline.editor.project.zoom.regions.isEmpty)
        timeline.editor.undo()
        #expect(timeline.editor.project.zoom.regions.count == 1)
        timeline.editor.undo()
        #expect(!timeline.editor.canUndo)
    }

    @Test func aHandleDraggedBackToWhereItStartedLeavesNothingToUndo() throws {
        let timeline = try makeTimeline()
        timeline.beginTrim(.end)
        timeline.dragTrim(to: seconds(30))
        #expect(timeline.readout.text == "12.0 s trimmed from the end")
        timeline.dragTrim(to: seconds(99))
        timeline.endTrim()
        #expect(timeline.editor.project.timeline.trim == range(0, 42))
        #expect(!timeline.editor.canUndo)
        // Without a handle pressed a drag does nothing.
        timeline.dragTrim(to: seconds(10))
        #expect(!timeline.editor.canUndo)
    }

    @Test func bracketsTrimToThePlayheadAndADoubleClickGivesTheEndBack() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(10))
        timeline.trimToPlayhead(.start)
        #expect(timeline.editor.project.timeline.trim == range(10, 42))
        #expect(try playhead(timeline) == .zero)
        timeline.movePlayhead(to: seconds(30))
        timeline.trimToPlayhead(.end)
        #expect(timeline.editor.project.timeline.trim == range(10, 30))
        // The playhead cannot be in the trimmed end: it is on the last frame.
        #expect(try playhead(timeline) == #require(timeline.editor.playback).lastFrameTime)
        timeline.resetTrim(.start)
        timeline.resetTrim(.end)
        #expect(timeline.editor.project.timeline.trim == range(0, 42))
        timeline.resetTrim(.end)
        timeline.editor.undo()
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
    }

    @Test func thePlayheadStaysOnItsFrameThroughManySmallTrims() throws {
        let timeline = try makeTimeline()
        timeline.movePlayhead(to: seconds(20))
        // Sub-frame moves, as a slow drag makes them.
        timeline.beginTrim(.start)
        for step in 1...200 { timeline.dragTrim(to: MediaTime(nanoseconds: Int64(step) * 10_037_111)) }
        timeline.endTrim()
        #expect(abs((timeline.playhead - seconds(20)).nanoseconds) <= 8_333_334)
        // Frame nudges back out and in again land on the same frame.
        let before = timeline.playhead
        for _ in 0..<30 { timeline.nudgeTrim(.start, frames: -1) }
        for _ in 0..<30 { timeline.nudgeTrim(.start, frames: 1) }
        #expect(abs((timeline.playhead - before).nanoseconds) <= 8_333_334)
    }

    @Test func oOnTheLastFrameEndsTheMarkAtTheHandle() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        timeline.movePlayhead(to: seconds(40))
        timeline.markAtPlayhead(.start)
        playback.toEnd()
        timeline.markAtPlayhead(.end)
        // Not a frame short of it: a cut leaves no sliver after the splice.
        #expect(timeline.mark == TimelineMark(start: seconds(40), end: seconds(42)))
    }

    @Test func theRightBracketOnTheLastFrameTakesNothingOffTheEnd() throws {
        let timeline = try makeTimeline()
        try #require(timeline.editor.playback).toEnd()
        timeline.trimToPlayhead(.end)
        #expect(!timeline.editor.canUndo)
        // Trimmed to an earlier frame, the playhead is on the new last frame: again nothing.
        timeline.movePlayhead(to: seconds(30))
        timeline.trimToPlayhead(.end)
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
        timeline.trimToPlayhead(.end)
        #expect(timeline.editor.project.timeline.trim == range(0, 30))
    }

    @Test func undoAndRedoKeepThePlayheadOnItsMomentOfTheRecording() throws {
        let timeline = try makeTimeline()
        let playback = try #require(timeline.editor.playback)
        try timeline.editor.apply(.trim(range(10, 42)))
        timeline.movePlayhead(to: seconds(20))
        #expect(playback.sourceTime == seconds(20))
        timeline.editor.undo()
        #expect(playback.sourceTime == seconds(20))
        #expect(playback.playhead == seconds(20))
        timeline.editor.redo()
        #expect(playback.sourceTime == seconds(20))
        #expect(playback.playhead == seconds(10))
        // A cut before the playhead moves it earlier in the video, not in the recording.
        try timeline.editor.apply(.cut(range(12, 14)))
        #expect(playback.sourceTime == seconds(20))
        // A style edit leaves it alone.
        playback.step(frames: 1)
        let frame = playback.playhead
        try timeline.editor.apply(.setPadding(0.1))
        #expect(playback.playhead == frame)
        // It does not stop playing either. Undo of a cut does: the film moves under the playhead.
        playback.togglePlay(clock: 0)
        try timeline.editor.apply(.setPadding(0.2))
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(playback.isPlaying)
        timeline.editor.undo()
        #expect(cuts(timeline).isEmpty)
        #expect(!playback.isPlaying)
    }

    @Test func arrowsNudgeAHandleByFrames() throws {
        let timeline = try makeTimeline()
        timeline.nudgeTrim(.end, frames: -10)
        #expect(timeline.editor.project.timeline.trim.end == MediaTime(nanoseconds: 41_833_333_334))
        timeline.nudgeTrim(.start, frames: 1)
        #expect(timeline.editor.project.timeline.trim.start == MediaTime(nanoseconds: 16_666_666))
        timeline.nudgeTrim(.start, frames: -1)
        #expect(timeline.editor.project.timeline.trim.start == .zero)
    }

    @Test func arrowsStepBetweenTheHandlesAndSplices() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.cut(range(10, 14)))
        let playback = try #require(timeline.editor.playback)
        timeline.stepToStop(forward: true)
        #expect(playback.playhead == seconds(10))
        timeline.stepToStop(forward: true)
        #expect(playback.playhead == playback.lastFrameTime)
        timeline.stepToStop(forward: true)
        #expect(playback.playhead == playback.lastFrameTime)
        timeline.stepToStop(forward: false)
        #expect(playback.playhead == seconds(10))
        timeline.stepToStop(forward: false)
        #expect(playback.playhead == .zero)
        timeline.stepToStop(forward: false)
        #expect(playback.playhead == .zero)
    }

    @Test func edgesSnapToThePlayheadAndToSplices() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.cut(range(10, 14)))
        timeline.movePlayhead(to: seconds(20))
        #expect(timeline.snapped(seconds(10.1), within: seconds(0.2)) == seconds(10))
        #expect(timeline.snapped(seconds(19.9), within: seconds(0.2)) == seconds(20))
        #expect(timeline.snapped(seconds(15), within: seconds(0.2)) == seconds(15))
    }

    @Test func theTimelineTakesNoInputWhileAnMP4Saves() async throws {
        let fake = MP4SaverTests.FakeExport()
        let timeline = try makeTimeline(exporting: fake.make())
        try timeline.editor.apply(.cut(range(10, 14)))
        let before = timeline.editor.project
        timeline.editor.saveMP4()
        #expect(!timeline.takesEdits)
        timeline.markSpan(from: seconds(12), to: seconds(16))
        timeline.markAtPlayhead(.start)
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        #expect(timeline.selection == nil)
        timeline.beginTrim(.start)
        timeline.dragTrim(to: seconds(5))
        timeline.trimToPlayhead(.end)
        timeline.resetTrim(.end)
        timeline.nudgeTrim(.end, frames: -1)
        timeline.movePlayhead(to: seconds(20))
        timeline.stepToStop(forward: true)
        #expect(timeline.trimming == nil)
        #expect(timeline.editor.project == before)
        #expect(try playhead(timeline) == .zero)
        for _ in 0..<20 { await Task.yield() }
        fake.end(.failure(.cancelled))
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func aVeryShortRecordingTakesNoTrimOrMark() throws {
        let timeline = try makeTimeline(length: 0.4)
        #expect(timeline.readout == .tooShort)
        #expect(!timeline.takesEdits)
        timeline.markSpan(from: .zero, to: seconds(0.3))
        timeline.markAtPlayhead(.start)
        #expect(timeline.selection == nil)
        timeline.beginTrim(.end)
        timeline.dragTrim(to: seconds(0.2))
        timeline.trimToPlayhead(.end)
        timeline.nudgeTrim(.end, frames: -1)
        #expect(timeline.trimming == nil)
        #expect(!timeline.editor.canUndo)
    }

    /// Three zooms: at 5, 20 and 30 seconds, each 2 seconds long.
    let zooms = [(1, 5.0), (2, 20), (3, 30)].map { number, start in
        ZoomRegion(
            id: "zoom-\(number)",
            range: TimeRange(start: .milliseconds(Int64(start * 1000)), end: .milliseconds(Int64(start * 1000) + 2000)),
            scale: 1.6)
    }

    @Test func theKeyboardReachingAnotherPartLetsTheSelectionGo() throws {
        let timeline = try makeTimeline(zooms: zooms)
        timeline.selectZoom("zoom-1")
        timeline.keyboardReached(.zoom("zoom-1"))
        #expect(timeline.selection == .zoom("zoom-1"))
        // ⌫ is for zoom-2 now, so the bar no longer offers to remove zoom-1.
        timeline.keyboardReached(.zoom("zoom-2"))
        #expect(timeline.selection == nil)
        #expect(!timeline.canRemoveZoom)
        timeline.markSpan(from: seconds(10), to: seconds(14))
        timeline.keyboardReached(.zoom("zoom-2"))
        #expect(timeline.mark == nil)
        #expect(cuts(timeline).isEmpty)

        try timeline.editor.apply(.cut(range(10, 12)))
        let splice = try #require(timeline.film.splices.first)
        timeline.selectSplice(splice.id)
        timeline.keyboardReached(.splice(splice.id))
        #expect(timeline.selectedSplice != nil)
        timeline.keyboardReached(.zoom("zoom-1"))
        #expect(timeline.selection == nil)
    }

    @Test func ofTwoZoomsTooCloseOnlyTheLaterOneInTheListShows() throws {
        let spans = [("zoom-1", 5.0, 7.0), ("zoom-2", 5, 15), ("zoom-3", 2, 3)]
        let zooms = spans.map { ZoomRegion(id: $0.0, range: range($0.1, $0.2), scale: 1.6) }
        let timeline = try makeTimeline(zooms: zooms)
        #expect(timeline.zooms.map(\.id) == ["zoom-3", "zoom-2"])
        // The other is kept, and shows again once there is room.
        try timeline.editor.apply(.removeZoom(id: "zoom-2"))
        #expect(timeline.zooms.map(\.id) == ["zoom-3", "zoom-1"])
    }

    @Test func zoomsShowWhereTheirFootageIsOnTheFilm() throws {
        let timeline = try makeTimeline(zooms: zooms)
        #expect(timeline.zooms.map(\.span) == [range(5, 7), range(20, 22), range(30, 32)])
        // The first loses its second half, the second goes and the third moves up.
        try timeline.editor.apply(.cut(range(6, 26)))
        #expect(timeline.zooms.map(\.id) == ["zoom-1", "zoom-3"])
        #expect(timeline.zooms.map(\.span) == [range(5, 6), range(10, 12)])
        try timeline.editor.apply(.trim(range(5.5, 31)))
        #expect(timeline.zooms.map(\.span) == [range(5.5, 6), range(10, 11)])
        try timeline.editor.apply(.setZoomEnabled(false))
        #expect(timeline.zooms.isEmpty)
    }

    @Test func aClickOnAZoomSelectsItAndASecondLetsGo() throws {
        let timeline = try makeTimeline(zooms: zooms)
        try timeline.editor.apply(.trim(range(2, 42)))
        timeline.markSpan(from: seconds(10), to: seconds(12))
        timeline.selectZoom("zoom-2")
        #expect(timeline.mark == nil)
        #expect(timeline.selectedZoom?.span == range(20, 22))
        #expect(timeline.readout.text == "Zoom, 00:18.00 to 00:20.00")
        #expect(timeline.canRemoveZoom)
        // Where it is fully close.
        #expect(try playhead(timeline) == seconds(18.6))
        timeline.selectZoom("zoom-2")
        #expect(timeline.selection == nil)
        timeline.selectZoom("zoom-2")
        #expect(timeline.press(.escape))
        #expect(timeline.selection == nil)
        timeline.selectZoom("zoom-9")
        #expect(timeline.selection == nil)
    }

    @Test func selectingAZoomThatStartsOutOfViewBringsItsClosePartIn() throws {
        let timeline = try makeTimeline(zooms: zooms)
        timeline.stripResized(to: 420)
        #expect(timeline.scrolled(.zoom(by: 40), atX: 0))
        // 21 s, the middle of the second zoom, is at the strip's left edge.
        #expect(timeline.scrolled(.move(by: -21 * 400), atX: 0))
        #expect(timeline.scale.x(of: seconds(20.6)) < 0)
        timeline.selectZoom("zoom-2")
        #expect((0...420).contains(timeline.scale.x(of: seconds(20.6))))
    }

    @Test func deleteRemovesTheSelectedZoomAndOnlyUndoBringsItBack() throws {
        let timeline = try makeTimeline(zooms: zooms)
        timeline.selectZoom("zoom-2")
        #expect(timeline.press(.delete))
        #expect(timeline.zooms.map(\.id) == ["zoom-1", "zoom-3"])
        #expect(timeline.selection == nil)
        #expect(timeline.readout.text == "Zoom removed. 2 left.")
        #expect(timeline.said?.speech == .zoomRemoved(left: 2))
        // Off and on again it stays removed.
        try timeline.editor.apply(.setZoomEnabled(false))
        try timeline.editor.apply(.setZoomEnabled(true))
        #expect(timeline.zooms.count == 2)
        for _ in 0..<3 { timeline.editor.undo() }
        #expect(timeline.zooms.count == 3)
        // The line about it goes with it, and it is not selected again.
        #expect(timeline.readout == .hint)
        timeline.remove(zoom: "zoom-1")
        timeline.remove(zoom: "zoom-2")
        timeline.remove(zoom: "zoom-3")
        #expect(timeline.readout.text == "Zoom removed. None left.")
        timeline.noticeEnded(4)
        #expect(timeline.readout == .hint)
    }

    @Test func aZoomIsLetGoWhenTheZoomsAreTurnedOffOrItsFootageIsCut() throws {
        let timeline = try makeTimeline(zooms: zooms)
        timeline.selectZoom("zoom-1")
        try timeline.editor.apply(.setZoomEnabled(false))
        #expect(timeline.selection == nil)
        #expect(!timeline.canRemoveZoom)
        #expect(!timeline.press(.escape))
        try timeline.editor.apply(.setZoomEnabled(true))
        #expect(timeline.selection == nil)
        timeline.selectZoom("zoom-3")
        // An edit to the look leaves it.
        try timeline.editor.apply(.setPadding(0.2))
        #expect(timeline.selectedZoom?.id == "zoom-3")
        try timeline.editor.apply(.cut(range(29, 33)))
        #expect(timeline.selection == nil)
    }
}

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
    func makeTimeline(length: Double = 42, exporting: MP4Saver.Exporting? = nil) throws -> TimelineModel {
        let package = folder.appendingPathComponent("Recording \(UUID().uuidString).clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: seconds(length))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let autosave = ProjectAutosave(write: { _ in }, wait: {})
        let editor = EditorModel(
            try EditorPackage.open(package), autosave: autosave, folderName: "~/Movies/ClipCut", exporting: exporting,
            saveFolder: (URL(fileURLWithPath: "/Users/someone/Movies/ClipCut"), "~/Movies/ClipCut"))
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
        timeline.clickFilm(at: seconds(20))
        #expect(timeline.selection == nil)
        #expect(try playhead(timeline) == seconds(20))
        timeline.selectSplice("cut-99")
        #expect(timeline.selection == nil)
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
        timeline.movePlayhead(to: seconds(20))
        #expect(timeline.editor.project == before)
        #expect(try playhead(timeline) == .zero)
        for _ in 0..<20 { await Task.yield() }
        fake.end(.failure(.cancelled))
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func aVeryShortRecordingTakesNoMark() throws {
        let timeline = try makeTimeline(length: 0.4)
        #expect(timeline.readout == .tooShort)
        #expect(!timeline.takesEdits)
        timeline.markSpan(from: .zero, to: seconds(0.3))
        timeline.markAtPlayhead(.start)
        #expect(timeline.selection == nil)
        #expect(!timeline.editor.canUndo)
    }
}

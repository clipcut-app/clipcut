import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

/// Zooms added and changed on the timeline.
@MainActor @Suite struct TimelineZoomTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "TimelineZoomTests-\(UUID().uuidString)")

    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }

    func clickZoom(_ number: Int, _ start: Double, _ end: Double, scale: Double = 1.6) -> ZoomRegion {
        ZoomRegion(id: "zoom-\(number)", range: range(start, end), scale: scale)
    }

    /// A timeline over a recording of 40 seconds, saved at 60 FPS.
    func makeTimeline(
        zooms: [ZoomRegion] = [], isZoomOn: Bool = true, hasPointerData: Bool = true
    ) throws -> TimelineModel {
        let package = folder.appendingPathComponent("Recording \(UUID().uuidString).clipcut")
        let project = Project(
            recording: Recording(
                video: "media/screen.mov", events: hasPointerData ? "media/events.jsonl" : nil, pixelWidth: 1920,
                pixelHeight: 1080),
            duration: seconds(40), zoom: ZoomSettings(isEnabled: isZoomOn, regions: zooms))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let autosave = ProjectAutosave(write: { _ in }, wait: {})
        return TimelineModel(editor: EditorModel(try EditorPackage.open(package), autosave: autosave))
    }

    func playhead(_ timeline: TimelineModel) throws -> MediaTime { try #require(timeline.editor.playback).playhead }
    func picture(_ timeline: TimelineModel) throws -> MediaTime { try #require(timeline.editor.playback).pictureTime }
    func ranges(_ timeline: TimelineModel) -> [TimeRange] { timeline.editor.project.zoom.regions.map(\.range) }

    // MARK: Add

    @Test func aZoomIsAddedAtThePlayheadAndSelected() throws {
        let timeline = try makeTimeline(isZoomOn: false)
        #expect(!timeline.hasZoomLane)
        timeline.movePlayhead(to: seconds(10))
        #expect(timeline.canAddZoom)
        #expect(timeline.addZoomTip == "Zoom in here (A)")
        timeline.addZoom()
        let zoom = try #require(timeline.editor.project.zoom.regions.first)
        #expect(zoom.range == range(9.4, 12.4))
        #expect(zoom.scale == 1.6)
        #expect(zoom.isAdded)
        // It follows the pointer.
        #expect(zoom.focus == nil)
        #expect(timeline.selection == .zoom(zoom.id))
        #expect(try playhead(timeline) == seconds(10))
        // It plays and shows with Zoom in on clicks off.
        #expect(timeline.hasZoomLane)
        #expect(timeline.zooms.map(\.id) == [zoom.id])
        #expect(timeline.readout.text == "Zoom, 00:09.40 to 00:12.40")
        #expect(timeline.said?.speech.text == "Zoom added, 9.4 to 12.4 seconds.")
        #expect(!timeline.canAddZoom)
        #expect(timeline.addZoomTip == "There is a zoom here already.")
        timeline.editor.undo()
        #expect(timeline.zooms.isEmpty)
        #expect(timeline.selection == nil)
        #expect(!timeline.editor.canUndo)
    }

    @Test func withoutPointerDataANewZoomIsHeldStill() throws {
        let timeline = try makeTimeline(hasPointerData: false)
        timeline.addZoom()
        #expect(timeline.editor.project.zoom.regions.map(\.focus) == [NormalizedPoint(x: 0.5, y: 0.5)])
    }

    @Test func aZoomIsAddedOverAMarkOrAPiece() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 12, 14)])
        timeline.markSpan(from: seconds(11), to: seconds(18))
        #expect(timeline.addZoomTip == "Zoom in on the marked span (A)")
        timeline.addZoom()
        // The one under it is kept, but doesn't play.
        #expect(ranges(timeline) == [range(12, 14), range(11, 18)])
        #expect(timeline.zooms.map(\.span) == [range(11, 18)])
        #expect(timeline.mark == nil)
        #expect(try playhead(timeline) == seconds(11.6))

        try timeline.editor.apply(.split(at: seconds(20)))
        try timeline.editor.apply(.split(at: seconds(30)))
        timeline.clickFilm(at: seconds(25))
        #expect(timeline.selectedPiece != nil)
        timeline.addZoom()
        #expect(ranges(timeline).last == range(20, 30))

        timeline.markSpan(from: seconds(1), to: seconds(1.5))
        #expect(!timeline.canAddZoom)
        #expect(timeline.addZoomTip == "A zoom needs at least 1 s.")
        timeline.addZoom()
        #expect(ranges(timeline).count == 3)
        #expect(timeline.mark != nil)
    }

    @Test func addingPausesAndStaysOnWhileTheVideoPlays() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 7), clickZoom(2, 8, 10)])
        let playback = try #require(timeline.editor.playback)
        timeline.movePlayhead(to: seconds(7.5))
        #expect(timeline.addZoomTip == "No room between these two zooms.")
        playback.togglePlay(clock: 0)
        #expect(timeline.canAddZoom)
        timeline.movePlayhead(to: seconds(20))
        playback.togglePlay(clock: 0)
        timeline.addZoom()
        #expect(!playback.isPlaying)
        #expect(timeline.zooms.count == 3)
    }

    // MARK: Select

    @Test func selectingShowsAZoomFullyClose() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        timeline.selectZoom("zoom-1")
        #expect(try playhead(timeline) == seconds(5.6))
        // Where it is close already, the playhead stays.
        timeline.movePlayhead(to: seconds(21.5))
        timeline.selectZoom("zoom-2")
        #expect(try playhead(timeline) == seconds(21.5))
        timeline.movePlayhead(to: seconds(20.2))
        timeline.selectZoom("zoom-2")
        timeline.selectZoom("zoom-2")
        #expect(try playhead(timeline) == seconds(20.6))
    }

    @Test func aZoomStaysSelectedThroughItsEditsAndUndo() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        timeline.selectZoom("zoom-1")
        try timeline.editor.apply(.setZoomScale(id: "zoom-1", scale: 2))
        try timeline.editor.apply(.removeZoom(id: "zoom-2"))
        #expect(timeline.selectedZoom?.scale == 2)
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(timeline.selectedZoom?.scale == 1.6)
        // Once it is gone it is let go, also when it comes back.
        try timeline.editor.apply(.removeZoom(id: "zoom-1"))
        #expect(timeline.selection == nil)
        timeline.editor.undo()
        #expect(timeline.selection == nil)
    }

    // MARK: Drag

    @Test func aDragIsOneStepAndShowsHowTheZoomLooks() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        timeline.beginZoomDrag("zoom-1", .whole)
        #expect(timeline.selection == .zoom("zoom-1"))
        timeline.dragZoom(by: seconds(2), snappingWithin: .zero)
        #expect(ranges(timeline)[0] == range(7, 10))
        #expect(timeline.readout.text == "Zoom, 00:07.00 to 00:10.00")
        #expect(try picture(timeline) == seconds(7.6))
        #expect(try playhead(timeline) == .zero)
        // It stops half a second short of the next zoom, and comes back with the pointer.
        timeline.dragZoom(by: seconds(20), snappingWithin: .zero)
        #expect(ranges(timeline)[0] == range(16.5, 19.5))
        timeline.dragZoom(by: seconds(3), snappingWithin: .zero)
        #expect(ranges(timeline)[0] == range(8, 11))
        #expect(timeline.said == nil)
        timeline.endZoomDrag()
        #expect(try picture(timeline) == seconds(8.6))
        #expect(try playhead(timeline) == seconds(8.6))
        #expect(timeline.said?.speech.text == "Zoom, 8 to 11 seconds.")
        timeline.editor.undo()
        #expect(ranges(timeline)[0] == range(5, 8))
        #expect(!timeline.editor.canUndo)
        #expect(timeline.selection == .zoom("zoom-1"))
    }

    @Test func aDraggedEndShowsTheFrameUnderIt() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8)])
        timeline.beginZoomDrag("zoom-1", .end(.end))
        timeline.dragZoom(by: seconds(4), snappingWithin: .zero)
        #expect(ranges(timeline) == [range(5, 12)])
        #expect(try picture(timeline) == seconds(12))
        timeline.endZoomDrag()
        timeline.beginZoomDrag("zoom-1", .end(.start))
        timeline.dragZoom(by: seconds(-2), snappingWithin: .zero)
        #expect(ranges(timeline) == [range(3, 12)])
        #expect(try picture(timeline) == seconds(3))
        timeline.endZoomDrag()
        // The playhead was in the close part already.
        #expect(try playhead(timeline) == seconds(5.6))
    }

    @Test func aDragSnapsToThePlayheadLinesAndHandles() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8)])
        try timeline.editor.apply(.split(at: seconds(15)))
        timeline.movePlayhead(to: seconds(20))
        timeline.beginZoomDrag("zoom-1", .whole)
        timeline.dragZoom(by: seconds(6.9), snappingWithin: seconds(0.2))
        #expect(ranges(timeline) == [range(12, 15)])
        timeline.dragZoom(by: seconds(14.9), snappingWithin: seconds(0.2))
        #expect(ranges(timeline) == [range(20, 23)])
        timeline.dragZoom(by: seconds(14.9), snappingWithin: .zero)
        #expect(ranges(timeline) == [range(19.9, 22.9)])
        timeline.dragZoom(by: seconds(-4.9), snappingWithin: seconds(0.2))
        #expect(ranges(timeline) == [range(0, 3)])
    }

    @Test func aZoomDraggedBackToWhereItWasLeavesNothingToUndo() throws {
        // It ends in footage that is cut, which it keeps.
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 10.5)])
        try timeline.editor.apply(.cut(range(10, 20)))
        timeline.beginZoomDrag("zoom-1", .whole)
        timeline.dragZoom(by: seconds(1), snappingWithin: .zero)
        timeline.dragZoom(by: .zero, snappingWithin: .zero)
        timeline.endZoomDrag()
        #expect(ranges(timeline) == [range(5, 10.5)])
        timeline.editor.undo()
        #expect(timeline.editor.project.timeline.cuts.isEmpty)
    }

    @Test func anEditDuringADragIsAStepOfItsOwn() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8)])
        timeline.beginZoomDrag("zoom-1", .whole)
        timeline.dragZoom(by: seconds(1), snappingWithin: .zero)
        try timeline.editor.apply(.setPadding(0.1))
        timeline.dragZoom(by: seconds(2), snappingWithin: .zero)
        timeline.dragZoom(by: seconds(3), snappingWithin: .zero)
        timeline.editor.undo()
        #expect(ranges(timeline) == [range(6, 9)])
        // A zoom removed under the pointer is not dragged on.
        timeline.removeZoom()
        timeline.dragZoom(by: seconds(3), snappingWithin: .zero)
        timeline.endZoomDrag()
        #expect(ranges(timeline).isEmpty)
    }

    // MARK: Keys

    @Test func aHeldKeyMovesTheZoomInOneStep() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8)])
        timeline.selectZoom("zoom-1")
        timeline.nudgeZoom(frames: 60)
        timeline.nudgeZoom(frames: 60, isRepeat: true)
        #expect(ranges(timeline) == [range(7, 10)])
        #expect(try playhead(timeline) == seconds(7.6))
        // Said once the key has been let go for a moment.
        #expect(timeline.said == nil)
        let speech = TimelineSpeech.zoomChanged(from: seconds(7), to: seconds(10))
        timeline.zoomStoodStill(1, say: speech)
        #expect(timeline.said == nil)
        timeline.zoomStoodStill(2, say: speech)
        #expect(timeline.said?.speech == speech)
        timeline.nudgeZoom(frames: -60, rightEndOnly: true)
        #expect(ranges(timeline) == [range(7, 9)])
        timeline.editor.undo()
        #expect(ranges(timeline) == [range(7, 10)])
        timeline.editor.undo()
        #expect(ranges(timeline) == [range(5, 8)])
        #expect(!timeline.editor.canUndo)
        // A frame at a time, against an edge, there is nowhere to go and nothing to undo.
        timeline.nudgeZoom(frames: -600)
        let undone = timeline.editor.edits
        timeline.nudgeZoom(frames: -1)
        #expect(timeline.editor.edits == undone)
    }

    @Test func arrowsChangeTheZoomWithTheKeyboard() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        func press(_ arrow: ZoomArrow, shift: Bool = false, command: Bool = false, isRepeat: Bool = false) -> Bool {
            timeline.press(arrow, onZoom: "zoom-1", shift: shift, command: command, isRepeat: isRepeat)
        }
        // It is selected first, in place of another.
        timeline.selectZoom("zoom-2")
        #expect(press(.right, shift: true))
        #expect(timeline.selection == .zoom("zoom-1"))
        #expect(ranges(timeline)[0] == range(6, 9))
        #expect(press(.left, shift: true, command: true))
        #expect(ranges(timeline)[0] == range(6, 8))
        #expect(press(.up))
        #expect(press(.up, isRepeat: true))
        #expect(timeline.zooms[0].scale == 1.8)
        #expect(press(.down))
        #expect(timeline.zooms[0].scale == 1.7)
        timeline.zoomStoodStill(5, say: .zoomLevel(1.7))
        #expect(timeline.said?.speech.text == "1.7 times")
        #expect(!press(.up, command: true))
        for _ in 0..<4 { timeline.editor.undo() }
        #expect(!timeline.editor.canUndo)
        #expect(timeline.editor.project.zoom.regions[0] == clickZoom(1, 5, 8))
        #expect(!timeline.press(.up, onZoom: "zoom-9", shift: false, command: false, isRepeat: false))
    }

    @Test func aAddsAZoomAndEscLetsItGo() throws {
        let timeline = try makeTimeline()
        let focus = EditorFocus()
        #expect(!focus.canAddZoom)
        focus.timeline = timeline
        #expect(focus.canAddZoom)
        #expect(timeline.press(.addZoom))
        #expect(timeline.selectedZoom != nil)
        #expect(!focus.canAddZoom)
        #expect(timeline.press(.escape))
        #expect(timeline.selection == nil)
        timeline.zoomWholeVideo(with: try #require(timeline.zooms.first).id)
        #expect(timeline.zooms.map(\.span) == [range(0, 40)])
    }

    // MARK: Settings

    @Test func theLevelIsTheSelectedZoomsAndADragOfItIsOneStep() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22, scale: 3)])
        let inspector = InspectorModel(editor: timeline.editor, timeline: timeline)
        #expect(!inspector.isEnabled(.level))
        timeline.selectZoom("zoom-2")
        #expect(inspector.isEnabled(.level))
        #expect(inspector.value(of: .level) == 3)
        timeline.movePlayhead(to: seconds(2))
        for x in [200.0, 150, 100] { inspector.drag(.level, toX: x, width: 300) }
        inspector.endDrag()
        #expect(timeline.zooms.map(\.scale) == [1.6, 2])
        // It shows where the zoom is fully close.
        #expect(try playhead(timeline) == seconds(20.6))
        #expect(timeline.selection == .zoom("zoom-2"))
        timeline.editor.undo()
        #expect(timeline.zooms.map(\.scale) == [1.6, 3])
        #expect(!timeline.editor.canUndo)
        inspector.beginTyping(.level)
        inspector.typed = "2.5"
        inspector.endTyping()
        #expect(timeline.zooms.map(\.scale) == [1.6, 2.5])
        inspector.step(.level, by: -1)
        #expect(timeline.zooms.map(\.scale) == [1.6, 2.4])
        // Typed for a zoom that is no longer selected, it goes to none.
        inspector.beginTyping(.level)
        inspector.typed = "4"
        timeline.clearSelection()
        inspector.endTyping()
        #expect(timeline.zooms.map(\.scale) == [1.6, 2.4])
    }

    @Test func aZoomHeldStillKeepsWhatItShows() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8)])
        let recording = timeline.editor.project.recording
        let events = [InputEvent(time: .zero, kind: .move(x: 1440, y: 540))]
        timeline.editor.pointerDataRead(
            isEmpty: false, hasClicks: true, track: PointerTrack(events: events, recording: recording))
        #expect(!timeline.followsPointer)
        timeline.selectZoom("zoom-1")
        #expect(timeline.followsPointer)
        // At the zoom's start the picture is still whole, so it is asked where it is close.
        timeline.movePlayhead(to: seconds(5))
        timeline.setFollowsPointer(false)
        // As far right as 1.6× goes.
        let focus = try #require(timeline.selectedRegion?.focus)
        #expect(abs(focus.x - (1 - 0.5 / 1.6)) < 0.001)
        #expect(abs(focus.y - 0.5) < 0.001)
        #expect(!timeline.followsPointer)
        timeline.setFollowsPointer(true)
        #expect(timeline.selectedRegion?.focus == nil)
        timeline.editor.undo()
        #expect(timeline.selectedRegion?.focus == focus)
    }

    @Test func withoutPointerDataAZoomStaysHeldStill() throws {
        let timeline = try makeTimeline(hasPointerData: false)
        timeline.addZoom()
        #expect(!timeline.followsPointer)
        #expect(!timeline.canSetFollowing)
        timeline.setFollowsPointer(true)
        #expect(!timeline.followsPointer)
    }

    // MARK: The picture

    /// A zoom held still at 2×, looking at the middle.
    func makeStill() throws -> (TimelineModel, PreviewZoomModel) {
        var still = clickZoom(1, 5, 8, scale: 2)
        still.focus = NormalizedPoint(x: 0.5, y: 0.5)
        let timeline = try makeTimeline(zooms: [still, clickZoom(2, 20, 22)])
        let preview = PreviewZoomModel(editor: timeline.editor, timeline: timeline)
        preview.fit = PreviewFit(
            stage: CGSize(width: 864, height: 564), savedWidth: 1920, savedHeight: 1080, scale: 2)
        return (timeline, preview)
    }

    func focus(_ timeline: TimelineModel) throws -> [Double] {
        let focus = try #require(timeline.selectedRegion?.focus)
        return [focus.x, focus.y].map { ($0 * 10_000).rounded() / 10_000 }
    }

    @Test func aDragOnThePictureChoosesWhatAStillZoomShows() throws {
        let (timeline, preview) = try makeStill()
        #expect(!preview.movesVideo)
        timeline.selectZoom("zoom-1")
        #expect(preview.movesVideo)
        let size = CGSize(width: 800, height: 400)
        // Under 3 pt it is a click.
        preview.pressed(at: CGPoint(x: 400, y: 200), recording: size)
        preview.dragged(to: CGPoint(x: 402, y: 200))
        #expect(preview.released())
        #expect(!timeline.editor.canUndo)
        // A tenth of the recording on screen is a twentieth of it at 2×. What was pressed stays
        // under the pointer.
        preview.pressed(at: CGPoint(x: 400, y: 200), recording: size)
        preview.dragged(to: CGPoint(x: 440, y: 200))
        preview.dragged(to: CGPoint(x: 480, y: 160))
        #expect(try focus(timeline) == [0.45, 0.55])
        // It stops at the recording's edge, and comes back with the pointer.
        preview.dragged(to: CGPoint(x: 4000, y: 200))
        #expect(try focus(timeline) == [0.25, 0.5])
        preview.dragged(to: CGPoint(x: 480, y: 200))
        #expect(try focus(timeline) == [0.45, 0.5])
        #expect(!preview.released())
        timeline.editor.undo()
        #expect(try focus(timeline) == [0.5, 0.5])
        #expect(!timeline.editor.canUndo)
        #expect(preview.zoom == PreviewZoom())
    }

    @Test func aDragOnlyLooksAroundWhileThePreviewIsZoomedInOrInFullScreen() throws {
        let (timeline, preview) = try makeStill()
        timeline.selectZoom("zoom-1")
        // The full-screen preview hands over no size.
        preview.pressed(at: CGPoint(x: 400, y: 200))
        preview.dragged(to: CGPoint(x: 480, y: 200))
        #expect(preview.released())
        #expect(!preview.press(.look(x: 1, y: 0), isRepeat: false, isFullScreen: true))
        preview.step(closer: true)
        #expect(!preview.movesVideo)
        preview.pressed(at: CGPoint(x: 400, y: 200), recording: CGSize(width: 800, height: 400))
        preview.dragged(to: CGPoint(x: 480, y: 200))
        #expect(!preview.released())
        #expect(preview.press(.look(x: 1, y: 0), isRepeat: false))
        let looked = preview.zoom
        // ⇧⌥ with an arrow is taken and does nothing.
        #expect(preview.press(.look(x: 1, y: 0, isFar: true), isRepeat: false))
        #expect(preview.zoom == looked)
        #expect(try focus(timeline) == [0.5, 0.5])
        #expect(!timeline.editor.canUndo)
    }

    @Test func optionArrowsMoveWhatAStillZoomShowsInOneStepAKey() throws {
        let (timeline, preview) = try makeStill()
        // Nothing is selected, and then a zoom that follows the pointer.
        #expect(!preview.press(.look(x: 1, y: 0), isRepeat: false))
        timeline.selectZoom("zoom-2")
        #expect(!preview.press(.look(x: 1, y: 0), isRepeat: false))
        timeline.selectZoom("zoom-1")
        #expect(preview.press(.look(x: 1, y: 0), isRepeat: false))
        #expect(preview.press(.look(x: 1, y: 0), isRepeat: true))
        #expect(try focus(timeline) == [0.52, 0.5])
        #expect(preview.press(.look(x: 0, y: -1, isFar: true), isRepeat: false))
        #expect(try focus(timeline) == [0.52, 0.4])
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(try focus(timeline) == [0.5, 0.5])
        #expect(!timeline.editor.canUndo)
        // At the edge there is nowhere further to look.
        for _ in 0..<4 { #expect(preview.press(.look(x: -1, y: 0, isFar: true), isRepeat: true)) }
        #expect(try focus(timeline) == [0.25, 0.5])
    }

    @Test func atTheEdgeAfterALowerLevelAnArrowChangesNothing() throws {
        let (timeline, preview) = try makeStill()
        timeline.selectZoom("zoom-1")
        try timeline.editor.apply(.setZoomFocus(id: "zoom-1", focus: NormalizedPoint(x: 0.875, y: 0.5)))
        try timeline.editor.apply(.setZoomScale(id: "zoom-1", scale: 1.6))
        let edits = timeline.editor.edits
        #expect(preview.press(.look(x: 1, y: 0), isRepeat: false))
        // Its place for a closer level is kept.
        #expect(try focus(timeline) == [0.875, 0.5])
        #expect(timeline.editor.edits == edits)
    }

    // MARK: A level being typed

    func levels(_ timeline: TimelineModel) -> [Double] { timeline.editor.project.zoom.regions.map(\.scale) }

    /// The editor in front, with 3 typed as the level of the first zoom and not applied yet.
    func typeLevel() throws -> (focus: EditorFocus, timeline: TimelineModel, inspector: InspectorModel) {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        let inspector = InspectorModel(editor: timeline.editor, timeline: timeline)
        let focus = EditorFocus()
        (focus.model, focus.timeline, focus.inspector) = (timeline.editor, timeline, inspector)
        timeline.selectZoom("zoom-1")
        timeline.movePlayhead(to: seconds(30))
        inspector.beginTyping(.level)
        inspector.typed = "3"
        return (focus, timeline, inspector)
    }

    @Test func aTypedLevelStaysWithItsZoomWhenTheMenuAddsAnother() throws {
        let (focus, timeline, inspector) = try typeLevel()
        #expect(focus.canAddZoom)
        focus.addZoom()
        #expect(inspector.typing == nil)
        inspector.endTyping()
        // The new one is where the playhead was, and is the one selected.
        #expect(levels(timeline) == [3, 1.6, 1.6])
        #expect(timeline.selectedZoom?.span == range(29.4, 32.4))
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(levels(timeline) == [1.6, 1.6])
    }

    @Test func aTypedLevelIsGoneWithItsZoom() throws {
        let (focus, timeline, inspector) = try typeLevel()
        focus.removeZoom()
        #expect(inspector.typing == nil)
        timeline.selectZoom("zoom-2")
        #expect(inspector.typing == nil)
        inspector.endTyping()
        #expect(timeline.zooms.map(\.scale) == [1.6])
    }

    /// As VoiceOver can, which doesn't go through the menu.
    @Test func aFieldIsNotOpenForAnotherZoomAndItsTextIsDropped() throws {
        let (_, timeline, inspector) = try typeLevel()
        timeline.selectZoom("zoom-2")
        #expect(inspector.typing == nil)
        let playhead = try playhead(timeline)
        inspector.endTyping()
        #expect(levels(timeline) == [1.6, 1.6])
        #expect(try self.playhead(timeline) == playhead)
        timeline.selectZoom("zoom-1")
        #expect(inspector.typing == nil)
    }

    @Test func typedPaddingIsAppliedBeforeAZoomTakesItsPlace() throws {
        let timeline = try makeTimeline()
        let inspector = InspectorModel(editor: timeline.editor, timeline: timeline)
        let focus = EditorFocus()
        (focus.model, focus.timeline, focus.inspector) = (timeline.editor, timeline, inspector)
        timeline.movePlayhead(to: seconds(10))
        inspector.beginTyping(.padding)
        inspector.typed = "40"
        focus.addZoom()
        #expect(inspector.value(of: .padding) == 40)
        timeline.clearSelection()
        #expect(inspector.typing == nil)
    }

    // MARK: All of it

    @Test func wholeVideoPlaysFromEndToEndInPlaceOfTheOthers() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8), clickZoom(2, 20, 22)])
        timeline.selectZoom("zoom-1")
        #expect(timeline.canZoomWholeVideo)
        timeline.zoomWholeVideo()
        #expect(timeline.zooms.map(\.span) == [range(0, 40)])
        #expect(timeline.selection == .zoom("zoom-1"))
        #expect(!timeline.canZoomWholeVideo)
        #expect(try playhead(timeline) == seconds(5.6))
        // It is an added zoom now, so it stays when the click zooms go.
        try timeline.editor.apply(.setZoomEnabled(false))
        #expect(timeline.zooms.count == 1)
        timeline.editor.undo()
        timeline.editor.undo()
        #expect(timeline.zooms.count == 2)
    }

    @Test func everyZoomCanTakeTheSelectedOnesLevel() throws {
        let timeline = try makeTimeline(zooms: [clickZoom(1, 5, 8, scale: 2), clickZoom(2, 20, 22)])
        #expect(timeline.levelForEveryZoom == nil)
        timeline.selectZoom("zoom-1")
        #expect(timeline.levelForEveryZoom == 2)
        timeline.levelEveryZoom()
        #expect(timeline.zooms.map(\.scale) == [2, 2])
        #expect(timeline.levelForEveryZoom == nil)
        #expect(timeline.selection == .zoom("zoom-1"))
    }
}

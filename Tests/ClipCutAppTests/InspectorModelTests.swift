import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct InspectorModelTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "InspectorModelTests-\(UUID().uuidString)")
    let width = 272.0

    func makeInspector(
        style: Style = Style(), cursor: CursorSettings = CursorSettings(), events: String? = "media/events.jsonl",
        zooms: [ZoomRegion] = [], isZoomOn: Bool = false
    ) throws -> InspectorModel {
        let package = folder.appendingPathComponent("Recording \(UUID().uuidString).clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", events: events, pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000), style: style, cursor: cursor,
            zoom: ZoomSettings(isEnabled: isZoomOn, regions: zooms))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let autosave = ProjectAutosave(write: { _ in }, wait: {})
        return InspectorModel(
            editor: EditorModel(
                try EditorPackage.open(package), autosave: autosave, folderName: "~/Movies/ClipCut",
                savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/ClipCut"), "~/Movies/ClipCut") }))
    }

    func x(_ slider: InspectorSlider, _ value: Double) -> Double { slider.fraction(of: value) * width }

    @Test func aNewRecordingIsOnLeader() throws {
        let inspector = try makeInspector()
        #expect(inspector.swatch == .leader)
        #expect(inspector.swatchName == "Leader")
    }

    @Test func eachSwatchIsOneStepForUndo() throws {
        let inspector = try makeInspector()
        inspector.choose(.rust)
        #expect(inspector.swatchName == "Rust")
        inspector.choose(.rust)
        inspector.editor.undo()
        #expect(inspector.swatch == .leader)
        #expect(!inspector.editor.canUndo)
    }

    @Test func arrowsGoRoundTheSwatches() throws {
        let inspector = try makeInspector()
        inspector.chooseNextSwatch(forward: false)
        #expect(inspector.swatch == .slate)
        inspector.chooseNextSwatch(forward: true)
        #expect(inspector.swatch == .leader)
        inspector.chooseNextSwatch(forward: true)
        #expect(inspector.swatch == .acetate)
    }

    @Test func aBackgroundFromOutsideTheAppIsCustomUntilASwatchIsPicked() throws {
        let leader = BackgroundSwatch.leader.color
        let gradient = Background.linearGradient(from: leader, to: leader, angle: 0)
        let clear = RGBAColor(red: leader.red, green: leader.green, blue: leader.blue, alpha: 0x80)
        for background in [gradient, .solid(clear), .solid(RGBAColor(red: 1, green: 2, blue: 3))] {
            let inspector = try makeInspector(style: Style(background: background))
            #expect(inspector.swatch == nil)
            #expect(inspector.swatchName == "Custom")
            inspector.chooseNextSwatch(forward: true)
            #expect(inspector.swatch == .leader)
        }
    }

    @Test func aWholeDragIsOneStepForUndo() throws {
        let inspector = try makeInspector()
        inspector.step(.corners, by: 1)
        for pixels in [20.0, 30, 50] { inspector.drag(.padding, toX: x(.padding, pixels), width: width) }
        inspector.endDrag()
        #expect(inspector.value(of: .padding) == 50)
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 12)
        #expect(inspector.value(of: .corners) == 11)
        inspector.editor.redo()
        #expect(inspector.value(of: .padding) == 50)
    }

    @Test func twoDragsAreTwoSteps() throws {
        let inspector = try makeInspector()
        inspector.drag(.padding, toX: x(.padding, 40), width: width)
        inspector.endDrag()
        inspector.drag(.padding, toX: x(.padding, 20), width: width)
        inspector.endDrag()
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 40)
    }

    @Test func aPressOnTheThumbHoldsItWhereItWasTaken() throws {
        let inspector = try makeInspector()
        inspector.drag(.padding, toX: x(.padding, 12) + 4, width: width)
        #expect(inspector.value(of: .padding) == 12)
        #expect(!inspector.editor.canUndo)
        inspector.drag(.padding, toX: x(.padding, 40) + 4, width: width)
        #expect(inspector.value(of: .padding) == 40)
    }

    @Test func aDragBackToWhereItBeganLeavesTheProjectAsItWas() throws {
        let inspector = try makeInspector(style: Style(cornerRadius: 7.56 / 450))
        let before = inspector.editor.project
        #expect(inspector.value(of: .corners) == 8)
        inspector.drag(.corners, toX: x(.corners, 8), width: width)
        inspector.drag(.corners, toX: x(.corners, 20), width: width)
        inspector.drag(.corners, toX: x(.corners, 8), width: width)
        inspector.endDrag()
        #expect(inspector.editor.project == before)
        #expect(!inspector.editor.canUndo)
    }

    @Test func movingTheThumbBringsASizeIntoRange() throws {
        let inspector = try makeInspector(cursor: CursorSettings(scale: 0.5))
        #expect(inspector.value(of: .cursorSize) == 0.5)
        inspector.drag(.cursorSize, toX: 2, width: width)
        #expect(inspector.value(of: .cursorSize) == 0.5)
        inspector.drag(.cursorSize, toX: 3, width: width)
        #expect(inspector.value(of: .cursorSize) == 1)
    }

    /// The slider once went to 128 px. A recording that has more than it allows now keeps it
    /// until the slider is moved, and Undo brings it back.
    @Test func morePaddingThanTheSliderAllowsStaysUntilItIsChanged() throws {
        let stored = 90 / Style.referenceSize
        let inspector = try makeInspector(style: Style(padding: stored))
        #expect(inspector.value(of: .padding) == 90)
        inspector.step(.padding, by: 1)
        for _ in 0..<3 { inspector.drag(.padding, toX: width - 1, width: width) }
        inspector.endDrag()
        inspector.beginTyping(.padding)
        #expect(inspector.typed == "90")
        inspector.endTyping()
        inspector.choose(.rust)
        #expect(inspector.editor.project.style.padding == stored)
        inspector.step(.padding, by: -1)
        #expect(inspector.value(of: .padding) == 64)
        inspector.editor.undo()
        #expect(inspector.editor.project.style.padding == stored)
    }

    @Test func keysAndTypingAreOneStepEach() throws {
        let inspector = try makeInspector()
        inspector.step(.padding, by: 10)
        #expect(inspector.value(of: .padding) == 22)
        inspector.jump(.padding, toEnd: true)
        #expect(inspector.value(of: .padding) == 64)
        inspector.step(.padding, by: 1)
        inspector.beginTyping(.padding)
        #expect(inspector.typing == .padding)
        #expect(inspector.typed == "64")
        inspector.typed = "30"
        inspector.endTyping()
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .padding) == 30)
        inspector.beginTyping(.padding)
        inspector.typed = "soon"
        inspector.endTyping()
        // Esc drops the number, and it does not come back with the focus that leaves next.
        inspector.beginTyping(.padding)
        inspector.typed = "90"
        inspector.cancelTyping()
        inspector.endTyping()
        #expect(inspector.value(of: .padding) == 30)
        inspector.editor.undo()
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 22)
    }

    @Test func aKeyHeldDownIsOneStep() throws {
        let inspector = try makeInspector()
        inspector.choose(.rust)
        for press in 0..<100 { inspector.step(.padding, by: 1, isRepeat: press > 0) }
        #expect(inspector.value(of: .padding) == 64)
        // Pressed again, and held: a step of its own.
        for press in 0..<5 { inspector.step(.padding, by: -1, isRepeat: press > 0) }
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 64)
        // Repeats after an Undo don't join what is left.
        inspector.step(.padding, by: -1, isRepeat: true)
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 64)
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 12)
        #expect(inspector.swatch == .rust)
        for press in 0..<8 { inspector.chooseNextSwatch(forward: true, isRepeat: press > 0) }
        inspector.editor.undo()
        #expect(inspector.swatch == .rust)
    }

    @Test func withoutPointerDataTheCursorIsLeftAlone() throws {
        let without = try makeInspector(events: nil)
        #expect(!without.isEnabled(.cursorSize))
        #expect(without.isEnabled(.padding))
        without.step(.cursorSize, by: 1)
        without.beginTyping(.cursorSize)
        #expect(without.typing == nil)
        without.drag(.cursorSize, toX: 200, width: width)
        #expect(without.value(of: .cursorSize) == 1)

        // An events file with nothing in it is only known once the preview has read it.
        let empty = try makeInspector()
        #expect(empty.isEnabled(.cursorSize))
        empty.editor.pointerDataRead(isEmpty: true, hasClicks: false)
        #expect(!empty.isEnabled(.cursorSize))
    }

    @Test func aPressOnTheThumbThatStaysPutChangesNothing() throws {
        // Next to the default, whose tick would pull it, and beyond the slider's range.
        let near = try makeInspector(style: Style(padding: 11 / Style.referenceSize))
        for x in [x(.padding, 11), x(.padding, 11), x(.padding, 11) + 1.5] {
            near.drag(.padding, toX: x, width: width)
        }
        #expect(near.value(of: .padding) == 11)
        #expect(!near.editor.canUndo)
        // A size that is no whole pixel is not rounded by a press, nor by a pointer that shakes.
        let between = try makeInspector(style: Style(cornerRadius: 7.56 / Style.referenceSize))
        for x in [x(.corners, 8), x(.corners, 8) + 0.5, x(.corners, 8)] {
            between.drag(.corners, toX: x, width: width)
        }
        between.endDrag()
        #expect(between.editor.project.style.cornerRadius == 7.56 / Style.referenceSize)
        #expect(!between.editor.canUndo)
        // A size between two steps stays too, until the thumb is nearer to one of them.
        for scale in [1.9, 1.1] {
            let off = try makeInspector(cursor: CursorSettings(scale: scale))
            let start = x(.cursorSize, scale)
            for x in [start, start + 0.5, start - 1, start] { off.drag(.cursorSize, toX: x, width: width) }
            #expect(off.editor.project.cursor.scale == scale)
            #expect(!off.editor.canUndo)
            let step = scale == 1.9 ? 2.0 : 1.0
            off.drag(.cursorSize, toX: x(.cursorSize, step), width: width)
            #expect(off.value(of: .cursorSize) == step)
        }
        let beyond = try makeInspector(cursor: CursorSettings(scale: 4))
        for _ in 0..<3 { beyond.drag(.cursorSize, toX: width - 1, width: width) }
        #expect(beyond.value(of: .cursorSize) == 4)
    }

    @Test func anEditDuringADragIsItsOwnStep() throws {
        let inspector = try makeInspector()
        inspector.drag(.padding, toX: x(.padding, 40), width: width)
        inspector.choose(.rust)
        inspector.drag(.padding, toX: x(.padding, 50), width: width)
        inspector.drag(.padding, toX: x(.padding, 60), width: width)
        inspector.endDrag()
        inspector.editor.undo()
        #expect(inspector.value(of: .padding) == 40)
        #expect(inspector.swatch == .rust)
        inspector.editor.undo()
        #expect(inspector.swatch == .leader)
        #expect(inspector.value(of: .padding) == 40)
    }

    @Test func aPointerThatNeverCameOverTheRecordingIsNoPointer() {
        let recording = Recording(video: "media/screen.mov", pixelWidth: 100, pixelHeight: 50)
        func move(_ x: Double, _ y: Double) -> InputEvent { InputEvent(time: .zero, kind: .move(x: x, y: y)) }
        #expect(!recording.showsPointer(in: []))
        #expect(!recording.showsPointer(in: [move(-1, 10), move(100, 10), move(10, 50)]))
        #expect(!recording.showsPointer(in: [InputEvent(time: .zero, kind: .scroll(dx: 0, dy: 4))]))
        #expect(recording.showsPointer(in: [move(-1, 10), move(99, 49)]))
    }

    @Test func returnOnTheValueAsItWasChangesNothing() throws {
        for scale in [1.1, 4] {
            let inspector = try makeInspector(cursor: CursorSettings(scale: scale))
            inspector.beginTyping(.cursorSize)
            inspector.endTyping()
            #expect(inspector.value(of: .cursorSize) == scale)
            #expect(!inspector.editor.canUndo)
        }
    }

    @Test func aFieldNobodyTypedInDoesNotBringBackAnUndoneValue() throws {
        let inspector = try makeInspector()
        inspector.jump(.padding, toEnd: true)
        inspector.beginTyping(.padding)
        // The header's Undo, pressed through VoiceOver, leaves the field open.
        inspector.editor.undo()
        inspector.endTyping()
        #expect(inspector.value(of: .padding) == 12)
        #expect(inspector.editor.canRedo)
    }

    @Test func aSaveHasTheValueStillBeingTyped() async throws {
        let fake = MP4SaverTests.FakeExport()
        let editor = try TimelineModelTests().makeTimeline(exporting: fake.make()).editor
        let inspector = InspectorModel(editor: editor)
        inspector.beginTyping(.padding)
        inspector.typed = "40"
        editor.saveMP4()
        #expect(editor.saver.isSaving)
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .padding) == 40)
        while !fake.isRunning { await Task.yield() }
        #expect(fake.projects == [editor.project])

        // Applied once: the field losing its focus afterwards adds no step.
        inspector.endTyping()
        fake.end(.failure(.cancelled))
        while editor.saver.isSaving { await Task.yield() }
        editor.undo()
        #expect(inspector.value(of: .padding) == 12)
        #expect(!editor.canUndo)
    }

    @Test func closingKeepsTheValueStillBeingTyped() async throws {
        let inspector = try makeInspector()
        inspector.beginTyping(.corners)
        inspector.typed = "20"
        await inspector.editor.close()
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .corners) == 20)
    }

    @Test func undoWhileTypingIsTheFieldsOwn() throws {
        let inspector = try makeInspector()
        inspector.choose(.rust)
        let focus = EditorFocus()
        (focus.model, focus.inspector) = (inspector.editor, inspector)
        var sent: [Bool] = []
        focus.undoTyping = { sent.append($0) }

        inspector.beginTyping(.padding)
        #expect(focus.canRedo)
        focus.undo()
        focus.redo()
        #expect(sent == [false, true])
        #expect(inspector.swatch == .rust)

        inspector.endTyping()
        #expect(!focus.canRedo)
        focus.undo()
        #expect(sent.count == 2)
        #expect(inspector.swatch == .leader)
    }

    func zoom(_ number: Int, _ start: Int64, _ end: Int64) -> ZoomRegion {
        let range = TimeRange(start: .milliseconds(start), end: .milliseconds(end))
        return ZoomRegion(id: "zoom-\(number)", range: range, scale: ZoomPlanner.scale)
    }

    @Test func zoomIsOffUntilTurnedOnAndEachTurnIsOneStep() throws {
        let inspector = try makeInspector(zooms: [zoom(1, 2_000, 4_000), zoom(2, 10_000, 12_000)])
        #expect(!inspector.isZoomOn)
        #expect(inspector.zoomLine == nil)
        inspector.setZoom(false)
        #expect(!inspector.editor.canUndo)
        inspector.setZoom(true)
        #expect(inspector.zoomLine == "2 zooms · 1.6×")
        inspector.setZoom(false)
        #expect(inspector.editor.project.zoom.regions.count == 2)
        inspector.editor.undo()
        #expect(inspector.isZoomOn)
        inspector.editor.undo()
        #expect(!inspector.isZoomOn)
    }

    @Test func theLineCountsTheZoomsThatShow() throws {
        let inspector = try makeInspector(zooms: [zoom(1, 2_000, 4_000), zoom(2, 10_000, 12_000)])
        inspector.setZoom(true)
        // The first is all cut, and half of the second is left.
        try inspector.editor.apply(.cut(TimeRange(start: .milliseconds(1_000), end: .milliseconds(11_000))))
        #expect(inspector.zoomLine == "1 zoom · 1.6×")
        try inspector.editor.apply(.trim(TimeRange(start: .milliseconds(12_000), end: .milliseconds(42_000))))
        #expect(inspector.zoomLine == "No zooms")
        inspector.editor.undo()
        try inspector.editor.apply(.removeZoom(id: "zoom-2"))
        #expect(inspector.zoomLine == "No zooms")
    }

    @Test func theLineCountsOnlyZoomsMadeFromClicks() throws {
        var added = zoom(2, 10_000, 12_000)
        added.isAdded = true
        added.scale = 3
        let inspector = try makeInspector(zooms: [zoom(1, 2_000, 4_000), added], isZoomOn: true)
        #expect(inspector.zoomLine == "1 zoom · 1.6×")
        // An added zoom over the whole video plays in its place.
        try inspector.editor.apply(.zoomWholeRecording(id: "zoom-2"))
        #expect(inspector.zoomLine == "No zooms")

        // A project with only added zooms says nothing about the recording's clicks.
        let onlyAdded = try makeInspector(zooms: [added], isZoomOn: true)
        #expect(onlyAdded.zoomLine == nil)
        onlyAdded.editor.pointerDataRead(isEmpty: false, hasClicks: false)
        #expect(onlyAdded.zoomLine == "No clicks in this recording, so nothing zooms.")
    }

    @Test func aRecordingWithNoClicksSaysSo() throws {
        let inspector = try makeInspector(isZoomOn: true)
        // Not before the clicks have been read: every zoom may have been removed.
        #expect(inspector.zoomLine == nil)
        inspector.editor.pointerDataRead(isEmpty: false, hasClicks: false)
        #expect(inspector.zoomLine == "No clicks in this recording, so nothing zooms.")

        let removed = try makeInspector(isZoomOn: true)
        removed.editor.pointerDataRead(isEmpty: false, hasClicks: true)
        #expect(removed.zoomLine == "No zooms")
    }

    @Test func theLineNamesTheScalesOfTheZooms() throws {
        var deeper = zoom(2, 10_000, 12_000)
        deeper.scale = 2
        let inspector = try makeInspector(zooms: [zoom(1, 2_000, 4_000), deeper], isZoomOn: true)
        #expect(inspector.zoomLine == "2 zooms · 1.6× to 2×")
        try inspector.editor.apply(.removeZoom(id: "zoom-1"))
        #expect(inspector.zoomLine == "1 zoom · 2×")
    }

    @Test func withoutPointerDataZoomOnlyTurnsOff() throws {
        let inspector = try makeInspector(events: nil)
        #expect(!inspector.canSetZoom)
        inspector.setZoom(true)
        #expect(!inspector.isZoomOn)
        #expect(inspector.zoomLine == nil)

        // Its zooms look at a fixed place, so they play without the pointer.
        var fixed = zoom(1, 2_000, 4_000)
        fixed.focus = NormalizedPoint(x: 0.5, y: 0.5)
        let zoomed = try makeInspector(events: nil, zooms: [fixed], isZoomOn: true)
        #expect(zoomed.canSetZoom)
        zoomed.setZoom(false)
        #expect(!zoomed.isZoomOn)
        #expect(!zoomed.canSetZoom)
    }
}

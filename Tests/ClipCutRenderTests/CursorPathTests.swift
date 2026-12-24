import ClipCutCore
import Testing

@testable import ClipCutRender

@Suite struct CursorPathTests {
    let recording = Recording(video: "media/screen.mov", pixelWidth: 200, pixelHeight: 100)

    func move(_ milliseconds: Int64, _ x: Double, _ y: Double) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: .move(x: x, y: y))
    }

    func position(_ path: CursorPath, at milliseconds: Int64) -> [Double]? {
        path.position(at: .milliseconds(milliseconds)).map { [$0.x, $0.y] }
    }

    @Test func theCursorStaysAtTheLastRecordedPosition() {
        let events = [
            move(0, 10, 20),
            InputEvent(time: .milliseconds(100), kind: .press(.left, x: 30, y: 40)),
            InputEvent(time: .milliseconds(180), kind: .release(.left, x: 31.25, y: 40.5)),
            move(500, 150, 99.75),
        ]
        let path = CursorPath(events: events, recording: recording)
        #expect(position(path, at: 0) == [10, 20])
        #expect(position(path, at: 99) == [10, 20])
        #expect(position(path, at: 100) == [30, 40])
        #expect(position(path, at: 499) == [31.25, 40.5])
        #expect(position(path, at: 500) == [150, 99.75])
        // Long after the last event, and past any recording's length.
        #expect(position(path, at: 3_600_000) == [150, 99.75])
        #expect(path.position(at: MediaTime(nanoseconds: .max)).map { [$0.x, $0.y] } == [150, 99.75])
    }

    @Test func thereIsNoCursorBeforeTheFirstPosition() {
        let path = CursorPath(events: [move(250, 10, 20)], recording: recording)
        #expect(position(path, at: 0) == nil)
        #expect(position(path, at: 249) == nil)
        #expect(path.position(at: MediaTime(nanoseconds: -1)) == nil)
        #expect(position(path, at: 250) == [10, 20])
        #expect(position(CursorPath(events: [], recording: recording), at: 100) == nil)
    }

    @Test func thereIsNoCursorWhileThePointerIsOutsideTheRecordedArea() {
        // A recording has one move to just past the edge when the pointer leaves.
        for outside in [(-1.0, 50.0), (200.0, 50.0), (100.0, -1.0), (100.0, 100.0), (-1.0, -1.0)] {
            let events = [move(0, 100, 50), move(100, outside.0, outside.1), move(300, 199.75, 99.75)]
            let path = CursorPath(events: events, recording: recording)
            #expect(position(path, at: 99) == [100, 50])
            #expect(position(path, at: 100) == nil, "at \(outside)")
            #expect(position(path, at: 299) == nil, "at \(outside)")
            #expect(position(path, at: 300) == [199.75, 99.75])
        }
        // The top and left edges are inside.
        #expect(position(CursorPath(events: [move(0, 0, 0)], recording: recording), at: 0) == [0, 0])
    }

    @Test func scrollsShapesAndEventsThatAreNotValidAreLeftOut() {
        let events = [
            move(0, 10, 20),
            InputEvent(time: .milliseconds(10), kind: .scroll(dx: 0, dy: -30)),
            InputEvent(time: .milliseconds(20), kind: .cursorShape("iBeam")),
            move(30, .nan, 5),
            move(40, 5, .infinity),
            InputEvent(time: MediaTime(nanoseconds: -5), kind: .move(x: 7, y: 7)),
        ]
        let path = CursorPath(events: events, recording: recording)
        #expect(position(path, at: 50) == [10, 20])
        #expect(path.position(at: MediaTime(nanoseconds: -5)) == nil)
    }

    @Test func eventsOutOfOrderAreReadInTimeOrder() {
        let events = [move(300, 3, 3), move(100, 1, 1), move(200, 2, 2), move(200, 2.5, 2.5)]
        let path = CursorPath(events: events, recording: recording)
        #expect(position(path, at: 150) == [1, 1])
        // Two at the same time: the later one in the list is where the pointer ended up.
        #expect(position(path, at: 250) == [2.5, 2.5])
        #expect(position(path, at: 300) == [3, 3])
    }

    @Test func aRecordingWithoutASizeHasNoCursor() {
        let empty = Recording(video: "media/screen.mov", pixelWidth: 0, pixelHeight: 0)
        #expect(position(CursorPath(events: [move(0, 0, 0)], recording: empty), at: 0) == nil)
    }
}

@Suite struct CursorFrameTests {
    let arrow = CursorMetrics(width: 17, height: 23, hotSpotX: 4, hotSpotY: 3)
    let edgeToEdge = Style(padding: 0, cornerRadius: 0, shadow: 0)

    func move(_ milliseconds: Int64, _ x: Double, _ y: Double) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: .move(x: x, y: y))
    }

    /// The frame as [x, y, width, height], rounded to a thousandth of a pixel.
    func frame(
        _ project: Project, _ events: [InputEvent], at milliseconds: Int64 = 0, width: Int = 1920, height: Int = 1080
    ) -> [Double]? {
        CompositionPlan(project: project, events: events)
            .cursorFrame(atOutput: .milliseconds(milliseconds), width: width, height: height, metrics: arrow)
            .map { [$0.x, $0.y, $0.width, $0.height].map { ($0 * 1000).rounded() / 1000 } }
    }

    @Test func theHotSpotSitsOnThePointer() {
        // Two pixels to a point: the 17 x 23 point arrow is 34 x 46 pixels of the recording.
        let project = makeProject(style: edgeToEdge)
        #expect(frame(project, [move(0, 960, 540)]) == [952, 534, 34, 46])
        #expect(frame(project, [move(0, 0.25, 1079.75)]) == [-7.75, 1073.75, 34, 46])
    }

    @Test func theCursorHasItsRecordedSize() {
        var project = makeProject(style: edgeToEdge)
        for (value, expected) in [
            (1.0, [956, 537, 17, 23]), (2, [952, 534, 34, 46]), (3, [948, 531, 51, 69]),
            // Not known, and values no display has: as if it were 2.
            (nil, [952, 534, 34, 46]), (0, [952, 534, 34, 46]), (.nan, [952, 534, 34, 46]),
        ] as [(Double?, [Double])] {
            project.recording.pixelsPerPoint = value
            #expect(frame(project, [move(0, 960, 540)]) == expected, "\(String(describing: value))")
        }
    }

    @Test func theCursorSizeFollowsTheProject() {
        var project = makeProject(style: edgeToEdge)
        project.cursor.scale = 3
        #expect(frame(project, [move(0, 960, 540)]) == [936, 522, 102, 138])
        project.cursor.scale = 0.5
        #expect(frame(project, [move(0, 960, 540)]) == [956, 537, 17, 23])
        // Sizes outside the documented range, which only a hand-made project has.
        project.cursor.scale = 100
        #expect(frame(project, [move(0, 960, 540)]) == [928, 516, 136, 184])
        project.cursor.scale = .nan
        #expect(frame(project, [move(0, 960, 540)]) == [952, 534, 34, 46])
    }

    @Test func theCursorScalesWithTheOutputAndThePadding() {
        let project = makeProject(style: edgeToEdge)
        #expect(frame(project, [move(0, 960, 540)], width: 960, height: 540) == [476, 267, 17, 23])
        // Padding is 10% of 1080 on every side: the recording is drawn at (192, 108), 0.8 of its size.
        let padded = makeProject(style: Style(padding: 0.1))
        #expect(frame(padded, [move(0, 960, 540)]) == [960 - 6.4, 540 - 4.8, 27.2, 36.8])
        #expect(frame(padded, [move(0, 0, 0)]) == [192 - 6.4, 108 - 4.8, 27.2, 36.8])
    }

    @Test func theCursorZoomsAndMovesWithThePicture() {
        // Twice the size around (0.25, 0.75) from 1 s: the lower left quarter fills the frame.
        var project = makeProject(style: edgeToEdge)
        project.zoom = ZoomSettings(isEnabled: true, regions: [zoomRegion(1000, 5000)])
        project.cursor.smoothing = 0
        let events = [
            move(0, 480, 810), move(3500, 0, 540), move(3600, 1440, 810), move(3800, 480, 270),
            move(4000, 1440, 270),
        ]
        #expect(frame(project, events, at: 500) == [472, 804, 34, 46])
        #expect(frame(project, events, at: 3000) == [960.0 - 16, 540.0 - 12, 68, 92])
        #expect(frame(project, events, at: 3500) == [-16, -12, 68, 92])
        // The pointer is in the part of the recording the zoom does not show: to its
        // right, above it, then both.
        #expect(frame(project, events, at: 3600) == nil)
        #expect(frame(project, events, at: 3800) == nil)
        #expect(frame(project, events, at: 4000) == nil)
        #expect(frame(project, events, at: 6000) == [1432, 264, 34, 46])
    }

    @Test func theCursorIsWhereThePointerWasInTheFootageShown() {
        var project = makeProject(style: edgeToEdge)
        project.cursor.smoothing = 0
        project.timeline.cuts = [
            Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(2000), end: .milliseconds(4000)))
        ]
        let events = [move(0, 100, 100), move(3000, 200, 200), move(5000, 300, 300)]
        #expect(frame(project, events, at: 1999) == [92, 94, 34, 46])
        // Output 2 s shows source 4 s, after the move inside the cut.
        #expect(frame(project, events, at: 2000) == [192, 194, 34, 46])
        #expect(frame(project, events, at: 3000) == [292, 294, 34, 46])
        // Past the end of the edited video.
        #expect(frame(project, events, at: 8000) == nil)
    }

    @Test func thereIsNoFrameWithoutAPointerOrAPicture() {
        let project = makeProject(style: edgeToEdge)
        #expect(frame(project, []) == nil)
        #expect(frame(project, [move(0, 960, 540), move(1000, 1920, 540)], at: 1000) == nil)
        let plan = CompositionPlan(project: project, events: [move(0, 960, 540)])
        for metrics in [
            CursorMetrics(width: 0, height: 23, hotSpotX: 0, hotSpotY: 0),
            CursorMetrics(width: 17, height: .nan, hotSpotX: 0, hotSpotY: 0),
            CursorMetrics(width: 17, height: 23, hotSpotX: .infinity, hotSpotY: 0),
        ] {
            #expect(plan.cursorFrame(atOutput: .zero, width: 1920, height: 1080, metrics: metrics) == nil)
        }
        // A plan made without a cursor path, as before there was one.
        let track = PointerTrack(events: [move(0, 960, 540)], recording: project.recording)
        let bare = CompositionPlan(project: project, pointer: track, cursor: nil)
        #expect(bare.cursorFrame(atOutput: .zero, width: 1920, height: 1080, metrics: arrow) == nil)
    }

    @Test func aPathForAnotherRecordingSizeIsNotDrawn() {
        let project = makeProject(style: edgeToEdge)
        let events = [move(0, 100, 100)]
        let track = PointerTrack(events: events, recording: project.recording)
        let other = Recording(video: "media/screen.mov", pixelWidth: 1280, pixelHeight: 720)
        let plan = CompositionPlan(
            project: project, pointer: track, cursor: CursorPath(events: events, recording: other))
        #expect(plan.cursorFrame(atOutput: .zero, width: 1920, height: 1080, metrics: arrow) == nil)
        let own = CompositionPlan(
            project: project, pointer: track, cursor: CursorPath(events: events, recording: project.recording))
        #expect(own.cursorFrame(atOutput: .zero, width: 1920, height: 1080, metrics: arrow) != nil)
    }
}

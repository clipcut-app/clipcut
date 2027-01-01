import ClipCutCore
import Metal
import Testing

@testable import ClipCutRender

/// A ten-second project of a square recording with these zooms.
func makeZoomProject(
    _ regions: [ZoomRegion], isEnabled: Bool = true, size: Int = 16, style: Style = Style()
) -> Project {
    var project = makeProject(recordingWidth: size, recordingHeight: size, style: style)
    project.zoom = ZoomSettings(isEnabled: isEnabled, regions: regions)
    return project
}

/// A zoom between two times in milliseconds. It is fully closed in 600 ms after its start.
func zoomRegion(
    _ start: Int64, _ end: Int64, scale: Double = 2, focus: NormalizedPoint? = NormalizedPoint(x: 0.25, y: 0.75)
) -> ZoomRegion {
    ZoomRegion(
        id: "zoom-\(start)", range: TimeRange(start: .milliseconds(start), end: .milliseconds(end)), scale: scale,
        focus: focus)
}

@Suite struct CompositionPlanZoomTests {
    let lowerLeft = NormalizedPoint(x: 0.25, y: 0.75)

    @Test func viewIsTheCameraViewAtTheSourceTime() {
        var project = makeZoomProject([zoomRegion(6000, 8000)])
        project.timeline.cuts = [
            Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(2000), end: .milliseconds(4000)))
        ]
        let plan = CompositionPlan(project: project)
        // With 2 s to 4 s cut, output 5 s shows source 7 s, in the middle of the zoom.
        #expect(plan.view(atOutput: .milliseconds(5000)) == CameraView(scale: 2, center: lowerLeft))
        // Output 7 s is inside the zoom's own times, but shows source 9 s, after the zoom.
        #expect(plan.view(atOutput: .milliseconds(7000)) == .whole)
        // Closing in: output 4.3 s is source 6.3 s.
        let closing = plan.view(atOutput: .milliseconds(4300))
        #expect(closing.scale > 1.5 && closing.scale < 2)
        #expect(closing == ZoomCamera(project: project, events: []).view(at: .milliseconds(6300)))
    }

    @Test func zoomsInCutOrTrimmedFootageAreNeverSeen() {
        // One zoom before the trimmed start, two inside the cut and one after the trimmed
        // end. The first and third end 100 ms before kept footage starts again, so on its
        // own the camera would still be pulling back from them when it does. The zooms are
        // at least 500 ms apart, so each has time to pull back before the next.
        let regions = [zoomRegion(100, 900), zoomRegion(2100, 2800), zoomRegion(3300, 3900), zoomRegion(9200, 9400)]
        var project = makeZoomProject(regions)
        #expect(CompositionPlan(project: project).view(atOutput: .milliseconds(2700)).scale == 2)
        #expect(ZoomCamera(project: project, events: []).view(at: .milliseconds(4000)).scale > 1.5)

        project.timeline.trim = TimeRange(start: .milliseconds(1000), end: .milliseconds(9000))
        project.timeline.cuts = [
            Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(2000), end: .milliseconds(4000)))
        ]
        let plan = CompositionPlan(project: project)
        #expect(plan.map.outputDuration == .milliseconds(6000))
        for milliseconds in stride(from: Int64(0), to: 6000, by: 10) {
            #expect(plan.view(atOutput: .milliseconds(milliseconds)) == .whole, "at \(milliseconds) ms")
        }
    }

    @Test func zoomPartlyInKeptFootageIsStillDrawn() {
        // The cut is 2 s to 4 s. Each zoom has some footage outside it, on one side.
        for region in [zoomRegion(1000, 3000), zoomRegion(3000, 5000), zoomRegion(3999, 4001)] {
            var project = makeZoomProject([region])
            project.timeline.cuts = [
                Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(2000), end: .milliseconds(4000)))
            ]
            let plan = CompositionPlan(project: project)
            let zoomed = stride(from: Int64(0), to: 8000, by: 10).contains {
                plan.view(atOutput: .milliseconds($0)).scale > 1
            }
            #expect(zoomed, "zoom \(region.range)")
        }
        // A zoom that ends where kept footage starts has none of it.
        var project = makeZoomProject([zoomRegion(500, 1000)])
        project.timeline.trim = TimeRange(start: .milliseconds(1000), end: .milliseconds(10_000))
        #expect(CompositionPlan(project: project).view(atOutput: .zero) == .whole)
    }

    @Test func aVideoThatStartsInAZoomOpensClosedIn() {
        var project = makeZoomProject([zoomRegion(0, 10_000)])
        for start in [Int64(0), 2000] {
            project.timeline.trim = TimeRange(start: .milliseconds(start), end: .milliseconds(10_000))
            let plan = CompositionPlan(project: project)
            for milliseconds in [Int64(0), 10, 300, 600] {
                #expect(
                    plan.view(atOutput: .milliseconds(milliseconds)) == CameraView(scale: 2, center: lowerLeft),
                    "trimmed \(start) ms, at \(milliseconds) ms")
            }
        }
    }

    @Test func viewOutsideTheEditedVideoIsTheWholePicture() {
        let plan = CompositionPlan(project: makeZoomProject([zoomRegion(0, 10_000)]))
        #expect(plan.view(atOutput: .milliseconds(5000)).scale == 2)
        #expect(plan.view(atOutput: MediaTime(nanoseconds: -1)) == .whole)
        #expect(plan.view(atOutput: .milliseconds(10_000)) == .whole)
        #expect(plan.view(atOutput: MediaTime(nanoseconds: .max)) == .whole)
    }

    @Test func zoomOffIsTheWholePicture() {
        let plan = CompositionPlan(project: makeZoomProject([zoomRegion(1000, 5000)], isEnabled: false))
        #expect(plan.view(atOutput: .milliseconds(3000)) == .whole)
    }

    @Test func zoomsWithNoFocusFollowThePointerInTheEvents() {
        let project = makeZoomProject([zoomRegion(1000, 5000, focus: nil)])
        // The pointer rests at (12, 4) of 16 x 16 pixels from the start.
        let events = [InputEvent(time: .zero, kind: .move(x: 12, y: 4))]
        let view = CompositionPlan(project: project, events: events).view(atOutput: .milliseconds(3000))
        #expect(view.scale == 2)
        #expect(abs(view.center.x - 0.75) < 1e-9 && abs(view.center.y - 0.25) < 1e-9)
    }

    @Test func aPlanFromAReadyTrackShowsWhatAPlanFromTheEventsShows() {
        // The pointer crosses the recording in ten seconds. One zoom follows it and one has
        // its own focus; a cut and a trim move both in output time.
        let events = (0...1000).map { step in
            InputEvent(time: .milliseconds(Int64(step) * 10), kind: .move(x: Double(step) * 0.016, y: 12))
        }
        var project = makeZoomProject([zoomRegion(1000, 4000, focus: nil), zoomRegion(6000, 8000)])
        project.timeline.trim = TimeRange(start: .milliseconds(500), end: .milliseconds(9500))
        project.timeline.cuts = [
            Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(2000), end: .milliseconds(3000)))
        ]
        let track = PointerTrack(events: events, recording: project.recording)
        let fromTrack = CompositionPlan(project: project, pointer: track, cursor: nil)
        let fromEvents = CompositionPlan(project: project, events: events)
        var zoomedSteps = 0
        for milliseconds in stride(from: Int64(0), to: 8000, by: 10) {
            let view = fromTrack.view(atOutput: .milliseconds(milliseconds))
            #expect(view == fromEvents.view(atOutput: .milliseconds(milliseconds)), "at \(milliseconds) ms")
            if view.scale > 1 { zoomedSteps += 1 }
        }
        #expect(zoomedSteps > 300)
        // The same track serves the project after an edit.
        project.zoom.regions.removeLast()
        let edited = CompositionPlan(project: project, pointer: track, cursor: nil)
        #expect(edited.view(atOutput: .milliseconds(1500)) == fromEvents.view(atOutput: .milliseconds(1500)))
        #expect(edited.view(atOutput: .milliseconds(6000)) == .whole)
    }

    @Test func aTrackForAnotherRecordingSizeIsNotFollowed() {
        let project = makeZoomProject([zoomRegion(1000, 5000, focus: nil)])
        let events = [InputEvent(time: .zero, kind: .move(x: 12, y: 4))]
        let other = Recording(video: "media/screen.mov", pixelWidth: 32, pixelHeight: 16)
        let plan = CompositionPlan(
            project: project, pointer: PointerTrack(events: events, recording: other), cursor: nil)
        let middle = CameraView(scale: 2, center: NormalizedPoint(x: 0.5, y: 0.5))
        #expect(plan.view(atOutput: .milliseconds(3000)) == middle)
    }

    @Test func uniformsCropTheSourceToTheView() {
        let plan = CompositionPlan(project: makeZoomProject([]))
        func uniforms(_ view: CameraView) -> CompositorUniforms {
            plan.uniforms(
                width: 200, height: 200, sourceWidth: 64, sourceHeight: 32, sourceIsEncoded: true, encodeOutput: true,
                view: view)
        }
        let whole = uniforms(.whole)
        #expect(whole.crop == SIMD4(0, 0, 1, 1))
        // The default view is the whole picture, with the values from before there were zooms.
        let unzoomed = plan.uniforms(
            width: 200, height: 200, sourceWidth: 64, sourceHeight: 32, sourceIsEncoded: true, encodeOutput: true)
        #expect(unzoomed.crop == whole.crop && unzoomed.sampling == whole.sampling)
        #expect(whole.sampling.x == 64 / (whole.rect.z - whole.rect.x))

        let zoomed = uniforms(CameraView(scale: 2, center: lowerLeft))
        #expect(zoomed.crop == SIMD4(0, 0.5, 0.5, 0.5))
        // Half the source across the same pixels is half as many texels per pixel.
        #expect(zoomed.sampling == whole.sampling * SIMD4(0.5, 0.5, 1, 1))
        // The rectangle, its corners and its shadow do not move.
        #expect(zoomed.rect == whole.rect && zoomed.shape == whole.shape)
        #expect(zoomed.gradient == whole.gradient)
    }

    @Test func cropIsFiniteAndInsideTheRecordingForAnyView() {
        let odd: [Double] = [.nan, .infinity, -.infinity, -3, 0, 0.5, 1, 2.5, 4, 1e300]
        for scale in odd {
            for x in odd {
                for y in odd {
                    let crop = CompositionPlan.crop(for: CameraView(scale: scale, center: NormalizedPoint(x: x, y: y)))
                    let description: Comment = "scale \(scale), centre \(x), \(y): \(crop)"
                    #expect(crop.x.isFinite && crop.y.isFinite && crop.z.isFinite && crop.w.isFinite, description)
                    #expect(crop.z == crop.w && crop.z >= 0.25 && crop.z <= 1, description)
                    #expect(crop.x >= 0 && crop.x + crop.z <= 1 + 1e-6, description)
                    #expect(crop.y >= 0 && crop.y + crop.w <= 1 + 1e-6, description)
                }
            }
        }
        // A scale that is not a number, or under 1, shows the whole picture.
        #expect(CompositionPlan.crop(for: CameraView(scale: .nan, center: lowerLeft)) == SIMD4(0, 0, 1, 1))
        #expect(CompositionPlan.crop(for: CameraView(scale: 0.5, center: lowerLeft)) == SIMD4(0, 0, 1, 1))
        // A centre too near an edge is moved in, so the view stays inside the recording.
        let corner = CameraView(scale: 4, center: NormalizedPoint(x: 1, y: 0))
        #expect(CompositionPlan.crop(for: corner) == SIMD4(0.75, 0, 0.25, 0.25))
    }
}

extension GPUTests.CompositorTests {
    /// Flat frame, so pixels can be compared exactly: no corners and no shadow. In a
    /// 200 x 200 target the recording is drawn at (50, 50), 100 pixels wide and high.
    var flat: Style { Style(background: .solid(teal), padding: 0.25, cornerRadius: 0, shadow: 0) }

    /// The colour of one block of the test pattern, as stored bytes.
    func blockColor(column: Int, row: Int) -> [Int] {
        [40 + 60 * column, 40 + 60 * row, 250 - 25 * (column + row), 255]
    }

    /// A 16 x 16 frame of sixteen 4 x 4 blocks, each its own colour.
    func makeBlockFrame() throws -> any MTLTexture {
        var pixels: [UInt8] = []
        for y in 0..<16 {
            for x in 0..<16 {
                pixels += blockColor(column: x / 4, row: y / 4).map { UInt8($0) }
            }
        }
        return try makeFrame(width: 16, height: 16, pixels: pixels)
    }

    @Test func fullZoomShowsTheZoomedPartOfTheRecording() throws {
        let project = makeZoomProject([zoomRegion(1000, 5000)], style: flat)
        #expect(
            CompositionPlan(project: project).layout(width: 200, height: 200).recordingRect
                == PixelRect(x: 50, y: 50, width: 100, height: 100))
        let image = try render(project, frame: makeBlockFrame(), width: 200, height: 200, at: .milliseconds(3000))
        // Twice the size around (0.25, 0.75): the lower left quarter of the recording fills
        // the rectangle, so each of its four blocks is 50 pixels wide.
        #expect(isClose(image[75, 75], blockColor(column: 0, row: 2)), "\(image[75, 75])")
        #expect(isClose(image[125, 75], blockColor(column: 1, row: 2)), "\(image[125, 75])")
        #expect(isClose(image[75, 125], blockColor(column: 0, row: 3)), "\(image[75, 125])")
        #expect(isClose(image[125, 125], blockColor(column: 1, row: 3)), "\(image[125, 125])")
        // The seam between the two columns is in the middle, at 100. Filtering blends the
        // colours for 6.25 pixels on each side of it.
        #expect(isClose(image[92, 75], blockColor(column: 0, row: 2)), "\(image[92, 75])")
        #expect(isClose(image[107, 75], blockColor(column: 1, row: 2)), "\(image[107, 75])")
        // The recording's left and bottom edges are at the rectangle's edges.
        #expect(isClose(image[50, 75], blockColor(column: 0, row: 2)), "\(image[50, 75])")
        #expect(isClose(image[75, 149], blockColor(column: 0, row: 3)), "\(image[75, 149])")
        // The padding around the rectangle is still background.
        for (x, y) in [(49, 100), (150, 100), (100, 49), (100, 150)] {
            #expect(isClose(image[x, y], bytes(teal)), "background at \(x), \(y): \(image[x, y])")
        }
    }

    @Test func midZoomShowsTheInBetweenScale() throws {
        let plan = CompositionPlan(project: makeZoomProject([zoomRegion(1000, 5000)], style: flat))
        let time = MediaTime.milliseconds(1220)
        let view = plan.view(atOutput: time)
        #expect(abs(view.scale - 1.546) < 0.001, "scale \(view.scale)")
        let image = try render(
            plan, frame: makeBlockFrame(), into: compositor.makeTarget(width: 200, height: 200), at: time)

        var checked = 0
        for y in stride(from: 52, to: 150, by: 5) {
            for x in stride(from: 52, to: 150, by: 5) {
                // The point of the recording under this pixel's centre, in blocks.
                let column = (((Double(x) + 0.5 - 50) / 100 - 0.5) / view.scale + view.center.x) * 4
                let row = (((Double(y) + 0.5 - 50) / 100 - 0.5) / view.scale + view.center.y) * 4
                // Leave out the seams, where filtering blends two blocks.
                let inside = 0.2...0.8
                guard inside.contains(column - column.rounded(.down)), inside.contains(row - row.rounded(.down))
                else { continue }
                checked += 1
                let expected = blockColor(column: Int(column), row: Int(row))
                #expect(isClose(image[x, y], expected), "\(x), \(y): \(image[x, y]), expected \(expected)")
            }
        }
        #expect(checked > 80)
        // At this scale the seam between the first two columns is near 89 pixels across. It
        // is at 75 with no zoom and at 100 at full zoom.
        #expect(isClose(image[78, 125], blockColor(column: 0, row: 3)), "\(image[78, 125])")
        #expect(isClose(image[98, 125], blockColor(column: 1, row: 3)), "\(image[98, 125])")
    }

    @Test func zoomOffOrBetweenZoomsDrawsTheSameBytes() throws {
        let style = Style(
            background: .linearGradient(from: teal, to: amber, angle: 30), padding: 0.15,
            cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0.8)
        let frame = try makeBlockFrame()
        let regions = [zoomRegion(1000, 5000)]
        func image(_ regions: [ZoomRegion], isEnabled: Bool, at milliseconds: Int64) throws -> Image {
            try render(
                makeZoomProject(regions, isEnabled: isEnabled, style: style), frame: frame, width: 200, height: 200,
                at: .milliseconds(milliseconds))
        }
        let plain = try image([], isEnabled: false, at: 3000)
        #expect(try image(regions, isEnabled: false, at: 3000) == plain)
        // The zoom has pulled back by 5.5 s.
        #expect(try image(regions, isEnabled: true, at: 7000) == plain)
        #expect(try image(regions, isEnabled: true, at: 500) == plain)
        #expect(try image(regions, isEnabled: true, at: 3000) != plain)
    }

    @Test func zoomLeavesTheFrameCornersAndShadowWhereTheyWere() throws {
        let style = Style(
            background: .linearGradient(from: teal, to: amber, angle: 30), padding: 0.15,
            cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0.8)
        // A recording of one colour looks the same at any zoom, so any difference would be
        // the rectangle, its corners or its shadow moving.
        let frame = try makeFrame(filledWith: RGBAColor(red: 0x40, green: 0x80, blue: 0xC0), width: 16, height: 16)
        let plain = try render(makeZoomProject([], style: style), frame: frame, width: 192, height: 192)
        let zoomed = try render(
            makeZoomProject([zoomRegion(1000, 5000)], style: style), frame: frame, width: 192, height: 192,
            at: .milliseconds(3000))
        let rect = CompositionPlan(project: makeZoomProject([], style: style)).layout(width: 192, height: 192)
            .recordingRect
        var worstInside = 0
        var differencesOutside = 0
        for y in 0..<192 {
            for x in 0..<192 {
                let difference = zip(plain[x, y], zoomed[x, y]).map { abs($0 - $1) }.max() ?? 0
                let isInside =
                    (rect.x..<rect.x + rect.width).contains(x) && (rect.y..<rect.y + rect.height).contains(y)
                if isInside {
                    worstInside = max(worstInside, difference)
                } else if difference > 0 {
                    differencesOutside += 1
                }
            }
        }
        #expect(differencesOutside == 0)
        // Filtering one colour may round differently by one step.
        #expect(worstInside <= 1)
    }

    /// A 64-texel recording drawn 16 pixels wide is one texel per pixel at 4x and two at
    /// 2x. With squares of that many texels, each pixel is exactly one square of the
    /// checkerboard, not an average of several.
    @Test(arguments: [(4.0, 1), (2.0, 2)])
    func zoomSamplesAtTheZoomedTexelsPerPixel(scale: Double, square: Int) throws {
        let white: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]
        let black: [UInt8] = [0, 0, 0, 0xFF]
        var pixels: [UInt8] = []
        for y in 0..<64 {
            for x in 0..<64 {
                pixels += (x / square + y / square) % 2 == 0 ? white : black
            }
        }
        let frame = try makeFrame(width: 64, height: 64, pixels: pixels)
        let middle = NormalizedPoint(x: 0.5, y: 0.5)
        let project = makeZoomProject(
            [zoomRegion(1000, 5000, scale: scale, focus: middle)], size: 64,
            style: Style(padding: 0, cornerRadius: 0, shadow: 0))
        let image = try render(project, frame: frame, width: 16, height: 16, at: .milliseconds(3000))
        // The view starts at texel (24, 24) at 4x and (16, 16) at 2x. Both start a white square.
        for (x, y) in [(0, 0), (1, 0), (4, 7), (8, 8), (15, 14), (15, 15)] {
            let expected = (x + y) % 2 == 0 ? [255, 255, 255, 255] : [0, 0, 0, 255]
            #expect(isClose(image[x, y], expected), "\(scale)x at \(x), \(y): \(image[x, y])")
        }
    }
}

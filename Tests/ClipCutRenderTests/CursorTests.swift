import ClipCutCore
import Metal
import Testing

@testable import ClipCutRender

/// Cursor pictures drawn on real frames. As in `ZoomTests`, the recording is 16 x 16 and
/// drawn at (50, 50), 100 pixels wide and high, in a 200 x 200 target: a point of a
/// cursor picture is 12.5 pixels there at a cursor size of 1.
extension GPUTests.CompositorTests {
    var red: [Int] { [255, 0, 0, 255] }

    /// A picture of 4 x 4 points whose left half is red and whose right half is clear.
    func makeHalfRedPicture(hotSpot: Double = 0) throws -> CursorPicture {
        var pixels: [UInt8] = []
        for _ in 0..<8 {
            for x in 0..<8 { pixels += x < 4 ? [255, 0, 0, 255] : [0, 0, 0, 0] }
        }
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: hotSpot, hotSpotY: hotSpot)
        return try CursorPicture(pixels: pixels, width: 8, height: 8, metrics: metrics, device: renderDevice)
    }

    /// A pale pointer with a dark edge and its tip at the top left, 6 x 8 points at eight
    /// pixels to a point. It stands in for the system's arrow, which can change.
    func makePointerPicture() throws -> CursorPicture {
        let corners: [SIMD2<Double>] = [SIMD2(2, 2), SIMD2(2, 60), SIMD2(44, 44)]
        var pixels: [UInt8] = []
        for y in 0..<64 {
            for x in 0..<48 {
                let point = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                // How far inside each edge the texel is; the corners run anticlockwise on screen.
                let inside =
                    (0..<3).map { index -> Double in
                        let edge = corners[(index + 1) % 3] - corners[index]
                        let offset = point - corners[index]
                        return (edge.y * offset.x - edge.x * offset.y)
                            / (edge.x * edge.x + edge.y * edge.y).squareRoot()
                    }.min() ?? 0
                let edge: [UInt8] = [27, 42, 65, 255]
                let fill: [UInt8] = [240, 236, 228, 255]
                pixels += inside < 0 ? [0, 0, 0, 0] : inside < 3 ? edge : fill
            }
        }
        let metrics = CursorMetrics(width: 6, height: 8, hotSpotX: 0.25, hotSpotY: 0.25)
        return try CursorPicture(pixels: pixels, width: 48, height: 64, metrics: metrics, device: renderDevice)
    }

    func move(_ milliseconds: Int64, _ x: Double, _ y: Double) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: .move(x: x, y: y))
    }

    func renderCursor(
        _ project: Project, _ events: [InputEvent], _ picture: CursorPicture?, at milliseconds: Int64 = 0,
        frame: (any MTLTexture)? = nil
    ) throws -> Image {
        try render(
            CompositionPlan(project: project, events: events),
            frame: frame ?? makeFrame(filledWith: amber, width: 16, height: 16),
            cursor: picture, into: compositor.makeTarget(width: 200, height: 200), at: .milliseconds(milliseconds))
    }

    @Test func cursorIsDrawnWithItsHotSpotOnThePointer() throws {
        let project = makeZoomProject([], style: flat)
        // The pointer at (4, 4) of 16 is at (75, 75) of the target; the picture is 50 pixels wide.
        let image = try renderCursor(project, [move(0, 4, 4)], makeHalfRedPicture())
        #expect(image[87, 100] == red)
        #expect(image[78, 78] == red && image[96, 120] == red)
        #expect(isClose(image[112, 100], bytes(amber)), "the clear half: \(image[112, 100])")
        #expect(isClose(image[72, 100], bytes(amber)) && isClose(image[87, 128], bytes(amber)))
        // With the hot spot in the picture's middle, the picture is up and left by half its size.
        let centred = try renderCursor(project, [move(0, 4, 4)], makeHalfRedPicture(hotSpot: 2))
        #expect(centred[62, 75] == red && centred[53, 53] == red)
        #expect(isClose(centred[87, 100], bytes(amber)), "\(centred[87, 100])")
    }

    @Test func cursorSizeFollowsTheProjectAndStaysInsideTheRecording() throws {
        var project = makeZoomProject([], style: flat)
        project.cursor.scale = 2
        // The pointer at (12, 4) is at (125, 75). At twice the size the red half is 50 pixels
        // wide and 100 high, and the recording ends at 150.
        let image = try renderCursor(project, [move(0, 12, 4)], makeHalfRedPicture())
        #expect(image[140, 100] == red && image[135, 145] == red)
        #expect(isClose(image[152, 100], bytes(teal)), "past the recording: \(image[152, 100])")
        #expect(isClose(image[140, 152], bytes(teal)), "below the recording: \(image[140, 152])")
        #expect(isClose(image[120, 100], bytes(amber)))
    }

    @Test func cursorZoomsAndMovesWithThePicture() throws {
        // Twice the size around (0.25, 0.75): the pointer at (4, 12) is in the middle of the
        // target, and a point of the picture is 25 pixels.
        let project = makeZoomProject([zoomRegion(1000, 5000)], style: flat)
        let image = try renderCursor(project, [move(0, 4, 12)], makeHalfRedPicture(), at: 3000)
        #expect(image[125, 125] == red && image[108, 140] == red)
        #expect(isClose(image[97, 125], bytes(amber)) && isClose(image[125, 97], bytes(amber)))
        #expect(isClose(image[152, 125], bytes(teal)))
    }

    @Test func aFrameWithoutACursorIsDrawnAsBefore() throws {
        let project = makeZoomProject([], style: Style(padding: 0.2, cornerRadius: 0.05, shadow: 0.6))
        let frame = try makeBlockFrame()
        let plain = try render(project, frame: frame, width: 200, height: 200)
        let picture = try makeHalfRedPicture()
        // No events, the pointer outside the recorded area, and no picture.
        #expect(try renderCursor(project, [], picture, frame: frame) == plain)
        #expect(try renderCursor(project, [move(0, 4, 4), move(100, 16, 4)], picture, at: 200, frame: frame) == plain)
        #expect(try renderCursor(project, [move(0, 4, 4)], nil, frame: frame) == plain)
        #expect(try renderCursor(project, [move(0, 4, 4)], picture, frame: frame) != plain)
    }

    @Test func halfClearWhiteIsBlendedInLinearLight() throws {
        // White at half strength, premultiplied as a bitmap context stores it, over black:
        // half the light, which is stored as 188.
        let pixels = [UInt8](repeating: 128, count: 8 * 8 * 4)
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: 0)
        let picture = try CursorPicture(pixels: pixels, width: 8, height: 8, metrics: metrics, device: renderDevice)
        let black = try makeFrame(filledWith: RGBAColor(red: 0, green: 0, blue: 0), width: 16, height: 16)
        let image = try renderCursor(makeZoomProject([], style: flat), [move(0, 4, 4)], picture, frame: black)
        #expect(isClose(image[100, 100], [188, 188, 188, 255]), "\(image[100, 100])")
    }

    @Test func aPictureDrawnSmallIsAveragedNotSampled() throws {
        // A checkerboard of single black and white pixels, 128 a side, drawn 12.5 pixels wide
        // from (75, 75).
        var pixels: [UInt8] = []
        for y in 0..<128 {
            for x in 0..<128 { pixels += (x + y) % 2 == 0 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
        }
        let metrics = CursorMetrics(width: 1, height: 1, hotSpotX: 0, hotSpotY: 0)
        let picture = try CursorPicture(pixels: pixels, width: 128, height: 128, metrics: metrics, device: renderDevice)
        let image = try renderCursor(makeZoomProject([], style: flat), [move(0, 4, 4)], picture)
        for (x, y) in [(78, 78), (81, 81), (84, 80)] {
            #expect(isClose(image[x, y], [188, 188, 188, 255], tolerance: 3), "\(x), \(y): \(image[x, y])")
        }
    }

    @Test func aPictureWithMorePixelsOneWayIsAveragedThatWayToo() throws {
        // Rows of single black and white pixels, 8 wide and 128 high, drawn 12.5 pixels square.
        var pixels: [UInt8] = []
        for y in 0..<128 {
            for _ in 0..<8 { pixels += y % 2 == 0 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
        }
        let metrics = CursorMetrics(width: 1, height: 1, hotSpotX: 0, hotSpotY: 0)
        let picture = try CursorPicture(pixels: pixels, width: 8, height: 128, metrics: metrics, device: renderDevice)
        let image = try renderCursor(makeZoomProject([], style: flat), [move(0, 4, 4)], picture)
        for (x, y) in [(78, 78), (81, 81), (84, 80)] {
            #expect(isClose(image[x, y], [188, 188, 188, 255], tolerance: 3), "\(x), \(y): \(image[x, y])")
        }
    }

    @Test func aPictureFilledToItsEdgesHasCleanEdges() throws {
        // All red, drawn from (75, 75) to (125, 125): red to its last pixel, nothing past it.
        let pixels = [UInt8]((0..<64).flatMap { _ in [255, 0, 0, 255] as [UInt8] })
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: 0)
        let picture = try CursorPicture(pixels: pixels, width: 8, height: 8, metrics: metrics, device: renderDevice)
        let project = makeZoomProject([], style: flat)
        let image = try renderCursor(project, [move(0, 4, 4)], picture)
        #expect(image[75, 75] == red && image[124, 124] == red && image[75, 124] == red)
        #expect(isClose(image[74, 100], bytes(amber)) && isClose(image[125, 100], bytes(amber)))
        #expect(isClose(image[100, 74], bytes(amber)) && isClose(image[100, 125], bytes(amber)))
        // Half a pixel to the right, the pixels at both edges are half covered.
        let moved = try renderCursor(project, [move(0, 4.08, 4)], picture)
        #expect(isClose(moved[75, 100], [249, 141, 55, 255], tolerance: 3), "\(moved[75, 100])")
        #expect(isClose(moved[125, 100], [249, 141, 55, 255], tolerance: 3), "\(moved[125, 100])")
        #expect(moved[76, 100] == red && moved[124, 100] == red)
        #expect(isClose(moved[74, 100], bytes(amber)) && isClose(moved[126, 100], bytes(amber)))
    }

    @Test func aPictureOfOnePixelIsDrawn() throws {
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: 0)
        let picture = try CursorPicture(
            pixels: [255, 0, 0, 255], width: 1, height: 1, metrics: metrics, device: renderDevice)
        let image = try renderCursor(makeZoomProject([], style: flat), [move(0, 4, 4)], picture)
        #expect(image[100, 100] == red && image[76, 76] == red)
    }

    @Test func aPictureThatDoesNotArriveIsSentAgain() throws {
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: 0)
        let pixels = Array([[UInt8]](repeating: [255, 0, 0, 255], count: 64).joined())
        func picture(emptyUntil whole: Int) throws -> CursorPicture {
            try CursorPicture(
                pixels: pixels, width: 8, height: 8, metrics: metrics, device: renderDevice,
                sending: { bytes, attempt in if attempt < whole { bytes.initializeMemory(as: UInt8.self, repeating: 0) }
                })
        }
        let image = try renderCursor(makeZoomProject([], style: flat), [move(0, 4, 4)], picture(emptyUntil: 3))
        #expect(image[110, 110] == red)
        #expect(throws: RenderError.self) { _ = try picture(emptyUntil: 4) }
    }

    @Test func encodingFramesWithACursorAllocatesNothing() throws {
        let plan = CompositionPlan(project: makeZoomProject([], style: flat), events: [move(0, 4, 4), move(500, 9, 9)])
        let frame = try makeFrame(filledWith: amber, width: 16, height: 16)
        let target = try compositor.makeTarget(width: 200, height: 200)
        let picture = try makeHalfRedPicture()
        var made = 0
        for index in 0..<60 {
            let commands = try #require(renderDevice.queue.makeCommandBuffer())
            made += try DeviceAllocationCounter.counting(on: renderDevice.device) {
                try compositor.encode(
                    plan, frame: frame, cursor: picture, at: .milliseconds(Int64(index) * 16), into: target,
                    on: commands)
            }
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.error == nil)
        }
        #expect(made == 0, "encoding 60 frames with a cursor made \(made) GPU resources")
    }

    @Test func refusesPicturesItCannotHold() {
        let metrics = CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: 0)
        for (width, height, count) in [(0, 8, 0), (8, 8, 255), (2048, 1, 8192)] {
            let error = #expect(throws: RenderError.self) {
                _ = try CursorPicture(
                    pixels: [UInt8](repeating: 0, count: count), width: width, height: height, metrics: metrics,
                    device: renderDevice)
            }
            guard case .invalidCursor? = error else {
                Issue.record("expected invalidCursor, got \(String(describing: error))")
                continue
            }
        }
    }

    @Test(arguments: [
        CursorMetrics(width: 1e300, height: 4, hotSpotX: 0, hotSpotY: 0),
        CursorMetrics(width: 4, height: 0.5, hotSpotX: 0, hotSpotY: 0),
        CursorMetrics(width: .nan, height: 4, hotSpotX: 0, hotSpotY: 0),
        CursorMetrics(width: 4, height: 4, hotSpotX: 5, hotSpotY: 0),
        CursorMetrics(width: 4, height: 4, hotSpotX: 0, hotSpotY: -1),
    ])
    func refusesMetricsThatWouldDrawAtNoSaneSize(_ metrics: CursorMetrics) {
        let error = #expect(throws: RenderError.self) {
            _ = try CursorPicture(
                pixels: [UInt8](repeating: 0, count: 64), width: 4, height: 4, metrics: metrics, device: renderDevice)
        }
        guard case .invalidCursor? = error else {
            Issue.record("expected invalidCursor, got \(String(describing: error))")
            return
        }
    }

    /// One faint pixel is something to see.
    @Test func onlyAnArrowWithNothingInItIsBlank() {
        var pixels = [UInt8](repeating: 0, count: 4 * 6)
        #expect(CursorBitmap.isBlank(pixels))
        pixels[23] = 1
        #expect(!CursorBitmap.isBlank(pixels))
    }

    /// AppKit can say for a while that the arrow has no size.
    @Test @MainActor func anArrowThatCannotBeReadIsAskedForAgain() async throws {
        let arrow = CursorBitmap(
            pixels: [0, 0, 0, 255], width: 1, height: 1,
            metrics: CursorMetrics(width: 1, height: 1, hotSpotX: 0, hotSpotY: 0))
        for failures in [0, 1, 4, 5] {
            var (reads, waits) = (0, [Duration]())
            func read() throws -> CursorBitmap {
                reads += 1
                guard reads > failures else { throw RenderError.invalidCursor("read \(reads)") }
                return arrow
            }
            do {
                let found = try await CursorBitmap.retrying(read) { waits.append($0) }
                #expect(found.pixels == arrow.pixels && failures < 5)
            } catch {
                // After the last read, the export and the preview log what it said.
                #expect(failures == 5 && String(describing: error).contains("read 5"))
            }
            #expect(reads == min(failures + 1, 5))
            let all: [Duration] = [.milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800)]
            #expect(waits == Array(all.prefix(failures)))
        }
    }

    @Test func theSystemArrowLoads() async throws {
        let bitmap = try await CursorBitmap.systemArrow()
        let arrow = try CursorPicture(bitmap, device: renderDevice)
        let size = "\(arrow.metrics), \(arrow.texture.width) x \(arrow.texture.height) pixels"
        #expect((8.0...64.0).contains(arrow.metrics.width) && (8.0...64.0).contains(arrow.metrics.height), "\(size)")
        // Ten pixels to a point, with smaller sizes for when it is drawn small.
        #expect(Double(arrow.texture.width) == arrow.metrics.width * 10, "\(size)")
        #expect(arrow.texture.mipmapLevelCount > 1)
        // Drawn at four pixels to a point with the pointer at (40, 20): the arrow's body is
        // below and right of its tip, and there is nothing above and left of it.
        let style = Style(background: .solid(teal), padding: 0, cornerRadius: 0, shadow: 0)
        let project = makeProject(recordingWidth: 160, recordingHeight: 90, style: style)
        let image = try render(
            CompositionPlan(project: project, events: [move(0, 20, 10)]),
            frame: makeFrame(filledWith: amber, width: 160, height: 90), cursor: arrow,
            into: compositor.makeTarget(width: 320, height: 180), at: .zero)
        #expect(!isClose(image[44, 32], bytes(amber), tolerance: 60), "in the body: \(image[44, 32]), \(size)")
        #expect(isClose(image[28, 8], bytes(amber), tolerance: 8), "above the tip: \(image[28, 8]), \(size)")
        #expect(isClose(image[150, 100], bytes(amber)), "away from the arrow: \(image[150, 100])")
    }
}

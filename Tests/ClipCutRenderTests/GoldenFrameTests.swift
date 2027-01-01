import ClipCutCore
import Metal
import Testing

@testable import ClipCutRender

/// Whole frames drawn on the GPU and compared with the pictures in `Goldens`.
/// `Goldens/README.md` says how to add a scene and how to record its picture.
extension GPUTests.CompositorTests {
    enum GoldenScene: String, CaseIterable {
        case defaultStyle = "default-style"
        case gradientAndRoundCorners = "gradient-round-corners"
        case noPadding = "no-padding"
        case tallRecording = "tall-recording"
        case zoomed = "zoomed"
        case zoomClosingIn = "zoom-closing-in"
        case shrunkRecording = "shrunk-recording"
        case cursor = "cursor"
        case largeCursorZoomed = "large-cursor-zoomed"
        case smoothedCursor = "smoothed-cursor"

        /// The recording's size in pixels. Small, so every block of the chart is drawn large,
        /// but for `shrunkRecording`, which is drawn at under a third of its size as a
        /// recording of a large display is.
        var recording: (width: Int, height: Int) {
            switch self {
            case .tallRecording: (54, 96)
            case .shrunkRecording: (768, 432)
            default: (96, 54)
            }
        }

        /// The frame's pixel format: capture's for `shrunkRecording`.
        var format: MTLPixelFormat { self == .shrunkRecording ? .bgra8Unorm : .rgba8Unorm }

        var style: Style {
            let ink = RGBAColor(red: 0x1B, green: 0x2A, blue: 0x41)
            let clay = RGBAColor(red: 0xD9, green: 0x7B, blue: 0x4F)
            // Enough for the whole shadow, and the recording small enough to be shrunk.
            let padding = 56 / Style.referenceSize
            switch self {
            case .defaultStyle:
                return Style()
            case .zoomed, .zoomClosingIn, .shrunkRecording, .cursor, .largeCursorZoomed, .smoothedCursor:
                return Style(padding: padding)
            case .gradientAndRoundCorners:
                return Style(
                    background: .linearGradient(from: ink, to: clay, angle: 30),
                    padding: Style.paddingRange.upperBound, cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 1)
            case .noPadding:
                return Style(background: .solid(ink), padding: 0, cornerRadius: 0, shadow: 0)
            case .tallRecording:
                return Style(background: .linearGradient(from: clay, to: ink, angle: 90), padding: padding, shadow: 0.8)
            }
        }

        /// A ten-second project. The zoom scenes zoom to twice the size, around a point in
        /// the lower left, from 1 s to 5 s.
        var project: Project {
            var project = makeProject(recordingWidth: recording.width, recordingHeight: recording.height, style: style)
            if self == .zoomed || self == .zoomClosingIn || self == .largeCursorZoomed {
                project.zoom = ZoomSettings(isEnabled: true, regions: [zoomRegion(1000, 5000)])
            }
            if self == .largeCursorZoomed { project.cursor.scale = 2 }
            return project
        }

        /// Where the pointer is. The cursor scenes have it over the lower left of the
        /// recording, but for `smoothedCursor`: there it goes right, then turns down at
        /// (60, 15), and is drawn at the turn.
        var events: [InputEvent] {
            switch self {
            case .cursor, .largeCursorZoomed: [InputEvent(time: .zero, kind: .move(x: 30.25, y: 34.5))]
            case .smoothedCursor:
                (0...24).map { step in
                    let along = Double(step) * 4
                    let place = along < 48 ? (12 + along, 15) : (60, along - 33)
                    return InputEvent(time: .milliseconds(Int64(step) * 20), kind: .move(x: place.0, y: place.1))
                }
            default: []
            }
        }

        /// The output time drawn: halfway into the move for `zoomClosingIn`.
        var time: MediaTime {
            switch self {
            case .zoomed, .largeCursorZoomed: .milliseconds(3000)
            case .zoomClosingIn: .milliseconds(1300)
            case .smoothedCursor: .milliseconds(240)
            default: .zero
            }
        }
    }

    /// A frame with a pale two-pixel border around eight columns and four rows of blocks,
    /// each its own colour, so a flipped, shifted or wrongly scaled recording shows.
    func makeChartFrame(width: Int, height: Int, format: MTLPixelFormat = .rgba8Unorm) throws -> any MTLTexture {
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                var pixel: [UInt8] = [240, 236, 228, 255]
                if min(x, y, width - 1 - x, height - 1 - y) >= 2 {
                    let column = x * 8 / width
                    let row = y * 4 / height
                    pixel = [UInt8(40 + 28 * column), UInt8(60 + 60 * row), UInt8(250 - 20 * (column + row)), 255]
                }
                // Blue comes first in a BGRA frame.
                if format == .bgra8Unorm { pixel.swapAt(0, 2) }
                pixels += pixel
            }
        }
        return try makeFrame(width: width, height: height, pixels: pixels, format: format)
    }

    @Test(arguments: GoldenScene.allCases)
    func frameMatchesItsGoldenPicture(_ scene: GoldenScene) throws {
        let frame = try makeChartFrame(
            width: scene.recording.width, height: scene.recording.height, format: scene.format)
        let plan = CompositionPlan(project: scene.project, events: scene.events)
        let image = try render(
            plan, frame: frame, cursor: makePointerPicture(), into: compositor.makeTarget(width: 320, height: 180),
            at: scene.time)
        let drawn = GoldenImage(width: 320, height: 180, pixels: image.pixels)
        if let problem = try GoldenFolder.standard.mismatch(of: drawn, named: scene.rawValue) {
            Issue.record(Comment(rawValue: problem))
        }
    }

    /// The `cursor` picture is of a recording that does not say how many pixels were in a
    /// point. It is also the picture of one with 2, and of one with 1 or 4 whose cursor was
    /// made as much larger or smaller.
    @Test(arguments: [(2.0, 1.0), (1, 2), (4, 0.5)])
    func aKnownScaleMatchesTheSamePicture(pixelsPerPoint: Double, cursorScale: Double) throws {
        let scene = GoldenScene.cursor
        #expect(scene.project.recording.pixelsPerPoint == nil)
        var project = scene.project
        project.recording.pixelsPerPoint = pixelsPerPoint
        project.cursor.scale = cursorScale
        let frame = try makeChartFrame(width: scene.recording.width, height: scene.recording.height)
        let image = try render(
            CompositionPlan(project: project, events: scene.events), frame: frame, cursor: makePointerPicture(),
            into: compositor.makeTarget(width: 320, height: 180), at: scene.time)
        let drawn = GoldenImage(width: 320, height: 180, pixels: image.pixels)
        if let problem = try GoldenFolder.standard.mismatch(of: drawn, named: scene.rawValue) {
            Issue.record(Comment(rawValue: problem))
        }
    }
}

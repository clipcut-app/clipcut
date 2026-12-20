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

        /// The recording's size in pixels. Small, so every block of the chart is drawn large.
        var recording: (width: Int, height: Int) { self == .tallRecording ? (54, 96) : (96, 54) }

        var style: Style {
            let ink = RGBAColor(red: 0x1B, green: 0x2A, blue: 0x41)
            let clay = RGBAColor(red: 0xD9, green: 0x7B, blue: 0x4F)
            switch self {
            case .defaultStyle, .zoomed, .zoomClosingIn:
                return Style()
            case .gradientAndRoundCorners:
                return Style(
                    background: .linearGradient(from: ink, to: clay, angle: 30),
                    padding: Style.paddingRange.upperBound, cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 1)
            case .noPadding:
                return Style(background: .solid(ink), padding: 0, cornerRadius: 0, shadow: 0)
            case .tallRecording:
                return Style(background: .linearGradient(from: clay, to: ink, angle: 90), shadow: 0.8)
            }
        }

        /// A ten-second project. The zoom scenes zoom to twice the size, around a point in
        /// the lower left, from 1 s to 5 s.
        var project: Project {
            var project = makeProject(recordingWidth: recording.width, recordingHeight: recording.height, style: style)
            if self == .zoomed || self == .zoomClosingIn {
                project.zoom = ZoomSettings(isEnabled: true, regions: [zoomRegion(1000, 5000)])
            }
            return project
        }

        /// The output time drawn: halfway into the move for `zoomClosingIn`.
        var time: MediaTime {
            switch self {
            case .zoomed: .milliseconds(3000)
            case .zoomClosingIn: .milliseconds(1300)
            default: .zero
            }
        }
    }

    /// A frame with a pale two-pixel border around eight columns and four rows of blocks,
    /// each its own colour, so a flipped, shifted or wrongly scaled recording shows.
    func makeChartFrame(width: Int, height: Int) throws -> any MTLTexture {
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                if min(x, y, width - 1 - x, height - 1 - y) < 2 {
                    pixels += [240, 236, 228, 255]
                } else {
                    let column = x * 8 / width
                    let row = y * 4 / height
                    pixels += [UInt8(40 + 28 * column), UInt8(60 + 60 * row), UInt8(250 - 20 * (column + row)), 255]
                }
            }
        }
        return try makeFrame(width: width, height: height, pixels: pixels)
    }

    @Test(arguments: GoldenScene.allCases)
    func frameMatchesItsGoldenPicture(_ scene: GoldenScene) throws {
        let frame = try makeChartFrame(width: scene.recording.width, height: scene.recording.height)
        let image = try render(scene.project, frame: frame, width: 320, height: 180, at: scene.time)
        let drawn = GoldenImage(width: 320, height: 180, pixels: image.pixels)
        if let problem = try GoldenFolder.standard.mismatch(of: drawn, named: scene.rawValue) {
            Issue.record(Comment(rawValue: problem))
        }
    }
}

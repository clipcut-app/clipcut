import ClipCutCore
import Testing

@testable import ClipCutRender

func makeProject(
    recordingWidth: Int = 1920, recordingHeight: Int = 1080, style: Style = Style(),
    duration: MediaTime = MediaTime(nanoseconds: 10_000_000_000)
) -> Project {
    Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: recordingWidth, pixelHeight: recordingHeight),
        duration: duration,
        style: style)
}

@Suite struct CompositionPlanTests {
    let black = RGBAColor(red: 0, green: 0, blue: 0)
    let white = RGBAColor(red: 255, green: 255, blue: 255)

    @Test func fitsTheRecordingInsideThePadding() {
        let plan = CompositionPlan(project: makeProject(style: Style(padding: 0.1, cornerRadius: 0.03)))
        let layout = plan.layout(width: 1920, height: 1080)
        // Padding is 10% of 1080 = 108 on every side, leaving 1704x864; height limits the fit.
        #expect(layout.recordingRect == PixelRect(x: 192, y: 108, width: 1536, height: 864))
        // Corner radius is a fraction of the frame's shorter side, like padding.
        #expect(abs(layout.cornerRadius - 0.03 * 1080) < 1e-9)
    }

    @Test func layoutScalesWithTheOutputSize() {
        let plan = CompositionPlan(project: makeProject(style: Style(padding: 0.1, cornerRadius: 0.03, shadow: 0.7)))
        let small = plan.layout(width: 1920, height: 1080)
        let large = plan.layout(width: 3840, height: 2160)
        #expect(large.recordingRect == PixelRect(x: 384, y: 216, width: 3072, height: 1728))
        #expect(abs(large.cornerRadius - 2 * small.cornerRadius) < 1e-9)
        #expect(abs(large.shadowBlur - 2 * small.shadowBlur) < 1e-9)
        #expect(abs(large.shadowOffset - 2 * small.shadowOffset) < 1e-9)
        #expect(large.shadowOpacity == small.shadowOpacity)
    }

    @Test func shadowStrengthGrowsEvenlyFromNone() {
        func layout(_ shadow: Double) -> CompositionLayout {
            CompositionPlan(project: makeProject(style: Style(shadow: shadow))).layout(width: 800, height: 450)
        }
        let none = layout(0)
        #expect(none.shadowOpacity == 0 && none.shadowBlur == 0 && none.shadowOffset == 0)
        let standard = layout(0.5)
        #expect(abs(standard.shadowBlur - 24) < 1e-9)
        #expect(abs(standard.shadowOffset - 24) < 1e-9)
        #expect(abs(standard.shadowOpacity - 0.45) < 1e-9)
        let full = layout(1)
        #expect(abs(full.shadowBlur - 48) < 1e-9 && abs(full.shadowOpacity - 0.9) < 1e-9)
    }

    @Test func tallRecordingIsCentredInAWideFrame() {
        let plan = CompositionPlan(
            project: makeProject(recordingWidth: 1000, recordingHeight: 2000, style: Style(padding: 0)))
        let layout = plan.layout(width: 1600, height: 900)
        #expect(layout.recordingRect == PixelRect(x: 575, y: 0, width: 450, height: 900))
    }

    @Test func clampsStyleValuesOutsideTheirRanges() {
        let style = Style(padding: 3, cornerRadius: -1, shadow: .nan)
        let plan = CompositionPlan(project: makeProject(style: style))
        #expect(plan.style.padding == Style.paddingRange.upperBound)
        #expect(plan.style.cornerRadius == 0)
        #expect(plan.style.shadow == 0)
        #expect(plan.layout(width: 100, height: 100).shadowOpacity == 0)
        let round = CompositionPlan(project: makeProject(style: Style(cornerRadius: 0.5)))
        #expect(round.style.cornerRadius == Style.cornerRadiusRange.upperBound)
    }

    @Test func uniformsMatchTheShaderLayout() {
        #expect(MemoryLayout<CompositorUniforms>.size == 144)
        #expect(MemoryLayout<CompositorUniforms>.stride == 144)
    }

    @Test(arguments: [
        (0.0, (0.0, 50.0), (200.0, 50.0)),
        (90.0, (100.0, 0.0), (100.0, 100.0)),
        (180.0, (200.0, 50.0), (0.0, 50.0)),
        (45.0, (0.0, 0.0), (200.0, 100.0)),
    ])
    func gradientRunsCornerToCornerAlongItsAngle(angle: Double, start: (Double, Double), end: (Double, Double)) {
        let style = Style(background: .linearGradient(from: black, to: white, angle: angle))
        let gradient = CompositionPlan(project: makeProject(style: style))
            .uniforms(
                width: 200, height: 100, sourceWidth: 1, sourceHeight: 1, sourceIsEncoded: true, encodeOutput: true
            )
            .gradient
        func position(_ point: (Double, Double)) -> Double {
            point.0 * Double(gradient.x) + point.1 * Double(gradient.y) + Double(gradient.z)
        }
        #expect(abs(position(start)) < 1e-5)
        #expect(abs(position(end) - 1) < 1e-5)
    }

    /// The largest number a project file can hold is 128 degrees past a whole number of turns.
    @Test(arguments: [
        (Double.greatestFiniteMagnitude, 128.0), (-Double.greatestFiniteMagnitude, -128.0), (765.0, 45.0),
        (-450.0, -90.0),
    ])
    func anAngleOfMoreThanATurnIsTheSameAsTheRestOfIt(angle: Double, rest: Double) {
        func gradient(_ angle: Double) -> SIMD4<Float> {
            let style = Style(background: .linearGradient(from: black, to: white, angle: angle))
            return CompositionPlan(project: makeProject(style: style))
                .uniforms(
                    width: 200, height: 100, sourceWidth: 1, sourceHeight: 1, sourceIsEncoded: true, encodeOutput: true
                )
                .gradient
        }
        let found = gradient(angle)
        #expect((0..<4).allSatisfy { found[$0].isFinite })
        #expect(found != .zero)
        #expect(found == gradient(rest))
    }

    @Test func solidBackgroundHasNoGradient() {
        let plan = CompositionPlan(project: makeProject(style: Style(background: .solid(white))))
        let uniforms = plan.uniforms(
            width: 64, height: 64, sourceWidth: 64, sourceHeight: 64, sourceIsEncoded: true, encodeOutput: true)
        #expect(uniforms.gradient == .zero)
        #expect(uniforms.backgroundFrom == uniforms.backgroundTo)
    }

    @Test func oklabMatchesReferenceValues() {
        let whiteLab = Oklab.convert(white)
        #expect(abs(whiteLab.x - 1) < 1e-4 && abs(whiteLab.y) < 1e-4 && abs(whiteLab.z) < 1e-4)
        #expect(Oklab.convert(black) == SIMD4(0, 0, 0, 1))
        // Pure sRGB red is (0.6280, 0.2249, 0.1258) in Oklab.
        let red = Oklab.convert(RGBAColor(red: 255, green: 0, blue: 0, alpha: 0x80))
        #expect(abs(red.x - 0.6280) < 1e-3 && abs(red.y - 0.2249) < 1e-3 && abs(red.z - 0.1258) < 1e-3)
        #expect(abs(red.w - 128.0 / 255) < 1e-6)
    }

    @Test func samplingReportsTexelsPerPixelAndColourFlags() {
        let plan = CompositionPlan(project: makeProject(style: Style(padding: 0)))
        let uniforms = plan.uniforms(
            width: 960, height: 540, sourceWidth: 1920, sourceHeight: 1080, sourceIsEncoded: true, encodeOutput: false)
        #expect(uniforms.sampling == SIMD4(2, 2, 1, 0))
        #expect(uniforms.rect == SIMD4(0, 0, 960, 540))
    }

    @Test func cursorUniformsHoldItsCornersAndTheMipmapLevelToRead() {
        let plan = CompositionPlan(project: makeProject(style: Style(padding: 0)))
        func uniforms(_ cursor: CursorFrame?, texels: (width: Int, height: Int)) -> CompositorUniforms {
            plan.uniforms(
                width: 960, height: 540, sourceWidth: 1920, sourceHeight: 1080, sourceIsEncoded: true,
                encodeOutput: false, cursor: cursor, cursorTexels: texels)
        }
        let frame = CursorFrame(x: 10.5, y: 20, width: 16, height: 32)
        // Four texels to a pixel each way is the third size down, counting from 0.
        let even = uniforms(frame, texels: (64, 128))
        #expect(even.cursor == SIMD4(10.5, 20, 26.5, 52))
        #expect(even.cursorSampling == SIMD4(2, 0, 0, 0))
        // The axis with more texels to a pixel decides.
        #expect(uniforms(frame, texels: (16, 256)).cursorSampling.x == 3)
        #expect(uniforms(frame, texels: (128, 32)).cursorSampling.x == 3)
        // A picture drawn larger than it is stored is read at full size.
        #expect(uniforms(frame, texels: (8, 8)).cursorSampling.x == 0)
        let none = uniforms(nil, texels: (64, 64))
        #expect(none.cursor == .zero && none.cursorSampling == .zero)
    }
}

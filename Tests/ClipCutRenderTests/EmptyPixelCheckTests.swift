import ClipCutCore
import Metal
import Testing

@testable import ClipCutRender

extension GPUTests.CompositorTests {
    /// Draws a square recording and returns whether it was found to have an empty pixel.
    private func findsEmptyPixels(
        in project: Project, side: Int, emptyAt empty: (x: Int, y: Int)? = nil,
        format: MTLPixelFormat, target size: (width: Int, height: Int), at time: MediaTime = .zero
    ) throws -> Bool {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        // Black and opaque everywhere, as the darkest recording is.
        for pixel in 0..<side * side { pixels.replaceSubrange(pixel * 4..<pixel * 4 + 3, with: [0, 0, 0]) }
        if let empty { pixels[(empty.y * side + empty.x) * 4 + 3] = 0 }
        let frame = try makeFrame(width: side, height: side, pixels: pixels, format: format)
        let check = try EmptyPixelCheck(device: renderDevice)
        let commands = try #require(renderDevice.queue.makeCommandBuffer())
        try compositor.encode(
            CompositionPlan(project: project), frame: frame, at: time,
            into: compositor.makeTarget(width: size.width, height: size.height), on: commands, check: check)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)
        return check.foundEmptyPixels
    }

    /// A false alarm would make a good recording impossible to save, so every way a
    /// recording meets the background, and every size it is drawn at, is tried.
    @Test(arguments: [MTLPixelFormat.bgra8Unorm, .bgra8Unorm_srgb])
    func anOpaqueRecordingIsNeverFoundEmpty(format: MTLPixelFormat) throws {
        for style in [
            Style(padding: 0, cornerRadius: 0, shadow: 0),
            Style(padding: 0.1, cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 1),
            Style(padding: 0.037, cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0.5),
        ] {
            for size in [(64, 64), (639, 361), (97, 203), (16, 16)] {
                for side in [2, 64, 301] {
                    let project = makeZoomProject(
                        [zoomRegion(1000, 4000, scale: 3, focus: NormalizedPoint(x: 0, y: 1))], size: side,
                        style: style)
                    // Before the zoom, on its way in, and closed in on the lower left corner.
                    for time in [0, 1150, 1300, 2500] {
                        let found = try findsEmptyPixels(
                            in: project, side: side, format: format, target: size, at: .milliseconds(Int64(time)))
                        #expect(!found, "\(style), side \(side), \(size), \(time) ms")
                    }
                }
            }
        }
    }

    /// Decoded frames are plain BGRA. The other kind takes another way through the shader.
    @Test(arguments: [MTLPixelFormat.bgra8Unorm, .bgra8Unorm_srgb])
    func oneEmptyPixelIsFoundWhereItIsDrawn(format: MTLPixelFormat) throws {
        let bare = makeZoomProject([], size: 64, style: Style(padding: 0, cornerRadius: 0, shadow: 0))
        for spot in [(0, 0), (31, 40), (63, 63)] {
            // At its own size, at half the size, and at nearly twice.
            for size in [(64, 64), (32, 32), (120, 120)] {
                let found = try findsEmptyPixels(in: bare, side: 64, emptyAt: spot, format: format, target: size)
                #expect(found, "\(spot) at \(size)")
            }
        }
        // Behind a rounded corner the pixel is not drawn, so nothing is missing.
        let round = makeZoomProject(
            [], size: 64, style: Style(padding: 0, cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0))
        #expect(try !findsEmptyPixels(in: round, side: 64, emptyAt: (0, 0), format: format, target: (64, 64)))
    }

    /// Draws a square recording of one colour, with one white pixel or none, and returns
    /// whether it was found to be nothing but black.
    private func findsOnlyBlack(whiteAt white: (x: Int, y: Int)?, side: Int, padding: Double = 0) throws -> Bool {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for pixel in 0..<side * side { pixels[pixel * 4 + 3] = 255 }
        if let white {
            for channel in 0..<3 { pixels[(white.y * side + white.x) * 4 + channel] = 255 }
        }
        let frame = try makeFrame(width: side, height: side, pixels: pixels, format: .bgra8Unorm)
        let check = try EmptyPixelCheck(device: renderDevice)
        let commands = try #require(renderDevice.queue.makeCommandBuffer())
        let project = makeZoomProject([], size: side, style: Style(padding: padding, cornerRadius: 0, shadow: 0))
        try compositor.encode(
            CompositionPlan(project: project), frame: frame, at: .zero,
            into: compositor.makeTarget(width: side, height: side), on: commands, check: check)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.error == nil)
        #expect(!check.foundEmptyPixels)
        return check.foundOnlyBlack
    }

    @Test func aBlackRecordingIsFoundBlackAndAPictureIsNot() throws {
        #expect(try findsOnlyBlack(whiteAt: nil, side: 64))
        // The background around it is not black, and does not count.
        #expect(try findsOnlyBlack(whiteAt: nil, side: 64, padding: 0.1))
        // One of the pixels that are looked at.
        #expect(try !findsOnlyBlack(whiteAt: (8, 16), side: 64))
    }

    @Test func aCheckIsUsedAgainOnceCleared() throws {
        let check = try EmptyPixelCheck(device: renderDevice)
        #expect(!check.foundEmptyPixels)
        check.result.contents().storeBytes(of: 1, as: UInt32.self)
        #expect(check.foundEmptyPixels)
        check.clear()
        #expect(!check.foundEmptyPixels)
    }
}

import ClipCutCore
import CoreVideo
import Metal
import Testing

@testable import ClipCutRender

extension GPUTests.CompositorTests {
    /// A buffer like the ones a video decoder gives, filled with BGRA rows, top row first.
    func makeBuffer(width: Int, height: Int, pixels: [UInt8]) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            pixels.withUnsafeBytes { bytes in
                (base + y * CVPixelBufferGetBytesPerRow(buffer))
                    .copyMemory(from: bytes.baseAddress! + y * width * 4, byteCount: width * 4)
            }
        }
        return buffer
    }

    /// Ramps of each channel, with darker and lighter blocks of eight pixels over them.
    func makeRamps(size: Int) -> [UInt8] {
        var pixels: [UInt8] = []
        for y in 0..<size {
            for x in 0..<size {
                let shade = (x / 8 + y / 8) % 2 == 0 ? 0 : 24
                pixels += [
                    UInt8(x * 200 / size + shade), UInt8(y * 200 / size + shade),
                    UInt8((x + y) * 100 / size + shade), 255,
                ]
            }
        }
        return pixels
    }

    /// Drawn at the recording's size, smaller by a whole and a broken ratio, and larger.
    @Test(arguments: [240, 120, 60, 100, 171, 331])
    func aDecodedFrameLooksTheSameAsOneReadAsLight(target: Int) throws {
        let size = 240
        let pixels = makeRamps(size: size)
        let light = try makeFrame(width: size, height: size, pixels: pixels, format: .bgra8Unorm_srgb)
        let buffer = try makeBuffer(width: size, height: size, pixels: pixels)
        let decoded = try FrameTextures(device: renderDevice.device).texture(for: buffer)
        #expect(decoded.texture.pixelFormat == .bgra8Unorm)
        #expect(decoded.texture.iosurface === CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue())

        let project = makeProject(
            recordingWidth: size, recordingHeight: size, style: Style(padding: 0, cornerRadius: 0, shadow: 0))
        let expected = try render(project, frame: light, width: target, height: target)
        let image = try withExtendedLifetime(decoded) {
            try render(project, frame: decoded.texture, width: target, height: target)
        }
        let worst = zip(image.pixels, expected.pixels).map { abs(Int($0) - Int($1)) }.max() ?? 255
        #expect(worst <= 1, "\(worst) levels apart at \(target)")
    }

    /// A decoder hands out the same few buffers in turn. The first texture of each is kept
    /// through all of them, or let go before the next frame, as the preview and Save MP4 do.
    @Test(arguments: [true, false])
    func framesInTurnMakeNoNewTextures(keepsTheFirst: Bool) throws {
        let device = renderDevice.device
        let textures = try FrameTextures(device: device)
        let buffers = try (0..<3).map { _ in
            try makeBuffer(width: 16, height: 16, pixels: [UInt8](repeating: 128, count: 16 * 16 * 4))
        }
        var held: [FrameTextures.Texture] = []
        let first = try DeviceAllocationCounter.counting(on: device) {
            for buffer in buffers {
                let made = try textures.texture(for: buffer)
                if keepsTheFirst { held.append(made) }
            }
        }
        let later = try DeviceAllocationCounter.counting(on: device) {
            for index in 0..<300 { _ = try textures.texture(for: buffers[index % 3]) }
        }
        #expect(first == 3)
        // On Apple silicon three more were made while the first ones were kept, and then no
        // others. The cache also lets go of what nobody has held for a second, which a busy Mac
        // can take between two frames. One for each frame would be 300.
        #expect(later <= 2 * buffers.count)
        withExtendedLifetime(held) {}
    }

    @Test func aFrameThatIsNotBGRAIsRefused() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &made)
        let buffer = try #require(made)
        let textures = try FrameTextures(device: renderDevice.device)
        let error = #expect(throws: RenderError.self) { _ = try textures.texture(for: buffer) }
        guard case .invalidFrame? = error else {
            Issue.record("expected invalidFrame, got \(String(describing: error))")
            return
        }
    }
}

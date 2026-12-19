import Testing

@testable import ClipCutRender

/// Suites that use the GPU run one test at a time, so a test can measure the
/// device's memory without other tests allocating at the same moment.
@Suite(.serialized) struct GPUTests {}

extension GPUTests {
    @Suite struct RenderProbeTests {
        let width = 64
        let height = 64

        func pixel(_ pixels: [UInt8], x: Int, y: Int) -> [Int] {
            let offset = (y * width + x) * 4
            return pixels[offset..<offset + 4].map(Int.init)
        }

        func expectClose(_ actual: [Int], _ expected: [Int], tolerance: Int = 2) {
            #expect(
                zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance }, "got \(actual), expected \(expected)")
        }

        @Test func rendersAKnownGradient() throws {
            let device = try RenderDevice()
            print("Metal device: \(device.name)")
            let pixels = try RenderProbe.renderGradient(on: device, width: width, height: height)
            #expect(pixels.count == width * height * 4)

            // Pixel centres sit half a pixel in from each edge: 0.5 / 64 of 255 is about 2.
            expectClose(pixel(pixels, x: 0, y: 0), [2, 253, 64, 255])
            expectClose(pixel(pixels, x: width - 1, y: 0), [253, 253, 64, 255])
            expectClose(pixel(pixels, x: 0, y: height - 1), [2, 2, 64, 255])
            expectClose(pixel(pixels, x: width - 1, y: height - 1), [253, 2, 64, 255])
        }

        @Test func renderingIsDeterministic() throws {
            let device = try RenderDevice()
            let first = try RenderProbe.renderGradient(on: device, width: width, height: height)
            let second = try RenderProbe.renderGradient(on: device, width: width, height: height)
            #expect(first == second)
        }
    }
}

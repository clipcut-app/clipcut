import ClipCutCore
import CoreVideo
import Metal
import Testing

@testable import ClipCutRender

extension GPUTests.CompositorTests {
    /// Trial only: GPU time for a 3840 x 2160 frame drawn at 1600 x 900.
    @Test func trialTimeOfAFrame() throws {
        let (width, height) = (3840, 2160)
        let pixels = [UInt8](repeating: 128, count: width * height * 4)
        let buffer = try makeBuffer(width: width, height: height, pixels: pixels)
        let decoded = try FrameTextures(device: renderDevice.device).texture(for: buffer)
        let plain = try makeFrame(width: width, height: height, pixels: pixels, format: .bgra8Unorm)
        let plan = CompositionPlan(project: makeProject(recordingWidth: width, recordingHeight: height, style: Style()))
        let target = try compositor.makeTarget(width: 1600, height: 900)
        for (name, frame) in [("plain", plain), ("sRGB", decoded.texture), ("plain", plain), ("sRGB", decoded.texture)] {
            var times: [Double] = []
            for _ in 0..<60 {
                let commands = try #require(renderDevice.queue.makeCommandBuffer())
                try compositor.encode(plan, frame: frame, at: .zero, into: target, on: commands)
                commands.commit()
                commands.waitUntilCompleted()
                times.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
            }
            times.sort()
            print("QA time \(renderDevice.name) \(name): median \(times[30]) ms, fastest \(times[0]) ms")
        }
        withExtendedLifetime(decoded) {}
    }
}

import ClipCutCore
import Foundation
import Metal
import Testing

@testable import ClipCutRender

/// Not for main. The GPU's time for one frame, with main's shader and with this one.
extension GPUTests.CompositorTests {
    @Test func shrinkCost() throws {
        let device = renderDevice.device
        let library = try device.makeLibrary(source: Compositor.oldShaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "compositor_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "compositor_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let old = try Compositor(device: renderDevice, pixelFormat: .bgra8Unorm)
        old.pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let new = try Compositor(device: renderDevice, pixelFormat: .bgra8Unorm)
        let newOnSRGB = try Compositor(device: renderDevice, pixelFormat: .bgra8Unorm_srgb)
        print("PROBE GPU \(device.name)")

        let sizes = [(3840, 2160, 3840, 2160), (3840, 2160, 1920, 1080), (2560, 1440, 1920, 1080), (1920, 1080, 1920, 1080)]
        for (width, height, toWidth, toHeight) in sizes {
            var pixels = [UInt8](repeating: 255, count: width * height * 4)
            pixels.withUnsafeMutableBytes { bytes in
                let words = bytes.bindMemory(to: UInt32.self)
                for index in 0..<words.count { words[index] = 0xFF00_0000 | UInt32(truncatingIfNeeded: index &* 2_654_435) & 0xFF_FFFF }
            }
            let light = try makeFrame(width: width, height: height, pixels: pixels, format: .bgra8Unorm_srgb)
            let stored = try makeFrame(width: width, height: height, pixels: pixels, format: .bgra8Unorm)
            let runs: [(name: String, drawer: Compositor, frame: any MTLTexture, target: any MTLTexture)] = [
                ("before", old, light, try old.makeTarget(width: toWidth, height: toHeight)),
                ("now", new, stored, try new.makeTarget(width: toWidth, height: toHeight)),
                ("now, srgb target", newOnSRGB, stored, try newOnSRGB.makeTarget(width: toWidth, height: toHeight)),
            ]
            for (look, style) in [("whole", Style(padding: 0, cornerRadius: 0, shadow: 0)), ("default", Style())] {
                let plan = CompositionPlan(
                    project: makeProject(recordingWidth: width, recordingHeight: height, style: style))
                var times = [[Double]](repeating: [], count: runs.count)
                for turn in 0..<130 {
                    for step in runs.indices {
                        // In turn, and starting with another one each time.
                        let index = (turn + step) % runs.count
                        let commands = try #require(renderDevice.queue.makeCommandBuffer())
                        try runs[index].drawer.encode(
                            plan, frame: runs[index].frame, at: .zero, into: runs[index].target, on: commands)
                        commands.commit()
                        commands.waitUntilCompleted()
                        if turn >= 10 { times[index].append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
                    }
                }
                for index in runs.indices {
                    let sorted = times[index].sorted()
                    let (low, middle, high) = (sorted[sorted.count / 4], sorted[sorted.count / 2], sorted[sorted.count * 3 / 4])
                    print(
                        "PROBE \(width)x\(height) to \(toWidth)x\(toHeight), \(look), \(runs[index].name):",
                        String(format: "median %.3f ms, quarters %.3f to %.3f", middle, low, high))
                }
            }
        }
    }
}

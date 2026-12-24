import ClipCutCore
import Metal
import Testing

@testable import ClipCutRender

/// Temporary, never merged.
extension GPUTests.CompositorTests {
    @Test func shaderCost() throws {
        let (width, height) = (3840, 2160)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in 0..<width * height { pixels[index * 4] = UInt8(truncatingIfNeeded: index) }
        for (name, style) in [("default", Style()), ("bare", Style(padding: 0, cornerRadius: 0, shadow: 0))] {
            var compositors: [Compositor] = []
            for variant in 0..<3 {
                CompositorPipelines.variant = variant
                compositors.append(try Compositor(device: renderDevice, pixelFormat: .bgra8Unorm))
            }
            CompositorPipelines.variant = 0
            let frame = try makeFrame(width: width, height: height, pixels: pixels, format: .bgra8Unorm)
            let target = try compositors[0].makeTarget(width: width, height: height)
            let check = try EmptyPixelCheck(device: renderDevice)
            let project = makeProject(recordingWidth: width, recordingHeight: height, style: style)
            var times: [[Double]] = [[], [], []]
            for _ in 0..<130 {
                for variant in 0..<3 {
                    check.clear()
                    let commands = try #require(renderDevice.queue.makeCommandBuffer())
                    try compositors[variant].encode(
                        CompositionPlan(project: project), frame: frame, at: .zero, into: target, on: commands,
                        check: check)
                    commands.commit()
                    commands.waitUntilCompleted()
                    times[variant].append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
                    #expect(check.foundOnlyBlack == (variant == 2))
                }
            }
            for (variant, label) in ["reads first", "always writes", "as on main"].enumerated() {
                let sorted = times[variant].dropFirst(10).sorted()
                print("PROBE GPU \(renderDevice.device.name) 3840x2160 \(name), \(label): median \(sorted[60]) p90 \(sorted[108]) ms of 120")
            }
        }
    }
}

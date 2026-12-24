import CoreVideo
import Foundation
import Metal
import Testing

@testable import ClipCutRender

/// Temporary, never merged.
extension GPUTests.CompositorTests {
    @Test(arguments: ["all held", "last held", "none held", "held, 1.2 s pause"])
    func textureCount(pattern: String) throws {
        let device = renderDevice.device
        let textures = try FrameTextures(device: device)
        let buffers = try (0..<3).map { _ in
            try makeBuffer(width: 16, height: 16, pixels: [UInt8](repeating: 128, count: 16 * 16 * 4))
        }
        var held: [FrameTextures.Texture] = []
        var last: FrameTextures.Texture?
        var perRound: [Int] = []
        var distinct = Set<ObjectIdentifier>()
        var kept: [any MTLTexture] = []
        for round in 0..<40 {
            if pattern == "held, 1.2 s pause", round == 10 { Thread.sleep(forTimeInterval: 1.2) }
            perRound.append(
                try DeviceAllocationCounter.counting(on: device) {
                    for buffer in buffers {
                        try autoreleasepool {
                            let made = try textures.texture(for: buffer)
                            if distinct.insert(ObjectIdentifier(made.texture)).inserted, pattern == "all held" {
                                kept.append(made.texture)
                            }
                            if pattern.contains("held,") || pattern == "all held", round == 0 { held.append(made) }
                            if pattern == "last held" { last = made }
                        }
                    }
                })
        }
        withExtendedLifetime((held, last, kept)) {}
        print("PROBE textures \(device.name), \(pattern): made in each round \(perRound), different \(distinct.count)")
    }
}

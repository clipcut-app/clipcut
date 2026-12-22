import ClipCutCapture
import ClipCutCore
import Foundation
import Metal
import Testing

@testable import ClipCutExport
@testable import ClipCutRender

/// TEMPORARY: how often a decoded frame reaches the GPU empty, and what brings it back.
extension ExporterTests {
    @Test func trialEmptyReads() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            recording.project.style = bare
            let project = recording.project
            let movie = try await RecordingMovie.open(project, in: recording.package)
            try await onItsOwnThread {
                let device = try RenderDevice()
                let compositor = try Compositor(device: device)
                let check = try EmptyPixelCheck(device: device)
                let target = try compositor.makeTarget(width: 320, height: 180)
                let plan = CompositionPlan(project: project)
                func isEmpty(_ texture: any MTLTexture, at time: MediaTime) throws -> Bool {
                    check.clear()
                    let commands = device.queue.makeCommandBuffer()!
                    try compositor.encode(plan, frame: texture, at: time, into: target, on: commands, check: check)
                    commands.commit()
                    commands.waitUntilCompleted()
                    return check.foundEmptyPixels
                }
                let began = ContinuousClock.now
                var (rounds, frames, empties) = (0, 0, 0)
                while ContinuousClock.now - began < .seconds(40) {
                    rounds += 1
                    let reader = try FrameReader(
                        movie: movie, keptSegments: project.timeline.keptSegments, device: device.device)
                    for index in 0..<45 {
                        try autoreleasepool {
                            let time = MediaTime(nanoseconds: Int64(index) * 1_000_000_000 / 30)
                            let frame = try reader.frame(at: time)
                            frames += 1
                            guard try isEmpty(frame.texture, at: time) else { return }
                            empties += 1
                            let same = try isEmpty(frame.texture, at: time)
                            let memory = frame.isEmptyInMemory
                            let sameLater = try isEmpty(frame.texture, at: time)
                            let again = try reader.frameDecodedAgain(at: time)
                            print(
                                "TRIAL round \(rounds) frame \(index) empty; same texture again \(same), memory",
                                "\(memory), same texture after reading the memory \(sameLater), decoded again",
                                "\(try isEmpty(again.texture, at: time))")
                        }
                    }
                }
                print("TRIAL \(empties) of \(frames) frames empty in \(rounds) rounds on \(device.name)")
            }
        }
    }

    @Test func trialCost() throws {
        let device = try RenderDevice()
        let plain = Compositor.shaderSource.replacingOccurrences(of: "if (s.a < 0.99) {", with: "if (false) {")
        let compositors = [
            ("without", try Compositor(device: device, source: plain)), ("with", try Compositor(device: device)),
        ]
        let check = try EmptyPixelCheck(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 3840, height: 2160, mipmapped: false)
        descriptor.usage = .shaderRead
        let frame = try #require(device.device.makeTexture(descriptor: descriptor))
        frame.replace(
            region: MTLRegionMake2D(0, 0, 3840, 2160), mipmapLevel: 0,
            withBytes: [UInt8](repeating: 255, count: 3840 * 2160 * 4), bytesPerRow: 3840 * 4)
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 3840, pixelHeight: 2160),
            duration: .milliseconds(1000))
        let plan = CompositionPlan(project: project)
        let target = try compositors[0].1.makeTarget(width: 3840, height: 2160)
        var times: [String: [Double]] = [:]
        for _ in 0..<60 {
            for (name, compositor) in compositors {
                check.clear()
                let commands = try #require(device.queue.makeCommandBuffer())
                try compositor.encode(plan, frame: frame, at: .zero, into: target, on: commands, check: check)
                commands.commit()
                commands.waitUntilCompleted()
                times[name, default: []].append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
            }
        }
        #expect(!check.foundEmptyPixels)
        for (name, all) in times.mapValues({ $0.sorted() }) {
            print("TRIAL cost \(name) the check, 3840x2160: fastest \(all[0]) ms, median \(all[30]) ms of the GPU")
        }
    }

    /// Pictures put on the GPU the way the cursor's was, and the way it is now.
    @Test func trialPictures() throws {
        let device = try RenderDevice()
        let (width, height) = (280, 400)
        let pixels = [UInt8](repeating: 255, count: width * height * 4)
        var (before, now, sends) = (0, 0, 0)
        let began = ContinuousClock.now
        var rounds = 0
        while rounds < 400, ContinuousClock.now - began < .seconds(30) {
            rounds += 1
            try autoreleasepool {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: true)
                descriptor.usage = [.shaderRead, .renderTarget]
                let texture = device.device.makeTexture(descriptor: descriptor)!
                let commands = device.queue.makeCommandBuffer()!
                let blit = commands.makeBlitCommandEncoder()!
                let arrived = device.device.makeBuffer(length: pixels.count, options: .storageModeShared)!
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels,
                    bytesPerRow: width * 4)
                blit.generateMipmaps(for: texture)
                blit.copy(
                    from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(0, 0, 0),
                    sourceSize: MTLSizeMake(width, height, 1), to: arrived, destinationOffset: 0,
                    destinationBytesPerRow: width * 4, destinationBytesPerImage: pixels.count)
                blit.endEncoding()
                commands.commit()
                commands.waitUntilCompleted()
                if memcmp(pixels, arrived.contents(), pixels.count) != 0 { before += 1 }
                let metrics = CursorMetrics(width: 28, height: 40, hotSpotX: 0, hotSpotY: 0)
                do {
                    _ = try CursorPicture(
                        pixels: pixels, width: width, height: height, metrics: metrics, device: device,
                        sending: { _, _ in sends += 1 })
                } catch {
                    now += 1
                }
            }
        }
        print("TRIAL pictures: \(before) of \(rounds) empty the old way; now \(sends) sends, \(now) lost")
    }
}

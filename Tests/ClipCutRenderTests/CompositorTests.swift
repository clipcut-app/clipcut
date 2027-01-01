import ClipCutCore
import CoreVideo
import Metal
import Testing

@testable import ClipCutRender

/// Draws real frames on the GPU and checks pixels at known places.
/// All colours are compared as stored sRGB bytes.
extension GPUTests {
    @Suite struct CompositorTests {
        let renderDevice: RenderDevice
        let compositor: Compositor
        let teal = RGBAColor(red: 0x1E, green: 0x6B, blue: 0x5C)
        let amber = RGBAColor(red: 0xF2, green: 0xC1, blue: 0x4E)
        let second = MediaTime(nanoseconds: 1_000_000_000)

        init() throws {
            renderDevice = try RenderDevice()
            compositor = try Compositor(device: renderDevice, pixelFormat: .rgba8Unorm)
        }

        // MARK: Helpers

        /// A frame texture from RGBA rows, top row first.
        /// Four bytes per pixel; the format says how they are read.
        func makeFrame(
            width: Int, height: Int, pixels: [UInt8], format: MTLPixelFormat = .rgba8Unorm
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead]
            let texture = try #require(renderDevice.device.makeTexture(descriptor: descriptor))
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
            return texture
        }

        func makeFrame(filledWith color: RGBAColor, width: Int = 16, height: Int = 9) throws -> any MTLTexture {
            let pixel = [color.red, color.green, color.blue, color.alpha]
            return try makeFrame(
                width: width, height: height, pixels: Array([[UInt8]](repeating: pixel, count: width * height).joined())
            )
        }

        /// Renders one frame and returns its RGBA bytes, top row first.
        func render(
            _ project: Project, frame: any MTLTexture, width: Int, height: Int, at time: MediaTime = .zero
        ) throws -> Image {
            let target = try compositor.makeTarget(width: width, height: height)
            return try render(CompositionPlan(project: project), frame: frame, into: target, at: time)
        }

        func render(
            _ plan: CompositionPlan, frame: any MTLTexture, cursor: CursorPicture? = nil, into target: any MTLTexture,
            at time: MediaTime = .zero, with drawer: Compositor? = nil
        ) throws -> Image {
            let bytesPerRow = target.width * 4
            let readback = try #require(
                renderDevice.device.makeBuffer(length: bytesPerRow * target.height, options: .storageModeShared))
            let commands = try #require(renderDevice.queue.makeCommandBuffer())
            try (drawer ?? compositor).encode(plan, frame: frame, cursor: cursor, at: time, into: target, on: commands)
            let blit = try #require(commands.makeBlitCommandEncoder())
            blit.copy(
                from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
                to: readback, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                destinationBytesPerImage: bytesPerRow * target.height)
            blit.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.error == nil)
            let bytes = readback.contents().bindMemory(to: UInt8.self, capacity: bytesPerRow * target.height)
            return Image(
                width: target.width,
                pixels: Array(UnsafeBufferPointer(start: bytes, count: bytesPerRow * target.height)))
        }

        struct Image: Equatable {
            let width: Int
            let pixels: [UInt8]

            subscript(x: Int, y: Int) -> [Int] {
                let offset = (y * width + x) * 4
                return pixels[offset..<offset + 4].map(Int.init)
            }
        }

        func bytes(_ color: RGBAColor) -> [Int] {
            [Int(color.red), Int(color.green), Int(color.blue), Int(color.alpha)]
        }

        func isClose(_ actual: [Int], _ expected: [Int], tolerance: Int = 1) -> Bool {
            zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance }
        }

        /// Sum of the colour channels, for "darker than" comparisons.
        func brightness(_ pixel: [Int]) -> Int { pixel[0] + pixel[1] + pixel[2] }

        // MARK: Tests

        @Test func backgroundAndRecordingKeepTheirColours() throws {
            let style = Style(background: .solid(teal), padding: 0.2, cornerRadius: 0, shadow: 0)
            let image = try render(
                makeProject(style: style), frame: makeFrame(filledWith: amber), width: 160, height: 90)
            #expect(isClose(image[1, 1], bytes(teal)), "background \(image[1, 1])")
            #expect(isClose(image[158, 88], bytes(teal)), "background \(image[158, 88])")
            #expect(isClose(image[80, 45], bytes(amber)), "recording \(image[80, 45])")
        }

        @Test func recordingIsNotFlippedOrMirrored() throws {
            // Red, green on the top row; blue, white below.
            let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
            let frame = try makeFrame(width: 2, height: 2, pixels: pixels)
            let style = Style(padding: 0, cornerRadius: 0, shadow: 0)
            let image = try render(
                makeProject(recordingWidth: 2, recordingHeight: 2, style: style), frame: frame, width: 100, height: 100)
            #expect(image[10, 10] == [255, 0, 0, 255])
            #expect(image[89, 10] == [0, 255, 0, 255])
            #expect(image[10, 89] == [0, 0, 255, 255])
            #expect(image[89, 89] == [255, 255, 255, 255])
        }

        @Test func roundedCornersShowTheBackground() throws {
            let frame = try makeFrame(filledWith: amber)
            func corner(radius: Double) throws -> [Int] {
                let style = Style(background: .solid(teal), padding: 0.1, cornerRadius: radius, shadow: 0)
                let project = makeProject(style: style)
                let rect = CompositionPlan(project: project).layout(width: 320, height: 180).recordingRect
                let image = try render(project, frame: frame, width: 320, height: 180)
                return image[rect.x + 1, rect.y + 1]
            }
            let square = try corner(radius: 0)
            let rounded = try corner(radius: Style.cornerRadiusRange.upperBound)
            #expect(isClose(square, bytes(amber)), "square corner \(square)")
            #expect(isClose(rounded, bytes(teal)), "rounded corner \(rounded)")
        }

        @Test func shadowDarkensTheBackgroundBelowTheRecording() throws {
            let frame = try makeFrame(filledWith: amber)
            func belowRecording(shadow: Double) throws -> [Int] {
                let style = Style(background: .solid(teal), padding: 0.2, cornerRadius: 0.05, shadow: shadow)
                let project = makeProject(style: style)
                let rect = CompositionPlan(project: project).layout(width: 320, height: 180).recordingRect
                let image = try render(project, frame: frame, width: 320, height: 180)
                return image[rect.x + rect.width / 2, rect.y + rect.height + 2]
            }
            let none = try belowRecording(shadow: 0)
            let full = try belowRecording(shadow: 1)
            #expect(isClose(none, bytes(teal)))
            #expect(brightness(full) < brightness(none) - 20, "\(full) should be darker than \(none)")
        }

        @Test func defaultShadowMatchesTheDesign() throws {
            // Over white, how much darker the frame gets below the middle of the recording's
            // bottom edge, at 0, 10, 20 and 30 px, for the default shadow in an 800 x 450 frame.
            // The default padding has no room for all of it.
            let expected = [0.38, 0.32, 0.25, 0.18]
            let white = RGBAColor(red: 255, green: 255, blue: 255)
            let project = makeProject(style: Style(background: .solid(white), padding: 56 / Style.referenceSize))
            let plan = CompositionPlan(project: project)
            let rect = plan.layout(width: 800, height: 450).recordingRect
            let linear = try Compositor(device: renderDevice, pixelFormat: .rgba8Unorm_srgb)
            let image = try render(
                plan, frame: makeFrame(filledWith: amber), into: linear.makeTarget(width: 800, height: 450),
                with: linear)
            for (index, distance) in [0, 10, 20, 30].enumerated() {
                let pixel = image[rect.x + rect.width / 2, rect.y + rect.height + distance]
                let darkness = 1 - Oklab.linear(UInt8(pixel[1]))
                #expect(abs(darkness - expected[index]) < 0.02, "\(distance) px below: \(darkness)")
            }
        }

        @Test(arguments: [0.0, 90.0])
        func gradientRunsFromStartToEnd(angle: Double) throws {
            let style = Style(
                background: .linearGradient(from: teal, to: amber, angle: angle),
                padding: Style.paddingRange.upperBound, cornerRadius: 0, shadow: 0)
            let size = 256
            let image = try render(
                makeProject(recordingWidth: 4, recordingHeight: 4, style: style), frame: makeFrame(filledWith: teal),
                width: size, height: size)
            let (startX, startY, endX, endY) = angle == 0 ? (0, 128, size - 1, 128) : (128, 0, 128, size - 1)
            // Pixel centres sit half a pixel in from the gradient's ends.
            #expect(isClose(image[startX, startY], bytes(teal), tolerance: 2), "start \(image[startX, startY])")
            #expect(isClose(image[endX, endY], bytes(amber), tolerance: 2), "end \(image[endX, endY])")
        }

        @Test func sameInputsGiveIdenticalPixels() throws {
            let style = Style(
                background: .linearGradient(from: teal, to: amber, angle: 135), padding: 0.1,
                cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0.8)
            let project = makeProject(style: style)
            let frame = try makeFrame(filledWith: RGBAColor(red: 0x40, green: 0x80, blue: 0xC0))
            let first = try render(project, frame: frame, width: 192, height: 108)
            let second = try render(project, frame: frame, width: 192, height: 108)
            #expect(first == second)
        }

        @Test func lookIsTheSameAtEveryOutputSize() throws {
            let style = Style(
                background: .linearGradient(from: teal, to: amber, angle: 30), padding: 0.15,
                cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 0.8)
            let project = makeProject(style: style)
            let frame = try makeFrame(filledWith: RGBAColor(red: 0x40, green: 0x80, blue: 0xC0))
            let small = try render(project, frame: frame, width: 320, height: 180)
            let large = try render(project, frame: frame, width: 640, height: 360)
            // Sample at pixel centres that line up: small pixel (x, y) covers large pixels 2x...2x+1.
            var worst = 0
            for y in stride(from: 2, to: 178, by: 8) {
                for x in stride(from: 2, to: 318, by: 8) {
                    let a = small[x, y]
                    let b = zip(large[2 * x, 2 * y], large[2 * x + 1, 2 * y + 1]).map { ($0 + $1) / 2 }
                    worst = max(worst, zip(a, b).map { abs($0 - $1) }.max() ?? 0)
                }
            }
            // The samples avoid the recording's edges, where anti-aliasing differs by size.
            #expect(worst <= 8, "largest difference \(worst)")
        }

        /// A black and white checkerboard of single texels, shrunk 2:1 or 4:1, averages to
        /// half the stored value: 128, not half the light, which is stored as 188. The same in
        /// every frame format.
        @Test(arguments: [MTLPixelFormat.rgba8Unorm, .rgba8Unorm_srgb, .bgr10a2Unorm], [2, 4])
        func shrinkingAveragesTheStoredValues(format: MTLPixelFormat, ratio: Int) throws {
            let size = 64
            var pixels: [UInt8] = []
            for y in 0..<size {
                for x in 0..<size {
                    // White and opaque black in all three formats. Packed 10-bit pixels are
                    // little-endian with alpha in the top two bits, and every colour channel
                    // is all ones or all zeros, so channel order does not matter.
                    let isWhite = (x + y) % 2 == 0
                    let alpha: UInt8 = format == .bgr10a2Unorm ? 0xC0 : 0xFF
                    pixels += isWhite ? [0xFF, 0xFF, 0xFF, 0xFF] : [0, 0, 0, alpha]
                }
            }
            let frame = try makeFrame(width: size, height: size, pixels: pixels, format: format)
            let style = Style(padding: 0, cornerRadius: 0, shadow: 0)
            let project = makeProject(recordingWidth: size, recordingHeight: size, style: style)
            let image = try render(project, frame: frame, width: size / ratio, height: size / ratio)
            for (x, y) in [(3, 3), (8, 8), (11, 5)] {
                #expect(
                    isClose(image[x, y], [128, 128, 128, 255]),
                    "\(format.rawValue) at \(ratio):1, \(x), \(y): \(image[x, y])")
            }
        }

        /// A stored channel as light, 0 to 1.
        func light(_ stored: Int) -> Double {
            let c = Double(stored) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }

        /// A checkerboard of single texels, drawn a hair larger and a hair smaller than 1:1.
        /// Both have the middle of a texel in the middle pixel, and next to it the taps move by
        /// a hundredth of a texel, so the pictures have to be nearly the same.
        @Test(arguments: [MTLPixelFormat.rgba8Unorm, .rgba8Unorm_srgb])
        func sharpnessDoesNotStepAtOneTexelPerPixel(format: MTLPixelFormat) throws {
            let size = 401
            var pixels: [UInt8] = []
            for y in 0..<size {
                for x in 0..<size {
                    let value: UInt8 = (x + y) % 2 == 0 ? 0xFF : 0
                    pixels += [value, value, value, 0xFF]
                }
            }
            let frame = try makeFrame(width: size, height: size, pixels: pixels, format: format)
            let project = makeProject(
                recordingWidth: size, recordingHeight: size, style: Style(padding: 0, cornerRadius: 0, shadow: 0))
            let larger = try render(project, frame: frame, width: size + 2, height: size + 2)
            let smaller = try render(project, frame: frame, width: size - 2, height: size - 2)
            for y in -2...2 {
                for x in -2...2 {
                    let before = light(larger[(size + 2) / 2 + x, (size + 2) / 2 + y][0])
                    let after = light(smaller[(size - 2) / 2 + x, (size - 2) / 2 + y][0])
                    #expect(abs(before - after) < 0.04, "\(format.rawValue) at \(x), \(y): \(before), \(after)")
                }
            }
        }

        /// White lines one texel wide, shrunk 9:7, fall differently on the pixels. Each
        /// adds up to nearly the same stored value all the same, or thin lines would flicker as a
        /// zoom moves them. One tap a pixel lets some have a quarter more.
        @Test func thinLinesKeepTheirWeightWhenShrunkALittle() throws {
            let (width, height, gap) = (360, 90, 17)
            var pixels: [UInt8] = []
            for _ in 0..<height {
                for x in 0..<width {
                    let value: UInt8 = x % gap == 8 ? 0xFF : 0
                    pixels += [value, value, value, 0xFF]
                }
            }
            let frame = try makeFrame(width: width, height: height, pixels: pixels)
            let project = makeProject(
                recordingWidth: width, recordingHeight: height, style: Style(padding: 0, cornerRadius: 0, shadow: 0))
            let image = try render(project, frame: frame, width: 280, height: 70)
            for line in 0..<(width / gap) {
                let middle = Int((Double(line * gap) + 8.5) * 7 / 9)
                let total = (middle - 3...middle + 3).map { Double(image[$0, 35][0]) / 255 }.reduce(0, +) * 9 / 7
                #expect(abs(total - 1) < 0.12, "line \(line): \(total)")
            }
        }

        @Test func encodingFramesAllocatesNothing() throws {
            let project = makeProject(style: Style(padding: 0.1, cornerRadius: 0.05, shadow: 0.5))
            let plan = CompositionPlan(project: project)
            let frame = try makeFrame(filledWith: amber, width: 64, height: 36)
            let target = try compositor.makeTarget(width: 128, height: 72)
            let device = renderDevice.device

            // Counts only what `encode` asks the device for, so other suites allocating on
            // the same GPU at the same time cannot affect it. Unlike a check of the device's
            // total, it also catches a resource made and released within one frame.
            var made = 0
            for index in 0..<60 {
                let commands = try #require(renderDevice.queue.makeCommandBuffer())
                let time = MediaTime(nanoseconds: Int64(index) * 16_666_667)
                made += try DeviceAllocationCounter.counting(on: device) {
                    try compositor.encode(plan, frame: frame, at: time, into: target, on: commands)
                }
                commands.commit()
                commands.waitUntilCompleted()
                #expect(commands.error == nil)
            }
            #expect(made == 0, "encoding 60 frames made \(made) GPU resources")
        }

        @Test func theShaderIsCompiledOnceForEachFormat() throws {
            let device = renderDevice.device
            let pipelines = CompositorPipelines()
            func compiled(_ format: MTLPixelFormat) throws -> Int {
                try DeviceAllocationCounter.compiling(on: device) {
                    _ = try pipelines.pipeline(for: format, on: device)
                }
            }
            // A library and a pipeline.
            #expect(try compiled(.bgra8Unorm) == 2)
            #expect(try compiled(.bgra8Unorm) == 0)
            #expect(try compiled(.rgba16Float) == 2)
            #expect(try compiled(.bgra8Unorm) == 0)
        }

        @Test func aSecondCompositorCompilesNothing() throws {
            try Compositor.prepare(for: renderDevice, pixelFormat: .bgra8Unorm)
            // Preview and export each make their own device value, for the same GPU.
            let other = try RenderDevice()
            let compiled = try DeviceAllocationCounter.compiling(on: other.device) {
                _ = try Compositor(device: other, pixelFormat: .bgra8Unorm)
            }
            #expect(compiled == 0)
        }

        @Test func allocationCounterSeesEveryKindOfResource() throws {
            let device = renderDevice.device
            let buffer = try makeBuffer(width: 8, height: 8, pixels: [UInt8](repeating: 0, count: 8 * 8 * 4))
            let surface = try #require(CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue())
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
            let heap = MTLHeapDescriptor()
            heap.size = 65_536
            heap.storageMode = .private
            // One of each kind.
            let calls = try DeviceAllocationCounter.calls(on: device) {
                _ = try #require(device.makeTexture(descriptor: descriptor))
                _ = try #require(device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0))
                _ = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
                _ = try #require(device.makeBuffer(bytes: [UInt8](repeating: 0, count: 16), length: 16, options: []))
                // Asked for only: a virtual Mac has no heap to give.
                _ = device.makeHeap(descriptor: heap)
                _ = try #require(device.makeSamplerState(descriptor: MTLSamplerDescriptor()))
                _ = try CompositorPipelines().pipeline(for: .bgra8Unorm, on: device)
            }
            for method in DeviceAllocationCounter.methods {
                #expect(calls[method, default: 0] >= 1, "\(method) was not counted")
            }
        }

        /// Calls from another scope, like those of other tests, are not counted.
        @Test func allocationCounterKeepsScopesApart() {
            let device = renderDevice.device
            var inner = 0
            let outer = DeviceAllocationCounter.counting(on: device) {
                _ = device.makeBuffer(length: 256, options: .storageModeShared)
                inner = DeviceAllocationCounter.counting(on: device) {
                    for _ in 0..<2 { _ = device.makeBuffer(length: 256, options: .storageModeShared) }
                }
            }
            #expect(inner == 2)
            #expect(outer == 1)
        }

        @Test func refusesTimesOutsideTheEditedVideo() throws {
            let project = makeProject(duration: second)
            let plan = CompositionPlan(project: project)
            let frame = try makeFrame(filledWith: amber)
            let target = try compositor.makeTarget(width: 32, height: 18)
            let commands = try #require(renderDevice.queue.makeCommandBuffer())
            for time in [second, MediaTime(nanoseconds: -1)] {
                let error = #expect(throws: RenderError.self) {
                    try compositor.encode(plan, frame: frame, at: time, into: target, on: commands)
                }
                guard case .timeOutsideTimeline? = error else {
                    Issue.record("expected timeOutsideTimeline, got \(String(describing: error))")
                    continue
                }
            }
        }

        @Test func refusesTargetsOfAnotherFormat() throws {
            let other = try Compositor(device: renderDevice, pixelFormat: .bgra8Unorm)
            let target = try other.makeTarget(width: 32, height: 18)
            let frame = try makeFrame(filledWith: amber)
            let plan = CompositionPlan(project: makeProject())
            let commands = try #require(renderDevice.queue.makeCommandBuffer())
            let error = #expect(throws: RenderError.self) {
                try compositor.encode(plan, frame: frame, at: .zero, into: target, on: commands)
            }
            guard case .invalidTarget? = error else {
                Issue.record("expected invalidTarget, got \(String(describing: error))")
                return
            }
        }

        @Test func refusesPixelFormatsItCannotDraw() {
            let error = #expect(throws: RenderError.self) {
                _ = try Compositor(device: renderDevice, pixelFormat: .r8Unorm)
            }
            guard case .unsupportedPixelFormat? = error else {
                Issue.record("expected unsupportedPixelFormat, got \(String(describing: error))")
                return
            }
        }

        @Test func linearTargetsGetTheSameLookAfterEncoding() throws {
            let linear = try Compositor(device: renderDevice, pixelFormat: .rgba8Unorm_srgb)
            let style = Style(background: .solid(teal), padding: 0.2, cornerRadius: 0, shadow: 0)
            let plan = CompositionPlan(project: makeProject(style: style))
            let target = try linear.makeTarget(width: 64, height: 36)
            let image = try render(plan, frame: makeFrame(filledWith: amber), into: target, with: linear)
            #expect(isClose(image[0, 0], bytes(teal)), "background \(image[0, 0])")
            #expect(isClose(image[32, 18], bytes(amber)), "recording \(image[32, 18])")
        }

        /// The preview and Save MP4 leave the encoding to the GPU. The reference pictures are drawn
        /// with the shader's.
        @Test func theGPUStoresTheSameColoursAsTheShader() throws {
            let hardware = try Compositor(device: renderDevice, pixelFormat: .rgba8Unorm_srgb)
            // Dark to light, so every part of the curve is used, with a shadow and round corners.
            let black = RGBAColor(red: 0, green: 0, blue: 0)
            let style = Style(
                background: .linearGradient(from: black, to: amber, angle: 30), padding: 0.2,
                cornerRadius: Style.cornerRadiusRange.upperBound, shadow: 1)
            let plan = CompositionPlan(project: makeProject(style: style))
            let frame = try makeFrame(filledWith: teal)
            let (width, height) = (160, 90)
            let encoded = try render(plan, frame: frame, into: compositor.makeTarget(width: width, height: height))
            let stored = try render(
                plan, frame: frame, into: hardware.makeTarget(width: width, height: height), with: hardware)
            for y in 0..<height {
                for x in 0..<width where !isClose(encoded[x, y], stored[x, y], tolerance: 1) {
                    Issue.record("at \(x), \(y): \(encoded[x, y]) and \(stored[x, y])")
                    return
                }
            }
        }

        @Test func translucentBackgroundStoresTheSameBytesInEveryFormat() throws {
            let linear = try Compositor(device: renderDevice, pixelFormat: .rgba8Unorm_srgb)
            let halfRed = RGBAColor(red: 0xFF, green: 0x20, blue: 0x20, alpha: 0x80)
            let plan = CompositionPlan(project: makeProject(style: Style(background: .solid(halfRed), padding: 0.2)))
            let frame = try makeFrame(filledWith: amber)
            let encoded = try render(plan, frame: frame, into: compositor.makeTarget(width: 64, height: 36))
            let hardware = try render(plan, frame: frame, into: linear.makeTarget(width: 64, height: 36), with: linear)
            #expect(encoded[0, 0][3] == 128)
            #expect(isClose(encoded[0, 0], hardware[0, 0]), "\(encoded[0, 0]) and \(hardware[0, 0])")
        }

        @Test func refusesFramesItCannotRead() throws {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Uint, width: 4, height: 4, mipmapped: false)
            descriptor.usage = [.shaderRead]
            let frame = try #require(renderDevice.device.makeTexture(descriptor: descriptor))
            let target = try compositor.makeTarget(width: 32, height: 18)
            let plan = CompositionPlan(project: makeProject())
            let commands = try #require(renderDevice.queue.makeCommandBuffer())
            let error = #expect(throws: RenderError.self) {
                try compositor.encode(plan, frame: frame, at: .zero, into: target, on: commands)
            }
            guard case .invalidFrame? = error else {
                Issue.record("expected invalidFrame, got \(String(describing: error))")
                return
            }
        }
    }
}

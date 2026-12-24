import ClipCutCore
import Metal

/// Turns a decoded recording frame into a finished output frame: background,
/// shadow, and the recording scaled into the padded area with rounded corners.
/// A zoom shows part of the recording in that same area, which does not move.
///
/// Preview and export both draw through this type, so what you see is what you export.
/// Create one per thread that renders; it reuses its pass descriptor between frames.
/// The first one for a GPU and format compiles the shader, which later ones share; see
/// ``prepare(for:pixelFormat:)``. After `init`, encoding a frame allocates no textures or buffers.
public final class Compositor {
    public let renderDevice: RenderDevice
    /// The pixel format of every target this compositor draws into.
    public let pixelFormat: MTLPixelFormat

    private let pipeline: any MTLRenderPipelineState
    private let sampler: any MTLSamplerState
    /// Reads the cursor picture between its sizes when it is drawn smaller.
    private let cursorSampler: any MTLSamplerState
    /// Bound in place of a cursor picture when a frame has no cursor.
    private let noCursor: any MTLTexture
    /// Written to for frames that nobody checks for empty pixels.
    private let unread: EmptyPixelCheck
    private let pass = MTLRenderPassDescriptor()

    /// Formats a compositor can draw into. Plain 8-bit formats get sRGB-encoded values
    /// from the shader; the `_srgb` formats and `rgba16Float` take linear values.
    ///
    /// Either way the same colours are stored, to within one step of 255.
    public static let supportedPixelFormats: [MTLPixelFormat] = [
        .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .rgba16Float,
    ]

    /// What the preview and Save MP4 both draw into. The GPU encodes each pixel as it stores it,
    /// which takes less time than the shader does.
    public static let videoPixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    /// Compiles the shader, unless that was done before. It can take a few hundred
    /// milliseconds, so before making a compositor on the main thread, call this on another.
    public static func prepare(for renderDevice: RenderDevice, pixelFormat: MTLPixelFormat = videoPixelFormat) throws {
        _ = try sharedPipeline(for: pixelFormat, on: renderDevice.device)
    }

    private static func sharedPipeline(
        for pixelFormat: MTLPixelFormat, on device: any MTLDevice
    ) throws -> any MTLRenderPipelineState {
        guard supportedPixelFormats.contains(pixelFormat) else {
            throw RenderError.unsupportedPixelFormat(pixelFormat.rawValue)
        }
        return try CompositorPipelines.shared.pipeline(for: pixelFormat, on: device)
    }

    public init(device renderDevice: RenderDevice, pixelFormat: MTLPixelFormat = videoPixelFormat) throws {
        let device = renderDevice.device
        pipeline = try Self.sharedPipeline(for: pixelFormat, on: device)

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw RenderError.resourceAllocation("a sampler")
        }

        samplerDescriptor.mipFilter = .linear
        let blank = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        blank.usage = [.shaderRead]
        guard let cursorSampler = device.makeSamplerState(descriptor: samplerDescriptor),
            let noCursor = device.makeTexture(descriptor: blank)
        else { throw RenderError.resourceAllocation("the cursor's sampler") }
        noCursor.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4),
            bytesPerRow: 4)

        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        self.renderDevice = renderDevice
        self.pixelFormat = pixelFormat
        self.sampler = sampler
        self.cursorSampler = cursorSampler
        self.noCursor = noCursor
        unread = try EmptyPixelCheck(device: renderDevice)
    }

    /// A texture this compositor can draw into, for callers that do not bring their own.
    /// Allocates, so make targets once and reuse them.
    public func makeTarget(width: Int, height: Int) throws -> any MTLTexture {
        guard (1...16384).contains(width), (1...16384).contains(height) else {
            throw RenderError.invalidTarget("size \(width)x\(height) is outside 1 to 16384")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = renderDevice.device.makeTexture(descriptor: descriptor) else {
            throw RenderError.resourceAllocation("a \(width)x\(height) target")
        }
        return texture
    }

    /// Encodes the output frame at `time` into `target`. The output size is the target's size.
    ///
    /// - Parameters:
    ///   - plan: Built once from the project with ``CompositionPlan/init(project:)``.
    ///   - frame: The decoded recording frame for that time, in one of ``frameFormats``.
    ///     Plain unorm formats are read as sRGB; `_srgb` and float formats as linear.
    ///   - cursor: The picture to draw where the plan has the pointer at that time. With
    ///     none, or a plan made without pointer events, no cursor is drawn.
    ///   - time: Output time, from 0 up to the timeline's output duration.
    ///   - check: Told if the frame has an empty pixel where the recording is drawn.
    public func encode(
        _ plan: CompositionPlan, frame: any MTLTexture, cursor: CursorPicture? = nil, at time: MediaTime,
        into target: any MTLTexture, on commandBuffer: any MTLCommandBuffer, check: EmptyPixelCheck? = nil
    ) throws {
        guard let sourceTime = plan.map.sourceTime(atOutput: time) else {
            throw RenderError.timeOutsideTimeline(time)
        }
        let device = renderDevice.device
        guard target.pixelFormat == pixelFormat, target.usage.contains(.renderTarget),
            target.textureType == .type2D, target.sampleCount == 1, target.device === device
        else {
            throw RenderError.invalidTarget(
                "needs a single-sample 2D texture on this device, pixel format \(pixelFormat.rawValue), "
                    + "render target usage")
        }
        guard Self.frameFormats.contains(frame.pixelFormat), frame.usage.contains(.shaderRead),
            frame.textureType == .type2D, frame.sampleCount == 1, frame.device === device
        else {
            throw RenderError.invalidFrame(
                "needs a single-sample 2D colour texture on this device with shader read usage")
        }

        if let cursor, cursor.texture.device !== device {
            throw RenderError.invalidCursor("the picture was made on another device")
        }
        let cursorFrame = cursor.flatMap {
            plan.cursorFrame(atOutput: time, width: target.width, height: target.height, metrics: $0.metrics)
        }

        var uniforms = plan.uniforms(
            width: target.width, height: target.height,
            sourceWidth: frame.width, sourceHeight: frame.height,
            sourceIsEncoded: Self.isEncodedSRGB(frame.pixelFormat),
            encodeOutput: Self.isEncodedSRGB(pixelFormat),
            view: plan.camera.view(at: sourceTime), cursor: cursorFrame,
            cursorTexels: (cursor?.texture.width ?? 1, cursor?.texture.height ?? 1))

        pass.colorAttachments[0].texture = target
        defer { pass.colorAttachments[0].texture = nil }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.resourceAllocation("a render encoder")
        }
        encoder.label = "Composite frame"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CompositorUniforms>.stride, index: 0)
        encoder.setFragmentBuffer((check ?? unread).result, offset: 0, index: 1)
        encoder.setFragmentTexture(frame, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.setFragmentTexture(cursorFrame == nil ? noCursor : cursor?.texture, index: 1)
        encoder.setFragmentSamplerState(cursorSampler, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Frame formats the compositor reads. Video decoders produce 8-, 10- and 16-bit ones.
    public static let frameFormats: [MTLPixelFormat] = [
        .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .bgr10a2Unorm, .rgb10a2Unorm,
        .rgba16Unorm, .rgba16Float,
    ]

    /// Formats whose values are stored sRGB-encoded and read back as stored, so the
    /// shader decodes or encodes them itself.
    static func isEncodedSRGB(_ format: MTLPixelFormat) -> Bool {
        switch format {
        case .bgra8Unorm, .rgba8Unorm, .bgr10a2Unorm, .rgb10a2Unorm, .rgba16Unorm: true
        default: false
        }
    }
}

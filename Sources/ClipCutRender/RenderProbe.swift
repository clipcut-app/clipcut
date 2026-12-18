import Metal

/// Draws a fixed gradient offscreen and reads the pixels back.
///
/// This checks that a machine can compile shaders, render and read results back,
/// which is everything the golden-frame tests need. CI runs it on hosted macOS runners.
public enum RenderProbe {
    static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
        };

        // One triangle that covers the whole target.
        vertex VertexOut probe_vertex(uint vid [[vertex_id]]) {
            float2 p = float2((vid << 1) & 2, vid & 2);
            VertexOut out;
            out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
            out.uv = p;
            return out;
        }

        // Red rises left to right, green rises bottom to top, blue is fixed.
        fragment float4 probe_fragment(VertexOut in [[stage_in]]) {
            return float4(in.uv.x, in.uv.y, 0.25, 1.0);
        }
        """

    /// Returns `width * height` RGBA8 pixels, top row first.
    public static func renderGradient(on renderDevice: RenderDevice, width: Int, height: Int) throws -> [UInt8] {
        let device = renderDevice.device
        let pipeline: any MTLRenderPipelineState
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "probe_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "probe_fragment")
            descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RenderError.shaderCompilation(String(describing: error))
        }

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        textureDescriptor.usage = [.renderTarget]
        textureDescriptor.storageMode = .private
        let bytesPerRow = width * 4
        guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
            throw RenderError.resourceAllocation("a \(width)x\(height) texture")
        }
        guard let readback = device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared) else {
            throw RenderError.resourceAllocation("a readback buffer")
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store

        guard let commands = renderDevice.queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { throw RenderError.resourceAllocation("a command buffer") }
        encoder.setRenderPipelineState(pipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        guard let blit = commands.makeBlitCommandEncoder() else {
            throw RenderError.resourceAllocation("a blit encoder")
        }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: readback, destinationOffset: 0,
            destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * height)
        blit.endEncoding()

        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed(error.localizedDescription) }

        let bytes = readback.contents().bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        return Array(UnsafeBufferPointer(start: bytes, count: bytesPerRow * height))
    }
}

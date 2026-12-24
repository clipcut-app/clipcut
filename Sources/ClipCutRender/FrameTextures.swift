import CoreVideo
import Metal

/// Reads decoded video frames as textures, without copying them. Preview and export both
/// use it, so both read a frame the same way.
///
/// The textures are `bgra8Unorm`, which gives the stored sRGB values. The compositor averages
/// those, and the GPU does it as it reads them. From `bgra8Unorm_srgb` the compositor would get
/// light and turn it back in its shader, for every texel it blends, which costs far more when a
/// recording is drawn smaller. The compositor takes formats with 10 or 16 bits a channel too,
/// but ClipCut decodes video to 8-bit BGRA, so this doesn't make them.
///
/// Make one and keep it: it reuses textures for buffers the decoder gives again. Use it from
/// one thread at a time.
public final class FrameTextures {
    public struct Texture {
        public let texture: any MTLTexture
        /// Keeps `texture` valid. Hold it until the GPU is done with every command that
        /// reads the texture.
        public let backing: CVMetalTexture
    }

    private let cache: CVMetalTextureCache

    public init(device: any MTLDevice) throws {
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
            let cache
        else { throw RenderError.resourceAllocation("a texture cache") }
        self.cache = cache
    }

    /// A texture over the memory of `buffer`, which has to be 8-bit BGRA.
    public func texture(for buffer: CVPixelBuffer) throws -> Texture {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
            throw RenderError.invalidFrame("a decoded frame has to be 8-bit BGRA")
        }
        // Lets go of textures nobody has held for a while, and of their buffers.
        CVMetalTextureCacheFlush(cache, 0)
        var backing: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm, CVPixelBufferGetWidth(buffer),
            CVPixelBufferGetHeight(buffer), 0, &backing)
        guard status == kCVReturnSuccess, let backing, let texture = CVMetalTextureGetTexture(backing) else {
            throw RenderError.resourceAllocation("a texture for a decoded frame")
        }
        return Texture(texture: texture, backing: backing)
    }
}

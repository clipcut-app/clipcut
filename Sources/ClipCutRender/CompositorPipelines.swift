import Foundation
import Metal
import Synchronization

/// The compositor's shader, compiled once for each GPU and target format and then shared.
/// Compiling can take a few hundred milliseconds; asking again takes none.
final class CompositorPipelines: Sendable {
    /// What every compositor uses.
    static let shared = CompositorPipelines()

    private struct Key: Hashable {
        /// A pipeline keeps its device alive, so another device never gets the same identifier.
        let device: ObjectIdentifier
        let pixelFormat: MTLPixelFormat
        let variant: Int
    }
    /// 0: this branch, 1: without the look first, 2: as on main.
    nonisolated(unsafe) static var variant = 0


    /// Metal lets any thread use a pipeline.
    private struct Built: @unchecked Sendable {
        let pipeline: any MTLRenderPipelineState
    }

    /// Locked while compiling, so two threads that ask at once don't both compile.
    private let built = Mutex<[Key: Built]>([:])

    func pipeline(for pixelFormat: MTLPixelFormat, on device: any MTLDevice) throws -> any MTLRenderPipelineState {
        let key = Key(device: ObjectIdentifier(device), pixelFormat: pixelFormat, variant: Self.variant)
        let found = try built.withLock { (built) -> Built in
            if let done = built[key] { return done }
            let made = Built(pipeline: try Self.compile(for: pixelFormat, on: device))
            built[key] = made
            return made
        }
        return found.pipeline
    }

    private static func compile(
        for pixelFormat: MTLPixelFormat, on device: any MTLDevice
    ) throws -> any MTLRenderPipelineState {
        do {
            let look = "atomic_load_explicit(&found[1], memory_order_relaxed) == 0"
            var source = Compositor.shaderSource
            precondition(source.contains(look) && source.contains("if (spot.x == 0 && "))
            if variant == 1 { source = source.replacingOccurrences(of: look, with: "true") }
            if variant == 2 { source = source.replacingOccurrences(of: "if (spot.x == 0 && ", with: "if (false && ") }
            let library = try device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "ClipCut compositor"
            descriptor.vertexFunction = library.makeFunction(name: "compositor_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "compositor_fragment")
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RenderError.shaderCompilation(String(describing: error))
        }
    }
}

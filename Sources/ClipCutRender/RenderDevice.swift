import Metal

public enum RenderError: Error, CustomStringConvertible {
    case noMetalDevice
    case resourceAllocation(String)
    case shaderCompilation(String)
    case commandFailed(String)

    public var description: String {
        switch self {
        case .noMetalDevice: "no Metal device is available"
        case .resourceAllocation(let what): "could not allocate \(what)"
        case .shaderCompilation(let detail): "shader compilation failed: \(detail)"
        case .commandFailed(let detail): "GPU command failed: \(detail)"
        }
    }
}

/// The GPU and command queue shared by preview and export.
public struct RenderDevice {
    public let device: any MTLDevice
    public let queue: any MTLCommandQueue

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderError.noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw RenderError.resourceAllocation("a command queue") }
        self.device = device
        self.queue = queue
    }

    public var name: String { device.name }
}

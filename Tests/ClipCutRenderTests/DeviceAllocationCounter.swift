import Foundation
import Metal
import ObjectiveC
import Synchronization
import Testing

/// Counts the resources a piece of code asks a Metal device to create.
///
/// `currentAllocatedSize` covers the whole device, so it also moves when other tests
/// allocate at the same moment. This counter hooks the device's creation methods and
/// counts only calls made inside ``counting(on:_:)`` on the current task, whatever else
/// the process is doing. A scope inside another one keeps its calls to itself.
enum DeviceAllocationCounter {
    /// The calls made in one scope, by the name of the method.
    private final class Scope: Sendable {
        let calls = Mutex<[String: Int]>([:])
    }

    @TaskLocal private static var scope: Scope?
    private static let installed = Mutex<Set<ObjectIdentifier>>([])

    // The methods that are counted.
    static let texture = "newTextureWithDescriptor:"
    static let surfaceTexture = "newTextureWithDescriptor:iosurface:plane:"
    static let emptyBuffer = "newBufferWithLength:options:"
    static let filledBuffer = "newBufferWithBytes:length:options:"
    static let heap = "newHeapWithDescriptor:"
    static let sampler = "newSamplerStateWithDescriptor:"
    static let library = "newLibraryWithSource:options:error:"
    static let pipeline = "newRenderPipelineStateWithDescriptor:error:"
    static let methods = [
        texture, surfaceTexture, emptyBuffer, filledBuffer, heap, sampler, library, pipeline,
    ]

    /// Runs `body` and returns how many textures, buffers, heaps, samplers, libraries and
    /// pipelines it asked `device` to make.
    static func counting(on device: any MTLDevice, _ body: () throws -> Void) rethrows -> Int {
        try calls(on: device, body).values.reduce(0, +)
    }

    /// Runs `body` and returns how many libraries and pipelines it asked `device` to compile.
    static func compiling(on device: any MTLDevice, _ body: () throws -> Void) rethrows -> Int {
        let made = try calls(on: device, body)
        return made[library, default: 0] + made[pipeline, default: 0]
    }

    /// Runs `body` and returns how often it called each of the device's creation methods.
    static func calls(on device: any MTLDevice, _ body: () throws -> Void) rethrows -> [String: Int] {
        install(on: device)
        let opened = Scope()
        try $scope.withValue(opened) { try body() }
        return opened.calls.withLock { $0 }
    }

    private static func record(_ name: String) {
        scope?.calls.withLock { $0[name, default: 0] += 1 }
    }

    /// Replaces each creation method on the device's class with one that records the call
    /// and then calls the original. Installed once per class and left in place; outside
    /// ``counting(on:_:)`` the replacement only forwards.
    private static func install(on device: any MTLDevice) {
        let deviceClass: AnyClass = object_getClass(device)!
        let isNew = installed.withLock { $0.insert(ObjectIdentifier(deviceClass)).inserted }
        guard isNew else { return }

        typealias OneObject = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        typealias OneObjectError =
            @convention(c) (AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) ->
            Unmanaged<AnyObject>?
        typealias SourceOptionsError =
            @convention(c) (
                AnyObject, Selector, AnyObject, AnyObject?, AutoreleasingUnsafeMutablePointer<NSError?>?
            ) -> Unmanaged<AnyObject>?
        typealias LengthOptions = @convention(c) (AnyObject, Selector, Int, UInt) -> Unmanaged<AnyObject>?
        typealias BytesLengthOptions =
            @convention(c) (AnyObject, Selector, UnsafeRawPointer?, Int, UInt) -> Unmanaged<AnyObject>?
        typealias SurfacePlane =
            @convention(c) (AnyObject, Selector, AnyObject, AnyObject, Int) -> Unmanaged<AnyObject>?

        // Methods that make objects return them retained, so results pass through as
        // `Unmanaged` and ownership stays exactly as the caller expects.
        for name in [texture, heap, sampler] {
            hook(deviceClass, name, as: OneObject.self) { original, selector in
                let block: @convention(block) (AnyObject, AnyObject) -> Unmanaged<AnyObject>? = {
                    record(name)
                    return original($0, selector, $1)
                }
                return block
            }
        }
        typealias ErrorOut = AutoreleasingUnsafeMutablePointer<NSError?>?
        typealias OneObjectErrorBlock = @convention(block) (AnyObject, AnyObject, ErrorOut) -> Unmanaged<AnyObject>?
        typealias SourceOptionsErrorBlock =
            @convention(block) (AnyObject, AnyObject, AnyObject?, ErrorOut) -> Unmanaged<AnyObject>?

        hook(deviceClass, pipeline, as: OneObjectError.self) {
            original, selector in
            let block: OneObjectErrorBlock = {
                record(pipeline)
                return original($0, selector, $1, $2)
            }
            return block
        }
        hook(deviceClass, library, as: SourceOptionsError.self) { original, selector in
            let block: SourceOptionsErrorBlock = {
                record(library)
                return original($0, selector, $1, $2, $3)
            }
            return block
        }
        hook(deviceClass, emptyBuffer, as: LengthOptions.self) { original, selector in
            let block: @convention(block) (AnyObject, Int, UInt) -> Unmanaged<AnyObject>? = {
                record(emptyBuffer)
                return original($0, selector, $1, $2)
            }
            return block
        }
        hook(deviceClass, filledBuffer, as: BytesLengthOptions.self) { original, selector in
            let block: @convention(block) (AnyObject, UnsafeRawPointer?, Int, UInt) -> Unmanaged<AnyObject>? = {
                record(filledBuffer)
                return original($0, selector, $1, $2, $3)
            }
            return block
        }
        hook(deviceClass, surfaceTexture, as: SurfacePlane.self) {
            original, selector in
            let block: @convention(block) (AnyObject, AnyObject, AnyObject, Int) -> Unmanaged<AnyObject>? = {
                record(surfaceTexture)
                return original($0, selector, $1, $2, $3)
            }
            return block
        }
    }

    /// Swaps in the block that `makeBlock` builds around the method's original implementation.
    private static func hook<Function>(
        _ deviceClass: AnyClass, _ name: String, as _: Function.Type,
        _ makeBlock: (Function, Selector) -> Any
    ) {
        let selector = NSSelectorFromString(name)
        // Add the method to the device's own class first, so a method inherited from a
        // superclass is replaced only for this class.
        if let method = class_getInstanceMethod(deviceClass, selector) {
            class_addMethod(deviceClass, selector, method_getImplementation(method), method_getTypeEncoding(method))
        }
        guard let own = class_getInstanceMethod(deviceClass, selector) else {
            // Nothing would be counted, and every test that expects no calls would pass.
            Issue.record("\(deviceClass) has no \(name), so calls to it can't be counted")
            return
        }
        let original = unsafeBitCast(method_getImplementation(own), to: Function.self)
        method_setImplementation(own, imp_implementationWithBlock(makeBlock(original, selector)))
    }
}

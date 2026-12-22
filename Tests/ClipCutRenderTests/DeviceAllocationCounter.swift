import Foundation
import Metal
import ObjectiveC
import Synchronization

/// Counts the resources a piece of code asks a Metal device to create.
///
/// `currentAllocatedSize` covers the whole device, so it also moves when other tests
/// allocate at the same moment. This counter hooks the device's creation methods and
/// counts only calls made inside ``counting(_:)`` on the current task, whatever else
/// the process is doing.
enum DeviceAllocationCounter {
    @TaskLocal private static var isCounting = false
    private static let count = Mutex(0)
    /// The part of `count` that compiles: shader libraries and pipelines.
    private static let compiled = Mutex(0)
    private static let installed = Mutex<Set<ObjectIdentifier>>([])

    /// Runs `body` and returns how many textures, buffers, heaps, samplers, libraries and
    /// pipelines it asked `device` to make.
    static func counting(on device: any MTLDevice, _ body: () throws -> Void) rethrows -> Int {
        install(on: device)
        let before = count.withLock { $0 }
        try $isCounting.withValue(true) { try body() }
        return count.withLock { $0 } - before
    }

    /// Runs `body` and returns how many libraries and pipelines it asked `device` to compile.
    static func compiling(on device: any MTLDevice, _ body: () throws -> Void) rethrows -> Int {
        let before = compiled.withLock { $0 }
        _ = try counting(on: device, body)
        return compiled.withLock { $0 } - before
    }

    /// Every call counted so far, across all counting scopes.
    static var total: Int { count.withLock { $0 } }

    fileprivate static func record(compiles: Bool = false) {
        guard isCounting else { return }
        count.withLock { $0 += 1 }
        if compiles { compiled.withLock { $0 += 1 } }
    }

    /// Replaces each creation method on the device's class with one that records the call
    /// and then calls the original. Installed once per class and left in place; outside
    /// ``counting(_:)`` the replacement only forwards.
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
        for name in ["newTextureWithDescriptor:", "newHeapWithDescriptor:", "newSamplerStateWithDescriptor:"] {
            hook(deviceClass, name, as: OneObject.self) { original, selector in
                let block: @convention(block) (AnyObject, AnyObject) -> Unmanaged<AnyObject>? = {
                    record()
                    return original($0, selector, $1)
                }
                return block
            }
        }
        typealias ErrorOut = AutoreleasingUnsafeMutablePointer<NSError?>?
        typealias OneObjectErrorBlock = @convention(block) (AnyObject, AnyObject, ErrorOut) -> Unmanaged<AnyObject>?
        typealias SourceOptionsErrorBlock =
            @convention(block) (AnyObject, AnyObject, AnyObject?, ErrorOut) -> Unmanaged<AnyObject>?

        hook(deviceClass, "newRenderPipelineStateWithDescriptor:error:", as: OneObjectError.self) {
            original, selector in
            let block: OneObjectErrorBlock = {
                record(compiles: true)
                return original($0, selector, $1, $2)
            }
            return block
        }
        hook(deviceClass, "newLibraryWithSource:options:error:", as: SourceOptionsError.self) { original, selector in
            let block: SourceOptionsErrorBlock = {
                record(compiles: true)
                return original($0, selector, $1, $2, $3)
            }
            return block
        }
        hook(deviceClass, "newBufferWithLength:options:", as: LengthOptions.self) { original, selector in
            let block: @convention(block) (AnyObject, Int, UInt) -> Unmanaged<AnyObject>? = {
                record()
                return original($0, selector, $1, $2)
            }
            return block
        }
        hook(deviceClass, "newBufferWithBytes:length:options:", as: BytesLengthOptions.self) { original, selector in
            let block: @convention(block) (AnyObject, UnsafeRawPointer?, Int, UInt) -> Unmanaged<AnyObject>? = {
                record()
                return original($0, selector, $1, $2, $3)
            }
            return block
        }
        hook(deviceClass, "newTextureWithDescriptor:iosurface:plane:", as: SurfacePlane.self) {
            original, selector in
            let block: @convention(block) (AnyObject, AnyObject, AnyObject, Int) -> Unmanaged<AnyObject>? = {
                record()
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
        guard let method = class_getInstanceMethod(deviceClass, selector) else { return }
        // Add the method to the device's own class first, so a method inherited from a
        // superclass is replaced only for this class.
        class_addMethod(deviceClass, selector, method_getImplementation(method), method_getTypeEncoding(method))
        guard let own = class_getInstanceMethod(deviceClass, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(own), to: Function.self)
        method_setImplementation(own, imp_implementationWithBlock(makeBlock(original, selector)))
    }
}

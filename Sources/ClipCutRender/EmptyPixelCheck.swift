import Metal

/// Says whether a drawn frame read an empty pixel from the recording.
///
/// A recording is opaque, so a pixel that is see-through never held its picture: the
/// frame was decoded without one, and the background shows in its place. Only pixels the
/// frame draws are looked at. What lies outside rounded corners or a zoom is not.
public final class EmptyPixelCheck {
    let result: any MTLBuffer

    public init(device: RenderDevice) throws {
        guard let result = device.device.makeBuffer(length: 4, options: .storageModeShared) else {
            throw RenderError.resourceAllocation("a buffer for the check of a frame")
        }
        self.result = result
        clear()
    }

    /// Whether a frame drawn since the last `clear()` read an empty pixel. Ask once the
    /// GPU has finished the frame.
    public var foundEmptyPixels: Bool { result.contents().load(as: UInt32.self) != 0 }

    /// Call before the next frame, with none still being drawn.
    public func clear() { result.contents().storeBytes(of: 0, as: UInt32.self) }
}

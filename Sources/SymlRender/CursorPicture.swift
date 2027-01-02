import AppKit
import Foundation
import Metal

/// The picture drawn as the cursor, ready for the GPU. Make one and use it for every frame.
public struct CursorPicture {
    public let metrics: CursorMetrics
    /// Linear light with premultiplied alpha once read, and mipmapped, so the picture
    /// stays clean when it is drawn smaller than it is stored.
    let texture: any MTLTexture

    /// - Parameters:
    ///   - pixels: RGBA bytes, top row first: sRGB values with premultiplied alpha, as a
    ///     bitmap context holds them.
    ///   - metrics: The picture's size in points, 1 to 256 a side, and its hot spot inside
    ///     it. The picture can have any number of pixels to a point; more keeps a large
    ///     cursor sharp.
    public init(
        pixels: [UInt8], width: Int, height: Int, metrics: CursorMetrics, device renderDevice: RenderDevice
    ) throws {
        try self.init(
            pixels: pixels, width: width, height: height, metrics: metrics, device: renderDevice, sending: { _, _ in })
    }

    /// `sending` is called with the bytes on their way to the GPU and which attempt it is,
    /// counted from 1. Tests change them there.
    init(
        pixels: [UInt8], width: Int, height: Int, metrics: CursorMetrics, device renderDevice: RenderDevice,
        sending: (UnsafeMutableRawBufferPointer, Int) -> Void
    ) throws {
        guard (1...1024).contains(width), (1...1024).contains(height), pixels.count == width * height * 4 else {
            throw RenderError.invalidCursor("needs 1 to 1024 pixels a side and four bytes for each")
        }
        // A picture's size in points sets how large it is drawn, so it is bounded here and
        // the frame worked out from it stays a size the GPU's numbers can hold.
        guard (1.0...256.0).contains(metrics.width), (1.0...256.0).contains(metrics.height),
            (0...metrics.width).contains(metrics.hotSpotX), (0...metrics.height).contains(metrics.hotSpotY)
        else { throw RenderError.invalidCursor("needs 1 to 256 points a side and its hot spot inside") }
        // Colours are blended in linear light, where premultiplied values must be linear
        // too. An `_srgb` texture decodes what it stores, so store the encoded form of
        // the linear premultiplied colour.
        var stored = pixels
        for offset in stride(from: 0, to: stored.count, by: 4) {
            let alpha = Double(stored[offset + 3]) / 255
            for channel in offset..<offset + 3 where alpha < 1 {
                let straight = alpha > 0 ? min(Double(stored[channel]) / 255 / alpha, 1) : 0
                stored[channel] = UInt8((Self.encoded(Self.linear(straight) * alpha) * 255).rounded())
            }
        }
        // Every frame would lack its cursor if the picture did not arrive, so it is read back
        // and sent again if it is not what was sent.
        var texture: (any MTLTexture)?
        for attempt in 1...3 where texture == nil {
            texture = try Self.send(stored, width: width, height: height, to: renderDevice) { sending($0, attempt) }
        }
        guard let texture else { throw RenderError.commandFailed("the cursor's picture did not reach the GPU") }
        self.metrics = metrics
        self.texture = texture
    }

    /// Puts the picture and its smaller sizes on the GPU, or returns `nil` if other bytes
    /// than those in `stored` arrived. The texture is the GPU's own: nothing copies it from
    /// this process's memory again later.
    private static func send(
        _ stored: [UInt8], width: Int, height: Int, to renderDevice: RenderDevice,
        sending: (UnsafeMutableRawBufferPointer) -> Void
    ) throws -> (any MTLTexture)? {
        let device = renderDevice.device
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: true)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor),
            let source = device.makeBuffer(bytes: stored, length: stored.count, options: .storageModeShared),
            let arrived = device.makeBuffer(length: stored.count, options: .storageModeShared),
            let commands = renderDevice.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.resourceAllocation("a cursor picture") }
        sending(UnsafeMutableRawBufferPointer(start: source.contents(), count: stored.count))
        let (origin, size) = (MTLOriginMake(0, 0, 0), MTLSizeMake(width, height, 1))
        blit.copy(
            from: source, sourceOffset: 0, sourceBytesPerRow: width * 4, sourceBytesPerImage: stored.count,
            sourceSize: size, to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
        // A picture of one pixel has no smaller sizes to make.
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin, sourceSize: size, to: arrived,
            destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: stored.count)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed(String(describing: error)) }
        let isWhole = stored.withUnsafeBytes { memcmp($0.baseAddress!, arrived.contents(), $0.count) == 0 }
        return isWhole ? texture : nil
    }

    /// Puts a bitmap on the GPU. This waits for the GPU, so call it off the main actor.
    public init(_ bitmap: CursorBitmap, device: RenderDevice) throws {
        try self.init(
            pixels: bitmap.pixels, width: bitmap.width, height: bitmap.height, metrics: bitmap.metrics,
            device: device)
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        value <= 0.003_130_8 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
}

/// A picture is not changed once made, and Metal lets any thread read a texture, so one
/// made off the main actor can be handed to the code that draws.
extension CursorPicture: @unchecked Sendable {}

/// A cursor's pixels before they are on the GPU: RGBA bytes, top row first, sRGB values
/// with premultiplied alpha, and the picture's size in points with its hot spot.
public struct CursorBitmap: Sendable {
    public let pixels: [UInt8]
    public let width: Int
    public let height: Int
    public let metrics: CursorMetrics

    public init(pixels: [UInt8], width: Int, height: Int, metrics: CursorMetrics) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.metrics = metrics
    }

    /// The system's arrow, asked for again after longer and longer waits, 1.5 seconds in all,
    /// when it cannot be read. The last failure is thrown.
    ///
    /// Until a process has its app object, AppKit can give an arrow of no size, so that is
    /// made first. Without a session on a screen, as over ssh, it is not: AppKit may end a
    /// process that cannot reach the window server.
    @MainActor public static func systemArrow() async throws -> CursorBitmap {
        if CGSessionCopyCurrentDictionary() != nil { _ = NSApplication.shared }
        return try await retrying(readSystemArrow) { try await Task.sleep(for: $0) }
    }

    /// Calls `read` until it gives an arrow, at most five times, with a `wait` in between.
    @MainActor static func retrying(
        _ read: @MainActor () throws -> CursorBitmap, wait: @MainActor (Duration) async throws -> Void
    ) async throws -> CursorBitmap {
        for pause in [100, 200, 400, 800] {
            if let arrow = try? read() { return arrow }
            try await wait(.milliseconds(pause))
        }
        return try read()
    }

    /// The system's arrow as it is now, at ten pixels to a point: the most detail macOS 26
    /// stores it in, so a large cursor under a zoom stays sharp. It reads AppKit, so it
    /// runs on the main actor; make the ``CursorPicture`` from it elsewhere.
    @MainActor static func readSystemArrow() throws -> CursorBitmap {
        let cursor = NSCursor.arrow
        let size = cursor.image.size
        guard size.width >= 1, size.height >= 1, size.width <= 256, size.height <= 256 else {
            throw RenderError.invalidCursor(
                "the system's arrow is \(size.width) x \(size.height) points, \(NSApp == nil ? "no app yet" : "in an app")"
            )
        }
        // Fewer pixels to a point for an arrow too large to store at ten.
        let scale = min(10, 1024 / Double(max(size.width, size.height)))
        let width = min(1024, Int((size.width * scale).rounded(.up)))
        let height = min(1024, Int((size.height * scale).rounded(.up)))
        // The arrow comes as bitmaps of several sizes. The smallest one that is large enough
        // is resampled least; without one, AppKit picks.
        let stored = cursor.image.representations.filter { $0.pixelsWide >= width }
            .min { $0.pixelsWide < $1.pixelsWide }
        var image = stored?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if image == nil {
            var rect = CGRect(x: 0, y: 0, width: Double(width), height: Double(height))
            image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: Double(width), height: Double(height)))
            return true
        }
        // What was there instead, for the log: this has been seen to fail now and then.
        func detail() -> String {
            let sizes = cursor.image.representations.map { "\($0.pixelsWide)x\($0.pixelsHigh)" }
            return "\(size.width) x \(size.height) points, stored as [\(sizes.joined(separator: ", "))], "
                + "\(NSApp == nil ? "no app yet" : "in an app")"
        }
        guard isDrawn else { throw RenderError.invalidCursor("no picture of the system's arrow: \(detail())") }
        guard !isBlank(pixels) else {
            throw RenderError.invalidCursor("the system's arrow has nothing in it: \(detail())")
        }
        // A cursor's hot spot is measured from the top left of its image, as the rows here are.
        let metrics = CursorMetrics(
            width: Double(width) / scale, height: Double(height) / scale, hotSpotX: cursor.hotSpot.x,
            hotSpotY: cursor.hotSpot.y)
        return CursorBitmap(pixels: pixels, width: width, height: height, metrics: metrics)
    }

    /// Whether RGBA bytes are see-through everywhere, so nobody would see the cursor.
    static func isBlank(_ pixels: [UInt8]) -> Bool {
        stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 0 }
    }
}

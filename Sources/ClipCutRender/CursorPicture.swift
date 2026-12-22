import AppKit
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
    public init(pixels: [UInt8], width: Int, height: Int, metrics: CursorMetrics, device renderDevice: RenderDevice)
        throws
    {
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
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = renderDevice.device.makeTexture(descriptor: descriptor),
            let commands = renderDevice.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.resourceAllocation("a cursor picture") }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: stored, bytesPerRow: width * 4)
        // A picture of one pixel has no smaller sizes to make.
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed(String(describing: error)) }
        self.metrics = metrics
        self.texture = texture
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
            throw RenderError.invalidCursor("the system's arrow is \(size.width) x \(size.height) points")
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
        guard isDrawn else { throw RenderError.resourceAllocation("a picture of the system's arrow") }
        // A cursor's hot spot is measured from the top left of its image, as the rows here are.
        let metrics = CursorMetrics(
            width: Double(width) / scale, height: Double(height) / scale, hotSpotX: cursor.hotSpot.x,
            hotSpotY: cursor.hotSpot.y)
        return CursorBitmap(pixels: pixels, width: width, height: height, metrics: metrics)
    }
}

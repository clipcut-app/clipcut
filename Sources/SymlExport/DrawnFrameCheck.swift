import CoreVideo

/// Says whether a drawn frame is in the buffer the encoder reads.
///
/// The GPU can say that it finished a frame while the buffer does not hold it. Before a frame
/// is drawn, a few pixels spread over the buffer get a value that no drawn pixel has. The
/// compositor draws every pixel, so if one of them is still there, the frame is not.
enum DrawnFrameCheck {
    /// See-through, and yet with colour. Drawn colours are premultiplied, so a see-through
    /// pixel is always all zeros.
    private static let undrawn = SIMD4<UInt8>(255, 0, 255, 0)
    /// Both are odd, so one pixel is in the middle of the frame, where the recording is.
    private static let (columns, rows) = (15, 9)

    /// Call before each time a frame is drawn into `buffer`, which holds BGRA.
    static func mark(_ buffer: CVPixelBuffer) throws(ExportError) {
        try forEachPixel(of: buffer, []) { $0.storeBytes(of: undrawn, as: SIMD4<UInt8>.self) }
    }

    /// Whether `buffer` holds a drawn frame. Ask once the GPU has finished it.
    static func isDrawn(_ buffer: CVPixelBuffer) throws(ExportError) -> Bool {
        var isWhole = true
        // A background can be see-through, but the recording in the middle is not. A buffer
        // of nothing but zeros lost its frame.
        var isBlank = true
        try forEachPixel(of: buffer, .readOnly) {
            let pixel = $0.loadUnaligned(as: SIMD4<UInt8>.self)
            if pixel == undrawn { isWhole = false }
            if pixel != .zero { isBlank = false }
        }
        return isWhole && !isBlank
    }

    private static func forEachPixel(
        of buffer: CVPixelBuffer, _ access: CVPixelBufferLockFlags, _ body: (UnsafeMutableRawPointer) -> Void
    ) throws(ExportError) {
        guard CVPixelBufferLockBaseAddress(buffer, access) == kCVReturnSuccess else {
            throw .renderFailed("could not look at a drawn frame")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, access) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw .renderFailed("could not look at a drawn frame")
        }
        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for row in 0..<rows {
            let y = (2 * row + 1) * height / (2 * rows)
            for column in 0..<columns {
                let x = (2 * column + 1) * width / (2 * columns)
                body(base + y * bytesPerRow + x * 4)
            }
        }
    }
}

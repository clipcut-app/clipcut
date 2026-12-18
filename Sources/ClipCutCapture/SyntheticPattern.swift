import CoreVideo
import Foundation

/// The picture drawn by `SyntheticCaptureSource`.
///
/// A band across the top shows the frame number in binary: 32 cells, most significant bit
/// first, white for 1 and black for 0. The cells are large enough to survive video
/// compression, so a frame can be identified after export. Below the band is a fixed
/// gradient: red rises to the right, green rises downwards, blue is constant.
/// Pixels are 32-bit BGRA. Pixels right of the last cell, when the width is not a multiple
/// of 32, are black.
public enum SyntheticPattern {
    public static let bitCount = 32
    static let blue: UInt8 = 64

    public static func bandHeight(forHeight height: Int) -> Int { max(2, height / 8) }

    /// The BGRA colour of a pixel below the band.
    public static func backgroundColor(x: Int, y: Int, width: Int, height: Int) -> [UInt8] {
        let red = UInt8(x * 255 / max(1, width - 1))
        let green = UInt8(y * 255 / max(1, height - 1))
        return [blue, green, red, 255]
    }

    /// Draws frame `number` into a 32-bit BGRA buffer.
    ///
    /// The background below the band is the same in every frame, so it is drawn only when
    /// `includingBackground` is true: once for each new buffer. A reused buffer keeps it.
    /// Returns `false` if the buffer is not BGRA, is narrower than `bitCount` pixels, or
    /// cannot be locked.
    static func draw(number: UInt32, into buffer: CVPixelBuffer, includingBackground: Bool) -> Bool {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, width >= bitCount,
            CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
        else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let rowLength = width * 4
        let bandHeight = min(height, bandHeight(forHeight: height))

        var row = [UInt8](repeating: 0, count: rowLength)
        row.withUnsafeMutableBufferPointer { row in
            let cell = width / bitCount
            for x in 0..<width {
                let bit = x / cell
                let value: UInt8 = bit < bitCount && (number >> UInt32(bitCount - 1 - bit)) & 1 == 1 ? 255 : 0
                row[x * 4] = value
                row[x * 4 + 1] = value
                row[x * 4 + 2] = value
                row[x * 4 + 3] = 255
            }
        }
        row.withUnsafeBytes { row in
            for y in 0..<bandHeight {
                (base + y * bytesPerRow).copyMemory(from: row.baseAddress!, byteCount: rowLength)
            }
        }
        guard includingBackground, bandHeight < height else { return true }

        // One row with the red ramp, then each row gets its own green.
        row.withUnsafeMutableBufferPointer { row in
            for x in 0..<width {
                row[x * 4] = blue
                row[x * 4 + 2] = backgroundColor(x: x, y: 0, width: width, height: height)[2]
            }
        }
        row.withUnsafeMutableBytes { row in
            for y in bandHeight..<height {
                let green = backgroundColor(x: 0, y: y, width: width, height: height)[1]
                for x in 0..<width { row[x * 4 + 1] = green }
                (base + y * bytesPerRow).copyMemory(from: row.baseAddress!, byteCount: rowLength)
            }
        }
        return true
    }

    /// Reads the frame number from the band, or returns `nil` if the buffer is not BGRA or
    /// a cell is neither clearly black nor clearly white.
    ///
    /// Reads one row of the band in place, so checking every frame of a long capture is cheap.
    public static func frameNumber(in buffer: CVPixelBuffer) -> Int? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA, width >= bitCount, height >= 1,
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let y = min(height, bandHeight(forHeight: height)) / 2
        let row = UnsafeRawBufferPointer(start: base + y * CVPixelBufferGetBytesPerRow(buffer), count: width * 4)
        let cell = width / bitCount
        var number = 0
        for bit in 0..<bitCount {
            let offset = (bit * cell + cell / 2) * 4
            let level = (Int(row[offset]) + Int(row[offset + 1]) + Int(row[offset + 2])) / 3
            switch level {
            case ..<64: number <<= 1
            case 192...: number = number << 1 | 1
            default: return nil
            }
        }
        return number
    }

    /// Copies a BGRA buffer's pixels, tightly packed and top row first.
    public static func pixels(of buffer: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
            CVPixelBufferGetWidth(buffer) >= bitCount,
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { output in
            for y in 0..<height {
                output.baseAddress!.advanced(by: y * width * 4)
                    .copyMemory(from: base + y * bytesPerRow, byteCount: width * 4)
            }
        }
        return pixels
    }
}

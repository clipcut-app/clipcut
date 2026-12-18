import CoreVideo
import Foundation

/// The picture drawn by `SyntheticCaptureSource`.
///
/// A band across the top shows the frame number in binary: 32 cells, most significant bit
/// first, white for 1 and black for 0. The cells are large enough to survive video
/// compression, so a frame can be identified after export. Below the band is a fixed
/// gradient: red rises to the right, green rises downwards, blue is constant.
/// Pixels are 32-bit BGRA.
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

    /// The whole picture without the band, tightly packed, drawn once per capture.
    static func background(width: Int, height: Int) -> [UInt8] {
        let reds = (0..<width).map { backgroundColor(x: $0, y: 0, width: width, height: height)[2] }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for y in 0..<height {
                let green = backgroundColor(x: 0, y: y, width: width, height: height)[1]
                for x in 0..<width {
                    let offset = (y * width + x) * 4
                    pixels[offset] = blue
                    pixels[offset + 1] = green
                    pixels[offset + 2] = reds[x]
                }
            }
        }
        return pixels
    }

    /// Draws frame `number` into a BGRA buffer of the size `background` was made for.
    static func draw(number: UInt32, background: [UInt8], into buffer: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let rowLength = width * 4

        var band = [UInt8](repeating: 0, count: rowLength)
        let cell = width / bitCount
        for bit in 0..<bitCount {
            let value: UInt8 = (number >> (bitCount - 1 - bit)) & 1 == 1 ? 255 : 0
            for x in bit * cell..<(bit + 1) * cell {
                band.replaceSubrange(x * 4..<x * 4 + 4, with: [value, value, value, 255])
            }
        }
        for x in bitCount * cell..<width { band[x * 4 + 3] = 255 }

        let bandHeight = bandHeight(forHeight: height)
        band.withUnsafeBytes { row in
            for y in 0..<bandHeight {
                (base + y * bytesPerRow).copyMemory(from: row.baseAddress!, byteCount: rowLength)
            }
        }
        background.withUnsafeBytes { pixels in
            for y in bandHeight..<height {
                (base + y * bytesPerRow).copyMemory(from: pixels.baseAddress! + y * rowLength, byteCount: rowLength)
            }
        }
        return true
    }

    /// Reads the frame number from the band, or returns `nil` if a cell is neither clearly
    /// black nor clearly white.
    public static func frameNumber(in buffer: CVPixelBuffer) -> Int? {
        let height = CVPixelBufferGetHeight(buffer)
        guard height >= bandHeight(forHeight: height), let pixels = pixels(of: buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let cell = width / bitCount
        let y = bandHeight(forHeight: height) / 2
        var number = 0
        for bit in 0..<bitCount {
            let offset = (y * width + bit * cell + cell / 2) * 4
            let level = (Int(pixels[offset]) + Int(pixels[offset + 1]) + Int(pixels[offset + 2])) / 3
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

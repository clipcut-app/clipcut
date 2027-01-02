import Accelerate
import CoreVideo

/// The pixels of a BGRA frame, to compare or count.
///
/// The sums go through Accelerate. In a debug build a loop over every byte takes a third of a
/// second for a frame of 300 x 200 pixels, so a second of film could keep the main thread busy
/// until the time limits of other tests had passed too.
public struct FramePixels: Sendable {
    public let width: Int
    public let height: Int
    /// Blue, green, red and alpha of each pixel, without the padding at the end of a row.
    public let bytes: [UInt8]

    public init(_ picture: CVPixelBuffer) throws {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { throw CocoaError(.fileReadCorruptFile) }
        let (width, height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let padded = CVPixelBufferGetBytesPerRow(picture)
        bytes = [UInt8](unsafeUninitializedCapacity: width * height * 4) { bytes, count in
            for y in 0..<height {
                let row = UnsafeRawBufferPointer(start: base + y * padded, count: width * 4)
                UnsafeMutableRawBufferPointer(rebasing: UnsafeMutableRawBufferPointer(bytes)[(y * width * 4)...])
                    .copyMemory(from: row)
            }
            count = width * height * 4
        }
        (self.width, self.height) = (width, height)
    }

    /// A picture in memory, `width` times `height` pixels of four bytes.
    public init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4)
        (self.width, self.height, self.bytes) = (width, height, bytes)
    }

    /// The most that any byte differs from the one in the same place of a frame of the same size.
    public func largestDifference(from other: FramePixels) -> Int {
        precondition(width == other.width && height == other.height)
        return Int(vDSP.maximumMagnitude(vDSP.subtract(values(from: 0, by: 1), other.values(from: 0, by: 1))))
    }

    /// How many pixels have their blue, green and red all in these ranges.
    public func count(blue: ClosedRange<Int>, green: ClosedRange<Int>, red: ClosedRange<Int>) -> Int {
        count(blue, green, red)
    }

    /// How many pixels have their first three bytes in these ranges, in some of the columns.
    public func count(
        _ first: ClosedRange<Int>, _ second: ClosedRange<Int>, _ third: ClosedRange<Int>,
        in columns: Range<Int> = 0..<Int.max
    ) -> Int {
        let wanted = columns.clamped(to: 0..<width)
        guard wanted.count == width else {
            guard !wanted.isEmpty else { return 0 }
            var part: [UInt8] = []
            part.reserveCapacity(wanted.count * height * 4)
            for row in 0..<height {
                let start = row * width
                part.append(contentsOf: bytes[(start + wanted.lowerBound) * 4..<(start + wanted.upperBound) * 4])
            }
            return FramePixels(width: wanted.count, height: height, bytes: part).count(first, second, third)
        }
        // How far outside its range a colour is. Zero or less is inside.
        let outside = [first, second, third].enumerated().map { channel, range in
            let middle = Float(range.lowerBound + range.upperBound) / 2
            let fromTheMiddle = vDSP.absolute(vDSP.add(-middle, values(from: channel, by: 4)))
            return vDSP.add(-Float(range.upperBound - range.lowerBound) / 2, fromTheMiddle)
        }
        let furthest = vDSP.maximum(vDSP.maximum(outside[0], outside[1]), outside[2])
        // 1 for each pixel inside, -1 for each of the others.
        let marks = vDSP.threshold(vDSP.negative(furthest), to: 0, with: .signedConstant(1))
        return (marks.count + Int(vDSP.sum(marks))) / 2
    }

    private func values(from first: Int, by step: Int) -> [Float] {
        let count = bytes.count / step
        return [Float](unsafeUninitializedCapacity: count) { values, made in
            bytes.withUnsafeBufferPointer { bytes in
                if let start = bytes.baseAddress, let values = values.baseAddress {
                    vDSP_vfltu8(start + first, step, values, 1, vDSP_Length(count))
                }
            }
            made = count
        }
    }
}

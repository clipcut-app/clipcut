import ClipCutDesign
import ClipCutTestSupport
import CoreGraphics
import SwiftUI
import Testing

/// A view drawn off screen, as sRGB pixels at one pixel a point.
struct Picture {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    @MainActor init(of view: some View) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        (self.width, self.height, self.bytes) = (width, height, bytes)
    }

    /// How many pixels are within a few steps of a colour, from `left` on.
    func count(_ colour: DesignColor, from left: Int = 0) -> Int {
        count(colour, in: left..<Int.max)
    }

    /// The same in some of the columns.
    func count(_ colour: DesignColor, in columns: Range<Int>) -> Int {
        let near = [colour.red, colour.green, colour.blue].map { Int($0) - 8...Int($0) + 8 }
        return FramePixels(width: width, height: height, bytes: bytes).count(near[0], near[1], near[2], in: columns)
    }

    /// The smallest box round the pixels that are not the same in `other`, which has the same size.
    func box(whereItDiffersFrom other: Picture) -> CGRect {
        // A whole row is compared at once, so the many that are the same cost next to nothing.
        let rows = (0..<height).filter { y in
            let row = y * width * 4..<(y + 1) * width * 4
            return bytes[row] != other.bytes[row]
        }
        return box(in: rows) { at in bytes[at..<at + 4] != other.bytes[at..<at + 4] }
    }

    /// The smallest box round what is drawn on a plain colour, in some of the columns.
    func box(whereItIsNot colour: DesignColor, in columns: Range<Int>) -> CGRect {
        box(in: Array(0..<height)) { at in
            let x = at / 4 % width
            return columns.contains(x) && !pixel(x, at / 4 / width, colour).isColour
        }
    }

    private func box(in rows: [Int], where isIn: (Int) -> Bool) -> CGRect {
        var box = CGRect.null
        for y in rows {
            for x in 0..<width where isIn((y * width + x) * 4) {
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return box
    }

    /// How bright a pixel is, from 0 to 255, and whether it is within a few steps of `colour`.
    func pixel(_ x: Int, _ y: Int, _ colour: DesignColor) -> (light: Int, isColour: Bool) {
        let at = (y * width + x) * 4
        let (red, green, blue) = (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
        let isNear =
            abs(red - Int(colour.red)) <= 8 && abs(green - Int(colour.green)) <= 8 && abs(blue - Int(colour.blue)) <= 8
        return ((red * 3 + green * 6 + blue) / 10, isNear)
    }
}

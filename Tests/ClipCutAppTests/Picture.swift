import ClipCutDesign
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
        var count = 0
        for pixel in stride(from: 0, to: bytes.count, by: 4) where pixel / 4 % width >= left {
            let near =
                abs(Int(bytes[pixel]) - Int(colour.red)) <= 8 && abs(Int(bytes[pixel + 1]) - Int(colour.green)) <= 8
                && abs(Int(bytes[pixel + 2]) - Int(colour.blue)) <= 8
            if near { count += 1 }
        }
        return count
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

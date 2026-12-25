import CoreGraphics
import Foundation
import ImageIO

@testable import ClipCutRender

/// An opaque picture as RGBA bytes, top row first, for comparing a rendered frame with
/// a PNG under `Goldens`. Alpha is not kept: every pixel is stored fully opaque.
struct GoldenImage: Equatable {
    let width: Int
    let height: Int
    private(set) var pixels: [UInt8]

    enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        case unwritable(String)

        var description: String {
            switch self {
            case .unreadable(let name): "could not read \(name) as a picture"
            case .unwritable(let name): "could not write \(name)"
            }
        }
    }

    /// Colours further apart than this count as different. It is a CIELAB distance
    /// (ΔE 1976), where about 2.3 is the smallest difference people notice side by side.
    /// One stored level in every channel, which GPUs can disagree on, stays under it;
    /// two levels do not for dark colours.
    static let threshold = 2.0

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
        for offset in stride(from: 3, to: self.pixels.count, by: 4) {
            self.pixels[offset] = 255
        }
    }

    subscript(x: Int, y: Int) -> [UInt8] {
        get { Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 3]) }
        set { pixels.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 3, with: newValue.prefix(3)) }
    }

    // MARK: PNG files

    private static func colorSpace() -> CGColorSpace { CGColorSpace(name: CGColorSpace.sRGB)! }

    init(contentsOf url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure.unreadable(url.lastPathComponent) }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            // The same colour space as the file, so the bytes are copied, not converted.
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: Self.colorSpace(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn, width > 0, height > 0 else { throw Failure.unreadable(url.lastPathComponent) }
        self.init(width: width, height: height, pixels: pixels)
    }

    func write(to url: URL) throws {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: Self.colorSpace(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw Failure.unwritable(url.lastPathComponent) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unwritable(url.lastPathComponent) }
    }

    // MARK: Comparing

    struct Comparison {
        /// How many pixels are further from the expected colour than the threshold.
        var differentPixels = 0
        /// The largest distance, and the pixel it is at.
        var worst = 0.0
        var worstX = 0
        var worstY = 0
        /// The expected picture in pale grey, with every different pixel in red.
        var diff: GoldenImage
    }

    /// Compares every pixel with `expected`. `nil` if the sizes differ.
    func compare(to expected: GoldenImage, threshold: Double = GoldenImage.threshold) -> Comparison? {
        guard width == expected.width, height == expected.height else { return nil }
        var result = Comparison(diff: expected)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let wanted = Self.lab(expected.pixels[offset], expected.pixels[offset + 1], expected.pixels[offset + 2])
                var distance = 0.0
                if pixels[offset..<offset + 3] != expected.pixels[offset..<offset + 3] {
                    let drawn = Self.lab(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                    distance =
                        ((drawn.l - wanted.l) * (drawn.l - wanted.l)
                        + (drawn.a - wanted.a) * (drawn.a - wanted.a)
                        + (drawn.b - wanted.b) * (drawn.b - wanted.b)).squareRoot()
                }
                if distance > result.worst {
                    (result.worst, result.worstX, result.worstY) = (distance, x, y)
                }
                if distance > threshold {
                    result.differentPixels += 1
                    result.diff[x, y] = [255, 0, 80]
                } else {
                    let grey = UInt8(160 + wanted.l * 0.9)
                    result.diff[x, y] = [grey, grey, grey]
                }
            }
        }
        return result
    }

    private static let linear: [Double] = (0...255).map { Oklab.linear(UInt8($0)) }

    /// CIELAB, with a D65 white, for one stored sRGB colour. Lightness runs 0 to 100.
    static func lab(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> (l: Double, a: Double, b: Double) {
        let r = linear[Int(red)]
        let g = linear[Int(green)]
        let b = linear[Int(blue)]
        func curve(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let x = curve((0.412_456_4 * r + 0.357_576_1 * g + 0.180_437_5 * b) / 0.950_47)
        let y = curve(0.212_672_9 * r + 0.715_152_2 * g + 0.072_175_0 * b)
        let z = curve((0.019_333_9 * r + 0.119_192_0 * g + 0.950_304_1 * b) / 1.088_83)
        return (116 * y - 16, 500 * (x - y), 200 * (y - z))
    }
}

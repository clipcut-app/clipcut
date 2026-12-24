import AppKit
import ClipCutCore
import CoreText
import Metal
import Testing

@testable import ClipCutRender

/// Text as a Mac draws it on a screen, in a recording that is drawn smaller.
extension GPUTests.CompositorTests {
    /// Lines of 13 point system text, `scale` pixels to a point, each a pixel further right.
    private func makeTextPage(width: Int, height: Int, scale: Int, isDark: Bool) throws -> [UInt8] {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let paper = isDark ? 30.0 / 255 : 1
        context.setFillColor(CGColor(srgbRed: paper, green: paper, blue: paper, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let ink = isDark ? 1.0 : 0
        let text = NSAttributedString(
            string: String(repeating: "Small text in a window, 0123456789. ", count: 8),
            attributes: [
                .font: NSFont.systemFont(ofSize: CGFloat(13 * scale)),
                .foregroundColor: NSColor(srgbRed: ink, green: ink, blue: ink, alpha: 0.85),
            ])
        let line = CTLineCreateWithAttributedString(text)
        for row in 0..<height / (20 * scale) {
            context.textPosition = CGPoint(x: row, y: height - row * 20 * scale - 15 * scale)
            CTLineDraw(line, context)
        }
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
    }

    /// How far the text is from the page in lightness, on average over the picture.
    private func weight(_ pixels: [UInt8], isDark: Bool) -> Double {
        let lightness = (0...255).map { GoldenImage.lab(UInt8($0), UInt8($0), UInt8($0)).l }
        let page = lightness[isDark ? 30 : 255]
        let greys = stride(from: 0, to: pixels.count, by: 4)
        return greys.reduce(0.0) { $0 + abs(lightness[Int(pixels[$1])] - page) } / Double(pixels.count / 4)
    }

    /// A display of 2560 pixels that is not Retina, a 4K one and a 5K one, saved 1920 wide,
    /// each a quarter of its size here. Averaged as light, dark text would keep 0.8, 0.86 and
    /// 0.72 of its weight, and light text would have 1.22, 1.12 and 1.28.
    @Test(arguments: [false, true], [(width: 640, scale: 1), (width: 960, scale: 2), (width: 1280, scale: 2)])
    func smallTextKeepsItsWeightWhenShrunk(isDark: Bool, display: (width: Int, scale: Int)) throws {
        let height = display.width * 9 / 16
        let page = try makeTextPage(width: display.width, height: height, scale: display.scale, isDark: isDark)
        let project = makeProject(
            recordingWidth: display.width, recordingHeight: height, style: Style(padding: 0, cornerRadius: 0, shadow: 0)
        )
        let frame = try makeFrame(width: display.width, height: height, pixels: page)
        let image = try render(project, frame: frame, width: 480, height: 270)
        let kept = weight(image.pixels, isDark: isDark) / weight(page, isDark: isDark)
        #expect((0.92...1.09).contains(kept), "\(kept)")
    }
}

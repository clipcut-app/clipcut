import AppKit
import ClipCutCore
import CoreVideo
import Foundation
import Metal
import Testing
import VideoToolbox

@testable import ClipCutRender

/// Not for main. Draws screen text as a Mac does, shrinks it with the compositor, with Core
/// Graphics and with VideoToolbox, and writes the red channel of every picture.
extension GPUTests.CompositorTests {
    private static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp/probe")

    private func write(_ rgba: [UInt8], _ name: String, _ width: Int, _ height: Int) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let red = stride(from: 0, to: rgba.count, by: 4).map { rgba[$0] }
        try Data(red).write(to: Self.folder.appending(path: "\(name)_\(width)x\(height).raw"))
    }

    private func context(_ width: Int, _ height: Int) throws -> CGContext {
        try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    }

    private func pixels(_ context: CGContext) -> [UInt8] {
        let count = context.width * context.height * 4
        return Array(UnsafeRawBufferPointer(start: context.data!, count: count))
    }

    /// A page of 13 point system text and 12 point Menlo, each line a little further right.
    private func page(dark: Bool, scale: CGFloat) throws -> CGContext {
        let width = 2560
        let height = 1440
        let context = try context(width, height)
        let paper: CGFloat = dark ? 0x1E / 255.0 : 1
        let ink: CGFloat = dark ? 1 : 0
        context.setFillColor(CGColor(srgbRed: paper, green: paper, blue: paper, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let fonts = [
            NSFont.systemFont(ofSize: 13 * scale), NSFont(name: "Menlo", size: 12 * scale) ?? .systemFont(ofSize: 12),
        ]
        let step = Int(20 * scale)
        for row in 0..<(height / step) {
            let text = "illness will fill millions, the 1lI| quick brown fox jumps over it {let x = y;} "
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: String(repeating: text, count: 5),
                    attributes: [
                        .font: fonts[(row / 2) % 2],
                        .foregroundColor: NSColor(srgbRed: ink, green: ink, blue: ink, alpha: 0.85),
                    ]))
            context.textPosition = CGPoint(x: 8 + row % 7, y: height - row * step - Int(14 * scale))
            CTLineDraw(line, context)
        }
        return context
    }

    private func shrunkByCoreGraphics(_ image: CGImage, _ width: Int, _ height: Int) throws -> [UInt8] {
        let small = try context(width, height)
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels(small)
    }

    private func buffer(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made)
        return try #require(made)
    }

    /// What system software uses to save a movie at another size.
    private func shrunkByVideoToolbox(_ source: [UInt8], _ from: (Int, Int), _ to: (Int, Int)) throws -> [UInt8] {
        let big = try buffer(from.0, from.1)
        let small = try buffer(to.0, to.1)
        CVPixelBufferLockBaseAddress(big, [])
        source.withUnsafeBytes { bytes in
            for y in 0..<from.1 {
                CVPixelBufferGetBaseAddress(big)!.advanced(by: y * CVPixelBufferGetBytesPerRow(big))
                    .copyMemory(from: bytes.baseAddress!.advanced(by: y * from.0 * 4), byteCount: from.0 * 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(big, [])
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        let transfer = try #require(session)
        let status = VTPixelTransferSessionTransferImage(transfer, from: big, to: small)
        try #require(status == noErr)
        CVPixelBufferLockBaseAddress(small, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        var result: [UInt8] = []
        for y in 0..<to.1 {
            let row = CVPixelBufferGetBaseAddress(small)!.advanced(by: y * CVPixelBufferGetBytesPerRow(small))
            result += UnsafeRawBufferPointer(start: row, count: to.0 * 4)
        }
        return result
    }

    private func writeColour(_ rgba: [UInt8], _ name: String, _ width: Int, _ height: Int) throws {
        let rgb = (0..<rgba.count / 4 * 3).map { rgba[$0 / 3 * 4 + $0 % 3] }
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try Data(rgb).write(to: Self.folder.appending(path: "\(name)_\(width)x\(height).rgb"))
    }

    /// Links on white, code on a dark page, coloured text on strong colours, and patterns.
    private func colourPage(scale: CGFloat) throws -> CGContext {
        let context = try context(2560, 1440)
        func colour(_ hex: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
                alpha: 1)
        }
        let lines: [(ink: Int, paper: Int, text: String)] = [
            (0x0066CC, 0xFFFFFF, "A link in a page, https://example.com/illness"),
            (0xD70015, 0xFFFFFF, "An error in red: the file will not fill"),
            (0x98C379, 0x1E1E1E, "let green = \"a string in code, 1lI|\""),
            (0xD19A66, 0x1E1E1E, "let orange = 0123456789 + 11111"),
            (0x7F848E, 0x1E1E1E, "// grey: a comment in the code, illness"),
            (0xFFFFFF, 0x0A64FF, "White on a blue button, will fill"),
            (0xFF0000, 0x0000FF, "Red on blue, will fill millions"),
            (0x00A000, 0xFF0000, "Green on red, will fill millions"),
        ]
        let step = Int(20 * scale)
        for (row, line) in lines.enumerated() {
            context.setFillColor(colour(line.paper).cgColor)
            context.fill(CGRect(x: 0, y: 1440 - (row + 1) * step, width: 2560, height: step))
            let font =
                row == 2 || row == 3 || row == 4
                ? NSFont(name: "Menlo", size: 12 * scale)! : NSFont.systemFont(ofSize: 13 * scale)
            let made = CTLineCreateWithAttributedString(
                NSAttributedString(string: line.text, attributes: [.font: font, .foregroundColor: colour(line.ink)]))
            context.textPosition = CGPoint(x: 8, y: 1440 - row * step - Int(14 * scale))
            CTLineDraw(made, context)
        }
        // From the left: a checkerboard of single pixels, flat grey, single lines, flat grey.
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in lines.count * step..<(lines.count * step + 160) {
            for x in 0..<960 {
                let value: UInt8 =
                    switch x / 240 {
                    case 0: (x + y) % 2 == 0 ? 255 : 0
                    case 2: y % 2 == 0 ? 255 : 0
                    default: 128
                    }
                for channel in 0..<3 { bytes[y * context.bytesPerRow + x * 4 + channel] = value }
            }
        }
        return context
    }

    @Test(arguments: [1.0, 2.0])
    func smallTextInColour(scale: Double) throws {
        let page = try colourPage(scale: scale)
        let picture = try #require(page.makeImage())
        let name = "colour\(Int(scale))"
        try writeColour(pixels(page), "\(name)-source", 2560, 1440)
        for (width, height) in [(1280, 720), (1920, 1080), (2560, 1440)] {
            let part = try #require(picture.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)))
            let copy = try context(width, height)
            copy.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = pixels(copy)
            let project = makeProject(
                recordingWidth: width, recordingHeight: height,
                style: Style(background: .solid(teal), padding: 0, cornerRadius: 0, shadow: 0))
            let ours = try render(
                project, frame: makeFrame(width: width, height: height, pixels: bytes), width: 960, height: 540)
            try writeColour(ours.pixels, "\(name)-\(width)-clipcut", 960, 540)
            try writeColour(
                shrunkByVideoToolbox(bytes, (width, height), (960, 540)), "\(name)-\(width)-videotoolbox", 960, 540)
        }
    }

    @Test(arguments: [false, true], [1.0, 2.0])
    func smallText(dark: Bool, scale: Double) throws {
        let name = "\(dark ? "dark" : "light")\(Int(scale))"
        let page = try page(dark: dark, scale: scale)
        let picture = try #require(page.makeImage())
        try write(pixels(page), "\(name)-source", 2560, 1440)
        let style = Style(background: .solid(teal), padding: 0, cornerRadius: 0, shadow: 0)
        let sizes = [
            (1056, 594), (1152, 648), (1280, 720), (1344, 756), (1440, 810), (1600, 900), (1728, 972), (1824, 1026),
            (1920, 1080), (2560, 1440),
        ]
        for (width, height) in sizes {
            let part = try #require(picture.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)))
            let copy = try context(width, height)
            copy.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = pixels(copy)
            let frame = try makeFrame(width: width, height: height, pixels: bytes)
            let project = makeProject(recordingWidth: width, recordingHeight: height, style: style)
            let ours = try render(project, frame: frame, width: 960, height: 540)
            try write(ours.pixels, "\(name)-\(width)-clipcut", 960, 540)
            guard [1280, 1920, 2560].contains(width) else { continue }
            try write(shrunkByCoreGraphics(part, 960, 540), "\(name)-\(width)-coregraphics", 960, 540)
            try write(
                shrunkByVideoToolbox(bytes, (width, height), (960, 540)), "\(name)-\(width)-videotoolbox", 960, 540)

            // Every frame of a zoom to twice the size, as the exporter draws it.
            guard width != 2560 else { continue }
            var zooming = project
            zooming.zoom = ZoomSettings(isEnabled: true, regions: [zoomRegion(1000, 5000)])
            let plan = CompositionPlan(project: zooming)
            var strip: [UInt8] = []
            for index in 0..<72 {
                let time = MediaTime.milliseconds(900) + MediaTime(nanoseconds: Int64(index) * 1_000_000_000 / 60)
                let view = plan.view(atOutput: time)
                print("PROBE view \(name) \(width) \(index) \(view)")
                let drawn = try render(
                    plan, frame: frame, into: compositor.makeTarget(width: 960, height: 540), at: time)
                for y in 380..<470 { strip += drawn.pixels[(y * 960 + 160) * 4..<(y * 960 + 400) * 4] }
            }
            try write(strip, "\(name)-\(width)-zoom", 240, 90 * 72)
        }
    }
}

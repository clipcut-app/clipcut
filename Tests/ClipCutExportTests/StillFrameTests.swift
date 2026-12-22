import ClipCutCapture
import ClipCutCore
import CoreVideo
import Foundation
import ImageIO
import Testing

@testable import ClipCutExport

extension ExporterTests {
    /// The picture's pixels, as the exporter's own buffers hold them.
    private func buffer(of still: StillFrame) throws -> CVPixelBuffer {
        let source = try #require(CGImageSourceCreateWithURL(still.url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == still.width && image.height == still.height)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    @Test func aStillIsTheFrameTheVideoShowsAtThatTime() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            recording.project.style = bare
            // Frame n is shown from n/30 s. Frames 6 to 14 and 30 to 38 are kept.
            recording.project.timeline.trim = TimeRange(start: seconds(0.2), end: seconds(1.3))
            recording.project.timeline.cuts = [
                Timeline.Cut(id: "cut-1", range: TimeRange(start: seconds(0.5), end: seconds(1)))
            ]
            let movies = try destination(in: folder)
            // The last time is past the end of the 0.6 s that are left.
            for (time, expected) in [(0, 6), (0.29, 14), (0.3, 30), (0.45, 34), (9, 38)] {
                let still = try await Exporter.saveStill(
                    of: recording.project, in: recording.package, at: seconds(time), toFolder: movies, name: "still")
                #expect(still.width == 320 && still.height == 180)
                let number = SyntheticPattern.frameNumber(in: try buffer(of: still))
                #expect(number == expected, "at \(time) s")
            }
            #expect(
                try names(in: movies) == ["still-2.png", "still-3.png", "still-4.png", "still-5.png", "still.png"])
        }
    }

    @Test func aStillFitsInsideTheSize() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 2, rate: 30)
            recording.project.style = Style(
                background: .solid(RGBAColor(red: 255, green: 0, blue: 0)), padding: 0.1, cornerRadius: 0,
                shadow: 0)
            let still = try await Exporter.saveStill(
                of: recording.project, in: recording.package, at: .zero, toFolder: folder, name: "small",
                settings: ExportSettings(maxWidth: 160, maxHeight: 160))
            #expect(still.width == 160 && still.height == 90)
            let pixels = try #require(SyntheticPattern.pixels(of: try buffer(of: still)))
            // Blue, green, red: the corner has the background's colour.
            #expect(pixels[0] <= 1 && pixels[1] <= 1 && pixels[2] >= 254)
        }
    }
}

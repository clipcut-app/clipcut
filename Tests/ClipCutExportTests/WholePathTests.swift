import AVFoundation
import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutExport

/// The way from a recording to a saved MP4, as a user goes it: record, edit, save.
///
/// What each saved frame must show is worked out here from the pattern the made-up source
/// draws and the numbers in the edits, with none of the code that draws or exports, so a
/// mistake anywhere on the way shows.
extension ExporterTests {
    @Test func aRecordingIsEditedAndSaved() async throws {
        try await withTemporaryFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            // Ten seconds. The pointer rests in two places, the second one inside the zoom.
            let source = try SyntheticCaptureSource(
                .init(
                    width: 320, height: 180, framesPerSecond: 30, frameCount: 300,
                    pointerEvents: [
                        InputEvent(time: .zero, kind: .move(x: 200, y: 100)),
                        InputEvent(time: .milliseconds(7000), kind: .move(x: 240, y: 60)),
                    ]))
            let recorded = try await Recorder.record(source, to: package, settings: .init(dropsFramesWhenBusy: false))
            try #require(recorded.writtenFrames == 300)

            var project = try ProjectFile.load(package: package)
            let teal = RGBAColor(red: 0x1E, green: 0x6B, blue: 0x5C)
            for edit: EditCommand in [
                .trim(TimeRange(start: .milliseconds(1000), end: .milliseconds(9000))),
                .cut(TimeRange(start: .milliseconds(3000), end: .milliseconds(5000))),
                .setBackground(.solid(teal)), .setPadding(0.1), .setCornerRadius(0.05), .setShadow(0),
                .addZoom(
                    range: TimeRange(start: .milliseconds(6500), end: .milliseconds(8500)), scale: 2,
                    focus: NormalizedPoint(x: 0.75, y: 0.25)),
                .setZoomEnabled(true),
            ] {
                project = try project.applying(edit)
            }
            try ProjectFile.save(project, package: package)

            let movies = try destination(in: folder)
            let result = try await Exporter.export(
                ProjectFile.load(package: package), in: package, toFolder: movies, name: "demo")
            #expect(try names(in: movies) == ["demo.mp4"])
            // Eight seconds are inside the trim, and two of them are cut.
            #expect(result.frameCount == 180 && result.duration == .milliseconds(6000))

            let saved = try await open(result.url)
            #expect(saved.codec == kCMVideoCodecType_H264)
            #expect(saved.width == 320 && saved.height == 180)
            #expect(abs(saved.seconds - 6) < 1.0 / 30)
            try #require(saved.frames.count == 180)

            // 1 s to 3 s of the recording, then from 5 s. The zoom begins at 6.5 s, 105 frames
            // in, is all the way in from 7.1 s to 8.5 s, and has all but let go of the last
            // two frames.
            func numbers(_ frames: Range<Int>, isZoomed: Bool = false) -> [Int?] {
                saved.frames[frames].map { ExpectedFrame.number(in: $0, isZoomed: isZoomed) }
            }
            #expect(numbers(0..<60) == Array(30..<90))
            #expect(numbers(60..<105) == Array(150..<195))
            #expect(numbers(123..<166, isZoomed: true) == Array(213..<256))
            #expect(numbers(178..<180) == [268, 269])

            // The first frame, the first after the cut, and one with the zoom all the way in.
            for (index, pointer, isZoomed) in [
                (0, (200, 100), false), (60, (200, 100), false), (135, (240, 60), true),
            ] {
                let expected = ExpectedFrame(
                    background: teal, number: 30 + index + (index < 60 ? 0 : 60), isZoomed: isZoomed, pointer: pointer)
                let found = expected.compare(with: saved.frames[index])
                // Compression changes a colour a little, never this much.
                #expect(found.worst <= 24, "frame \(index): \(found)")
                #expect(found.average <= 6, "frame \(index): \(found)")
                // The arrow is black and white, and the picture under it is neither.
                #expect(found.changedByTheCursor >= 40, "frame \(index): \(found)")
            }
        }
    }
}

/// A 320 x 180 frame of the pattern with a tenth of the height as padding: the recording is
/// drawn at 0.8 of its size, with its top left at (32, 18).
private struct ExpectedFrame {
    let background: RGBAColor
    /// The number drawn in the band across the top of the recording.
    let number: Int
    /// Twice the size, with the upper right quarter of the recording in view. It has the
    /// band's last 16 cells, which are enough for these numbers.
    let isZoomed: Bool
    /// In pixels of the recording.
    let pointer: (x: Int, y: Int)

    private static let (left, top, width, height) = (32, 18, 256, 144)
    /// How far down the drawn recording the band reaches: 22 of 180 pixels.
    private static let band = 22 * 0.8

    struct Found {
        /// The largest difference in one colour channel, of 255, and where it is.
        var worst = 0
        var at = (x: 0, y: 0)
        var average = 0.0
        /// How many of the pixels beside the pointer are nothing like the picture under them.
        var changedByTheCursor = 0
    }

    /// The number in the band, if every cell in view is black or white.
    static func number(in frame: ExporterTests.ExportedFrame, isZoomed: Bool) -> Int? {
        let cell = isZoomed ? 16 : 8
        var number = 0
        for place in 0..<(width / cell) {
            let pixel = frame.pixel(x: left + place * cell + cell / 2, y: top + cell)
            let level = pixel.prefix(3).reduce(0) { $0 + Int($1) } / 3
            guard level < 80 || level > 175 else { return nil }
            number = number << 1 | (level > 175 ? 1 : 0)
        }
        return number
    }

    /// Compares every pixel whose colour the edits settle. Left out are three pixels on
    /// each side of an edge, where compression mixes colours, and the rounded corners,
    /// which the golden frames of the render tests cover.
    func compare(with frame: ExporterTests.ExportedFrame) -> Found {
        var found = Found()
        var (total, count) = (0, 0)
        let tip = place(of: pointer)
        // Room for the system's arrow, whose size is macOS's to choose: 6 points before its
        // tip and 40 after it. A point is 2 pixels of the recording.
        let point = isZoomed ? 3.2 : 1.6
        let arrow = (-6 * point)...(40 * point)
        for y in 0..<180 {
            for x in 0..<320 {
                guard let wanted = color(x: x, y: y) else { continue }
                let pixel = frame.pixel(x: x, y: y)
                let difference = (0..<3).map { abs(Int(pixel[$0]) - Int(wanted[$0])) }.max() ?? 0
                let (right, below) = (Double(x) - tip.x, Double(y) - tip.y)
                if arrow.contains(right), arrow.contains(below) {
                    if difference > 60 { found.changedByTheCursor += 1 }
                    continue
                }
                total += difference
                count += 1
                if difference > found.worst { (found.worst, found.at) = (difference, (x, y)) }
            }
        }
        found.average = Double(total) / Double(max(count, 1))
        return found
    }

    /// Where a pixel of the recording is drawn.
    private func place(of point: (x: Int, y: Int)) -> (x: Double, y: Double) {
        let (x, y) = (Double(point.x) * 0.8, Double(point.y) * 0.8)
        let (left, top) = (Double(Self.left), Double(Self.top))
        return isZoomed ? (left + (x - 128) * 2, top + y * 2) : (left + x, top + y)
    }

    /// A pixel's blue, green and red, or `nil` where they are not compared.
    private func color(x: Int, y: Int) -> [UInt8]? {
        let (across, down) = (x - Self.left, y - Self.top)
        // How far inside the recording's rectangle the pixel is, from its nearest edges.
        let inside = (x: min(across, Self.width - 1 - across), y: min(down, Self.height - 1 - down))
        if min(inside.x, inside.y) < -3 { return [background.blue, background.green, background.red] }
        // The corners are rounded by 9 pixels.
        guard min(inside.x, inside.y) >= 3, max(inside.x, inside.y) >= 12 else { return nil }
        let belowBand = Double(down) - Self.band * (isZoomed ? 2 : 1)
        guard abs(belowBand) >= 3 else { return nil }
        if belowBand < 0 { return bandColor(across: across) }
        let drawn = isZoomed ? (x: 128 + Double(across) / 2, y: Double(down) / 2) : (x: Double(across), y: Double(down))
        return SyntheticPattern.backgroundColor(
            x: Int(drawn.x / 0.8), y: Int(drawn.y / 0.8), width: 320, height: 180)
    }

    /// Black or white, by the number. The zoom has to be right to a few parts in a hundred
    /// for these edges to be where they are. Without it the cells are too small to compare,
    /// and `number(in:isZoomed:)` reads them.
    private func bandColor(across: Int) -> [UInt8]? {
        guard isZoomed, (3..<13).contains(across % 16) else { return nil }
        return [UInt8](repeating: number >> (15 - across / 16) & 1 == 1 ? 255 : 0, count: 3)
    }
}

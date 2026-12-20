import ClipCutCore
import ClipCutDesign
import CoreGraphics
import SwiftUI
import Testing

@testable import ClipCutApp

/// Draws the strip off screen and looks for its parts by their colours. How it looks is
/// for a person to judge; this checks that each part is drawn at all and nothing traps.
@MainActor @Suite struct TimelineDrawingTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }
    func cut(_ id: String, _ start: Double, _ end: Double) -> Timeline.Cut {
        Timeline.Cut(id: id, range: range(start, end))
    }

    /// The strip 1400 pt wide, as sRGB pixels at one pixel a point.
    struct Picture {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        /// How many pixels are within a few steps of a colour.
        func count(_ colour: DesignColor) -> Int {
            var count = 0
            for pixel in stride(from: 0, to: bytes.count, by: 4) {
                let near =
                    abs(Int(bytes[pixel]) - Int(colour.red)) <= 8 && abs(Int(bytes[pixel + 1]) - Int(colour.green)) <= 8
                    && abs(Int(bytes[pixel + 2]) - Int(colour.blue)) <= 8
                if near { count += 1 }
            }
            return count
        }
    }

    func draw(_ film: TimelineFilm, mark: TimelineMark? = nil, chosen: String? = nil) throws -> Picture {
        let strip = 1400.0
        let drawing = TimelineDrawing(
            film: film, scale: TimelineScale(fitting: film, in: strip), mark: mark, selectedSplice: chosen,
            frameAspect: 16.0 / 9
        )
        .padding(.horizontal, TimelineDrawing.bleed)
        .frame(width: strip + 2 * TimelineDrawing.bleed, height: 180)
        .background(Color(Palette.bench200))
        let renderer = ImageRenderer(content: drawing)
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
        return Picture(width: width, height: height, bytes: bytes)
    }

    @Test func aPlainFilmHasItsFilmHandlesAndNothingElse() throws {
        let picture = try draw(TimelineFilm(Timeline(sourceDuration: seconds(42))))
        #expect(picture.width == 1424)
        #expect(picture.height == 180)
        // The film is 1400 × 76 pt less its perforations and frame places; the handles are 8 × 84 each.
        #expect(picture.count(Palette.bench400) > 20_000)
        #expect(picture.count(Palette.acetate800) > 1000)
        #expect(picture.count(Palette.splice) == 0)
        #expect(picture.count(Palette.marker) == 0)
    }

    @Test func cutsTrimsAndAMarkAreAllDrawn() throws {
        // A cut right at the left handle, one in the middle, and a mark that ends at the right handle.
        let timeline = Timeline(
            sourceDuration: seconds(42), trim: range(2, 40), cuts: [cut("cut-1", 2, 6), cut("cut-2", 20, 24.2)])
        let film = TimelineFilm(timeline)
        #expect(film.splices.count == 2)
        let plain = try draw(film)
        // Two splice lines and four labels in splice red, and no marker yellow.
        #expect(plain.count(Palette.splice) > 100)
        #expect(plain.count(Palette.marker) == 0)

        let mark = TimelineMark(start: film.end - seconds(0.5), end: film.end)
        let marked = try draw(film, mark: mark, chosen: film.splices.first?.id)
        // The mark's box and tag, and the box round the chosen splice's label.
        #expect(marked.count(Palette.marker) > 300)
        #expect(marked.count(Palette.splice) > 100)
    }

    @Test func aMarkTooNarrowForABoxIsStillSeen() throws {
        // An hour fitted to 1400 pt: five seconds are under 2 pt wide.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(3600)))
        let mark = TimelineMark(start: seconds(1800), end: seconds(1805))
        let picture = try draw(film, mark: mark)
        // A bar 5 pt wide down the film, and the tag above it.
        #expect(picture.count(Palette.marker) > 400)
    }

    @Test func aFilmWithAsManyCutsAsAProjectHoldsDraws() throws {
        // Ten thousand cuts, one every 4 s: seven splices to a point of the strip.
        let cuts = (0..<ProjectLimits.maxCuts).map { cut("cut-\($0 + 1)", Double($0) * 4 + 1, Double($0) * 4 + 2) }
        let film = TimelineFilm(Timeline(sourceDuration: seconds(40_000), cuts: cuts))
        #expect(film.splices.count == ProjectLimits.maxCuts)
        // Once to load fonts and the like, then timed as one step of a drag would be, next
        // to a film with no cuts for what the off-screen drawing costs by itself.
        _ = try draw(film)
        let plain = TimelineFilm(Timeline(sourceDuration: seconds(40_000)))
        let mark = TimelineMark(start: seconds(9000), end: seconds(12_000))
        var picture: Picture?
        let clock = ContinuousClock()
        let time = try clock.measure { picture = try draw(film, mark: mark, chosen: "cut-5000") }
        let plainTime = try clock.measure { _ = try draw(plain, mark: mark) }
        print("TimelineDrawing: \(ProjectLimits.maxCuts) cuts drawn in \(time), none in \(plainTime)")
        #expect(try #require(picture).count(Palette.splice) > 1000)
        #expect(try #require(picture).count(Palette.marker) > 300)
    }

    @Test func filmsWithNothingToShowDrawWithoutTrouble() throws {
        _ = try draw(TimelineFilm(Timeline(sourceDuration: .zero)))
        _ = try draw(TimelineFilm(Timeline(sourceDuration: seconds(0.2))))
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration, trim: range(3600, 7200)))
        #expect(try draw(day).count(Palette.acetate800) > 1000)
    }
}

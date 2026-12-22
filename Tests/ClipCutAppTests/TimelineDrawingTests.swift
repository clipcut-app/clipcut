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
                abs(red - Int(colour.red)) <= 8 && abs(green - Int(colour.green)) <= 8
                && abs(blue - Int(colour.blue)) <= 8
            return ((red * 3 + green * 6 + blue) / 10, isNear)
        }
    }

    func draw(
        _ film: TimelineFilm, mark: TimelineMark? = nil, chosen: String? = nil,
        frames: [MediaTime: CGImage] = [:], from: MediaTime? = nil
    ) throws -> Picture {
        let strip = 1400.0
        let drawing = TimelineDrawing(
            film: film, scale: TimelineScale(fitting: film, in: strip), mark: mark, selectedSplice: chosen,
            frameAspect: 16.0 / 9,
            frames: Dictionary(
                uniqueKeysWithValues: frames.map {
                    ($0, FilmPicture(image: $1, from: from ?? $0, earliest: from ?? $0))
                })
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

    @Test func aMarkHasDarkLinesOnBothSidesOverAWhitePicture() throws {
        // 40 pt a second: the mark's box is from 400 to 800 pt, over white frames.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(35)))
        let places = FilmFrameLayout.places(
            on: film, scale: TimelineScale(fitting: film, in: 1400), frameWidth: 42 * 16.0 / 9, from: -12, to: 1412)
        let white = try frame(width: 149, DesignColor(hex: 0xFFFFFF))
        let frames = Dictionary(places.map { ($0.moment, white) }) { first, _ in first }
        let bleed = Int(TimelineDrawing.bleed)
        let box = try draw(film, mark: TimelineMark(start: seconds(10), end: seconds(20)), frames: frames)
        // The strip is as tall as its parts and centred, so the row is found by its white.
        let row = try #require((60..<120).first { box.pixel(bleed + 390, $0, Palette.marker).light > 250 }) + 10
        #expect(box.pixel(bleed + 399, row, Palette.markerInk).isColour)
        #expect(box.pixel(bleed + 401, row, Palette.marker).isColour)
        #expect(box.pixel(bleed + 403, row, Palette.marker).light < 170)
        #expect(box.pixel(bleed + 405, row, Palette.marker).light > 220)
        #expect(box.pixel(bleed + 796, row, Palette.marker).light < 170)
        #expect(box.pixel(bleed + 798, row, Palette.marker).isColour)
        #expect(box.pixel(bleed + 800, row, Palette.markerInk).isColour)

        // 0.1 s is 4 pt, too narrow for a box: a bar from 399.5 to 404.5 pt.
        let bar = try draw(film, mark: TimelineMark(start: seconds(10), end: seconds(10.1)), frames: frames)
        #expect(bar.pixel(bleed + 402, row, Palette.marker).isColour)
        #expect(bar.pixel(bleed + 399, row, Palette.marker).light < 170)
        #expect(bar.pixel(bleed + 404, row, Palette.marker).light < 170)
        #expect(bar.pixel(bleed + 397, row, Palette.marker).light > 250)
        #expect(bar.pixel(bleed + 407, row, Palette.marker).light > 250)
    }

    /// A frame `width` pixels wide and 84 tall in one colour, with a quarter at each end in
    /// the splice's red when `ends` is set.
    func frame(width: Int, _ colour: DesignColor = Palette.marker, ends: Bool = false) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: 84, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func fill(_ colour: DesignColor, from: Int, to: Int) {
            context.setFillColor(
                red: Double(colour.red) / 255, green: Double(colour.green) / 255, blue: Double(colour.blue) / 255,
                alpha: 1)
            context.fill(CGRect(x: from, y: 0, width: to - from, height: 84))
        }
        fill(colour, from: 0, to: width)
        if ends {
            fill(Palette.splice, from: 0, to: width / 4)
            fill(Palette.splice, from: width - width / 4, to: width)
        }
        return try #require(context.makeImage())
    }

    @Test func framesFillTheirPlacesAndEndWhereAPieceOfFilmDoes() throws {
        // 10 to 14 s is cut, so the first piece ends part of the way through a place.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(46), cuts: [cut("cut-1", 10, 14)]))
        let places = FilmFrameLayout.places(
            on: film, scale: TimelineScale(fitting: film, in: 1400), frameWidth: 42 * 16.0 / 9, from: -12, to: 1412)
        #expect(places.count == 20)
        let area = places.reduce(0) { $0 + $1.width * 42 }
        let empty = try draw(film)
        #expect(empty.count(Palette.marker) == 0)

        // Every frame is read: each place is filled, to its edges and no further.
        let whole = try frame(width: 149)
        let read = try draw(film, frames: Dictionary(places.map { ($0.moment, whole) }) { first, _ in first })
        let filled = Double(read.count(Palette.marker))
        #expect(filled > area * 0.94 && filled < area * 1.01, "\(filled) of \(area)")
        // As much of the empty tiles' colour goes as the frames cover.
        let uncovered = Double(empty.count(Palette.bench500) - read.count(Palette.bench500))
        #expect(uncovered > area * 0.94, "\(uncovered) of \(area)")

        // Only the first is read: the other places stay empty.
        let one = Double(try draw(film, frames: [places[0].moment: whole]).count(Palette.marker))
        #expect(one > 72 * 42 * 0.94 && one < 73 * 42 * 1.01, "\(one)")

        // A frame read for a moment between the second and third places stands in for both.
        let between = places[1].moment + seconds(0.3)
        #expect(between < places[2].moment)
        let near = Double(try draw(film, frames: [between: whole]).count(Palette.marker))
        #expect(near > 2 * 72 * 42 * 0.94 && near < 2 * 73 * 42 * 1.01, "\(near)")

        // Only the last before the splice is read. It ends with its place, and the first
        // place after the splice stays empty.
        let last = try #require(places.lastIndex { $0.moment < seconds(10) })
        #expect(places[last].width < 72 - 12)
        let cut = try draw(film, frames: [places[last].moment: whole])
        let splice = Int(TimelineDrawing.bleed + places[last].x + places[last].width) + 1
        #expect(cut.count(Palette.marker) > 0)
        #expect(cut.count(Palette.marker, from: splice) == 0)

        // Read while playing, from before the cut, for the first place after it: that place
        // and the ones it would stand in for stay empty until the new read.
        let after = places[last + 1].moment
        #expect(places[last + 1].uncutFrom == seconds(14))
        #expect(try draw(film, frames: [after: whole], from: seconds(13)).count(Palette.marker) == 0)
        #expect(try draw(film, frames: [after: whole], from: seconds(14)).count(Palette.marker) > 0)

        // A frame far wider than its place shows its middle, not all of itself squeezed.
        let wide = try draw(film, frames: [places[0].moment: try frame(width: 596, ends: true)])
        #expect(wide.count(Palette.splice) == empty.count(Palette.splice))
        #expect(wide.count(Palette.marker) > 72 * 42 * 94 / 100)
    }

    @Test func filmsWithNothingToShowDrawWithoutTrouble() throws {
        _ = try draw(TimelineFilm(Timeline(sourceDuration: .zero)))
        _ = try draw(TimelineFilm(Timeline(sourceDuration: seconds(0.2))))
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration, trim: range(3600, 7200)))
        #expect(try draw(day).count(Palette.acetate800) > 1000)
    }
}

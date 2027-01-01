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

    func draw(
        _ film: TimelineFilm, mark: TimelineMark? = nil, piece: TimelineMark? = nil, chosen: String? = nil,
        chosenSplit: String? = nil, newSplit: (id: String, length: Double)? = nil,
        frames: [MediaTime: CGImage] = [:], from: MediaTime? = nil, zooms: [FilmZoom] = [],
        chosenZoom: String? = nil
    ) throws -> Picture {
        let strip = 1400.0
        let drawing = TimelineDrawing(
            film: film, scale: TimelineScale(fitting: film, in: strip), mark: mark, piece: piece,
            selectedSplice: chosen, selectedSplit: chosenSplit, newSplit: newSplit?.id,
            newSplitLength: newSplit?.length ?? 1, frameAspect: 16.0 / 9,
            frames: Dictionary(
                uniqueKeysWithValues: frames.map {
                    ($0, FilmPicture(image: $1, from: from ?? $0, earliest: from ?? $0))
                })
        )
        .overlay { ZoomLaneDrawing(zooms: zooms, scale: TimelineScale(fitting: film, in: strip), selected: chosenZoom) }
        .padding(.horizontal, TimelineDrawing.bleed)
        .frame(width: strip + 2 * TimelineDrawing.bleed, height: 180)
        .background(Color(Palette.bench200))
        return try Picture(of: drawing)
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

    @Test func splitsAreWhiteLinesAndTheSelectedOneIsYellow() throws {
        func film(_ places: Double...) -> TimelineFilm {
            let splits = places.enumerated().map {
                Timeline.Split(id: "split-\($0.offset + 1)", time: seconds($0.element))
            }
            return TimelineFilm(Timeline(sourceDuration: seconds(42), splits: splits))
        }
        let none = try draw(film()).count(Palette.acetate800)
        let one = try draw(film(10)).count(Palette.acetate800) - none
        // A line 2.5 pt wide down 88 pt, less its soft edges. Nothing is red: nothing is gone.
        #expect(one > 80)
        let two = try draw(film(10, 20))
        #expect(two.count(Palette.acetate800) - none > one * 3 / 2)
        #expect(two.count(Palette.splice) == 0)
        #expect(two.count(Palette.marker) == 0)
        let chosen = try draw(film(10, 20), chosenSplit: "split-2")
        #expect(chosen.count(Palette.marker) > 80)
        #expect(chosen.count(Palette.acetate800) < two.count(Palette.acetate800))
        // A new one comes in from the top.
        #expect(try draw(film(10), newSplit: ("split-1", 0)).count(Palette.acetate800) == none)
        let half = try draw(film(10), newSplit: ("split-1", 0.5)).count(Palette.acetate800) - none
        #expect(half > one / 3 && half < one * 2 / 3)
    }

    @Test func aSelectedPieceHasABoxWithoutATintOrATag() throws {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42)))
        let span = TimelineMark(start: seconds(10), end: seconds(20))
        let plain = try draw(film)
        let piece = try draw(film, piece: span)
        let mark = try draw(film, mark: span)
        #expect(piece.count(Palette.marker) > 1000)
        #expect(mark.count(Palette.marker) > piece.count(Palette.marker) + 200)
        // Inside the box's lines, the film is as it was.
        let inside = (x: 352..<672, y: 40..<104)
        func pixels(_ picture: Picture) -> [UInt8] {
            inside.y.flatMap { y in
                picture.bytes[
                    (y * picture.width + inside.x.lowerBound) * 4..<(y * picture.width + inside.x.upperBound) * 4]
            }
        }
        let bare = pixels(plain)
        let (isBareInPiece, isBareInMark) = (pixels(piece) == bare, pixels(mark) == bare)
        #expect(isBareInPiece)
        #expect(!isBareInMark)
    }

    @Test func aNarrowPiecesBoxIsOverItsLines() throws {
        /// How much yellow there is round a piece this long, without the lines at its ends and with them.
        func yellow(_ length: Double) throws -> (bare: Int, lined: Int) {
            let piece = TimelineMark(start: seconds(10), end: seconds(10 + length))
            let splits = [piece.start, piece.end].enumerated().map {
                Timeline.Split(id: "split-\($0.offset + 1)", time: $0.element)
            }
            let bare = TimelineFilm(Timeline(sourceDuration: seconds(42)))
            let lined = TimelineFilm(Timeline(sourceDuration: seconds(42), splits: splits))
            return (
                try draw(bare, piece: piece).count(Palette.marker), try draw(lined, piece: piece).count(Palette.marker)
            )
        }
        // 4 pt, a bar, and 10 pt, a box.
        for length in [0.12, 0.3] {
            let narrow = try yellow(length)
            #expect(narrow.bare > 100)
            #expect(narrow.lined == narrow.bare)
        }
        // 20 pt: the lines cross the box.
        let wide = try yellow(0.6)
        #expect(wide.lined < wide.bare)
    }

    @Test func aClickGetsTheZoomDrawnOnTop() {
        // Bars of 5 pt, 2 pt apart.
        let scale = TimelineScale(pointsPerSecond: 1, origin: 0)
        let zooms = [
            FilmZoom(id: "zoom-1", span: range(100, 101), scale: 1.6),
            FilmZoom(id: "zoom-2", span: range(102, 103), scale: 1.6),
        ]
        func hit(_ x: Double, selected: String? = nil) -> String? {
            ZoomLaneDrawing.zoom(at: x, of: zooms, selected: selected, scale: scale, within: 4)?.id
        }
        #expect(hit(101) == "zoom-1")
        #expect(hit(103) == "zoom-2")
        // The selected one covers its neighbour, and so does the box round it.
        #expect(hit(103, selected: "zoom-1") == "zoom-1")
        #expect(hit(106.5, selected: "zoom-1") == "zoom-1")
        #expect(hit(101, selected: "zoom-2") == "zoom-2")
        #expect(hit(120) == nil)
    }

    @Test func aPressTakesHoldOfAZoomOrOneOfItsEnds() {
        let scale = TimelineScale(pointsPerSecond: 10, origin: 0)
        // 30 pt and 20 pt wide.
        let zooms = [
            FilmZoom(id: "zoom-1", span: range(10, 13), scale: 1.6),
            FilmZoom(id: "zoom-2", span: range(20, 22), scale: 1.6),
        ]
        func grip(_ x: Double) -> ZoomGrip? {
            ZoomLaneDrawing.grip(at: x, of: zooms, selected: nil, scale: scale)?.grip
        }
        #expect(grip(94) == nil)
        #expect(grip(96) == .end(.start))
        #expect(grip(106) == .end(.start))
        #expect(grip(108) == .whole)
        #expect(grip(124) == .end(.end))
        #expect(grip(134) == .end(.end))
        #expect(grip(136) == nil)
        // Under 24 pt an end is pressed from outside only.
        #expect(grip(196) == .end(.start))
        #expect(grip(201) == .whole)
        #expect(grip(219) == .whole)
        #expect(grip(224) == .end(.end))
    }

    @Test func aZoomsLevelIsAtItsRightEndAndTheSelectedOneHasGrips() throws {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42)))
        let zoom = FilmZoom(id: "zoom-1", span: range(6, 12), scale: 1.6)
        func lane(selected: Bool) throws -> Picture {
            let scale = TimelineScale(fitting: film, in: 1400)
            return try Picture(
                of: ZoomLaneDrawing(zooms: [zoom], scale: scale, selected: selected ? "zoom-1" : nil)
                    .frame(width: 1400, height: 180)
                    .background(Color(Palette.bench200)))
        }
        // The box is from 200 to 400 pt. Its lines are 2.5 pt wide, and the label is inside them.
        let plain = try lane(selected: false)
        let inside = (
            left: plain.count(Palette.marker, in: 204..<300), right: plain.count(Palette.marker, in: 300..<396)
        )
        #expect(inside.right > inside.left + 20)
        // 2 × 12 pt, 4 pt from each side.
        let chosen = try lane(selected: true)
        #expect(chosen.count(Palette.markerInk, in: 203..<207) >= 20)
        #expect(chosen.count(Palette.markerInk, in: 393..<397) >= 20)
    }

    @Test func theSelectedZoomAndTheOneWithTheKeyboardFadeOnTheirOwn() {
        let zooms = [
            FilmZoom(id: "zoom-1", span: range(6, 9), scale: 1.6),
            FilmZoom(id: "zoom-2", span: range(20, 21), scale: 1.6),
        ]
        func overlays(selected: String? = nil, focused: String? = nil) -> [String] {
            let scale = TimelineScale(pointsPerSecond: 1, origin: 0)
            return ZoomLaneDrawing(zooms: zooms, scale: scale, selected: selected, focused: focused).overlays.map(\.id)
        }
        #expect(overlays().isEmpty)
        #expect(overlays(selected: "zoom-1") == ["zoom-1 filled"])
        // The fill comes over the outline, so selecting the one with the keyboard fades too.
        #expect(overlays(selected: "zoom-2", focused: "zoom-2") == ["zoom-2 outlined", "zoom-2 filled"])
        // One that was removed has none, which fades its box out.
        #expect(overlays(selected: "zoom-3", focused: "zoom-3").isEmpty)
    }

    @Test func zoomsAreBoxesUnderTheFilmAndTheSelectedOneIsFilled() throws {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42)))
        // 100 pt and 33 pt wide: only the first has room for its label.
        let zooms = [
            FilmZoom(id: "zoom-1", span: range(6, 9), scale: 1.6),
            FilmZoom(id: "zoom-2", span: range(20, 21), scale: 1.6),
        ]
        let plain = try draw(film, zooms: zooms)
        // Two outlines 2.5 pt wide, of 256 and 122 pt, less the soft edges.
        #expect((400...1000).contains(plain.count(Palette.marker)))
        let chosen = try draw(film, zooms: [zooms[0]], chosenZoom: "zoom-1")
        // 100 × 28 pt filled, less the label's ink, which is as dark as the ground.
        #expect((2400..<2780).contains(chosen.count(Palette.marker)))

        // Two seconds of an hour is under a point: a bar 5 pt wide.
        let long = TimelineFilm(Timeline(sourceDuration: seconds(3600)))
        let bar = try draw(long, zooms: [FilmZoom(id: "zoom-1", span: range(1800, 1802), scale: 1.6)])
        #expect(bar.count(Palette.marker) >= 4 * 28)
        // Selected, it has a box round it.
        let zoom = FilmZoom(id: "zoom-1", span: range(1800, 1802), scale: 1.6)
        #expect(try draw(long, zooms: [zoom], chosenZoom: "zoom-1").count(Palette.marker) > 2 * 4 * 28)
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

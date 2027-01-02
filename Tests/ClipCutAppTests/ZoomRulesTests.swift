import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct ZoomRulesTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }

    /// A recording of 40 seconds with its cuts and zooms.
    struct Scene {
        var timeline = Timeline(sourceDuration: .milliseconds(40_000))
        var settings = ZoomSettings(isEnabled: true, regions: [])
        var film: TimelineFilm { TimelineFilm(timeline) }
        var playing: [ZoomRegion] { settings.playing(in: timeline.keptSegments) }

        func new(at place: MediaTime) -> ZoomRules.NewZoom {
            ZoomRules.newZoom(at: place, in: settings, playing: playing, on: film)
        }

        func held(_ id: String) -> (zoom: FilmZoom, range: TimeRange, room: ZoomRoom)? {
            guard let region = playing.first(where: { $0.id == id }),
                let zoom = film.zooms(playing).first(where: { $0.id == id })
            else { return nil }
            let room = ZoomRoom(
                around: region.range.start, leavingOut: id, in: settings, playing: playing, on: film)
            return (zoom, region.range, room)
        }
    }

    func scene(
        zooms: [(Double, Double)] = [], cuts: [(Double, Double)] = [], trim: (Double, Double) = (0, 40)
    ) -> Scene {
        var scene = Scene()
        scene.timeline.trim = range(trim.0, trim.1)
        scene.timeline.cuts = cuts.enumerated().map {
            Timeline.Cut(id: "cut-\($0.offset)", range: range($0.element.0, $0.element.1))
        }
        scene.settings.regions = zooms.enumerated().map {
            ZoomRegion(id: "\($0.offset)", range: range($0.element.0, $0.element.1), scale: 1.6)
        }
        return scene
    }

    @Test func aNewZoomHasClosedInAtThePlayhead() {
        #expect(scene().new(at: seconds(10)) == .range(range(9.4, 12.4)))
        // The video opens with it, already close.
        #expect(scene().new(at: seconds(0.2)) == .range(range(0, 3)))
        #expect(scene().new(at: seconds(39.5)) == .range(range(37, 40)))
    }

    @Test func aNewZoomShiftsAndThenGetsShorterBesideOthers() {
        let between = scene(zooms: [(2, 5), (10, 12), (15, 18)])
        // It starts once the picture has pulled back from the zoom before it.
        #expect(between.new(at: seconds(5.2)) == .range(range(5.5, 8.5)))
        #expect(between.new(at: seconds(9)) == .range(range(6.5, 9.5)))
        // 2 s are free between the last two.
        #expect(between.new(at: seconds(13)) == .range(range(12.5, 14.5)))
        #expect(between.new(at: seconds(3)) == .hereAlready)
        #expect(between.new(at: seconds(2)) == .hereAlready)
        #expect(between.new(at: seconds(12)) == .range(range(12.5, 14.5)))
    }

    @Test func thereIsNoNewZoomWithoutASecondOfRoom() {
        #expect(scene(zooms: [(2, 5), (6.9, 9)]).new(at: seconds(6)) == .noRoom)
        #expect(scene(zooms: [(2, 5), (7, 9)]).new(at: seconds(6)) == .range(range(5.5, 6.5)))
        // The film ends here, so there are no two zooms to be between.
        #expect(scene(zooms: [(36, 38.6)]).new(at: seconds(39)) == .tooShort)
        #expect(scene(trim: (10, 10.9)).new(at: seconds(10.5)) == .tooShort)
    }

    @Test func aNewZoomIsAsLongOnTheFilmAcrossASplice() {
        // 10 to 20 is gone: the film's 11 s are the recording's 21.
        let cut = scene(cuts: [(10, 20)])
        #expect(cut.new(at: seconds(9)) == .range(range(8.4, 21.4)))
        // One that starts or ends on the splice leaves out what was cut there.
        #expect(cut.new(at: seconds(10.6)) == .range(range(20, 23)))
        #expect(cut.new(at: seconds(7.6)) == .range(range(7, 10)))
    }

    @Test func aNewZoomCoversExactlyTheSpanAlsoOverAnother() {
        let film = scene(zooms: [(5, 8)], cuts: [(10, 20)])
        func new(_ start: Double, _ end: Double) -> ZoomRules.NewZoom {
            ZoomRules.newZoom(
                over: TimelineMark(start: seconds(start), end: seconds(end)), in: film.settings, on: film.film)
        }
        #expect(new(6, 9) == .range(range(6, 9)))
        #expect(new(6, 12) == .range(range(6, 22)))
        #expect(new(6, 7) == .range(range(6, 7)))
        #expect(new(6, 6.9) == .tooShort)
    }

    @Test func anEndOnATrimHandleTakesInTheFootageTrimmedBeyondIt() {
        let trimmed = scene(trim: (10, 30))
        // 10 s of film are trimmed from the start.
        #expect(trimmed.new(at: seconds(10)) == .range(range(0, 13)))
        #expect(trimmed.new(at: seconds(29.9)) == .range(range(27, 40)))
        // Only up to the next zoom there.
        let others = scene(zooms: [(2, 4), (35, 37)], trim: (10, 30))
        #expect(others.new(at: seconds(10)) == .range(range(4.5, 13)))
        #expect(others.new(at: seconds(29.9)) == .range(range(27, 34.5)))
        // One that ends where the handle is leaves no room for it.
        #expect(scene(zooms: [(7, 9.8)], trim: (10, 30)).new(at: seconds(10)) == .range(range(10, 13)))
        var hidden = others
        hidden.settings.isEnabled = false
        #expect(hidden.new(at: seconds(10)) == .range(range(0, 13)))
    }

    @Test func anEndStopsAtTheNextZoomAndASecondFromTheOther() throws {
        let held = try #require(scene(zooms: [(2, 5), (10, 14), (20, 22)]).held("1"))
        func resize(_ end: TimelineRules.End, _ place: Double) -> TimeRange? {
            ZoomRules.resize(held.zoom, end, to: seconds(place), from: held.range, in: held.room)
        }
        #expect(resize(.start, 8) == range(8, 14))
        #expect(resize(.start, 1) == range(5.5, 14))
        #expect(resize(.start, 13.8) == range(13, 14))
        #expect(resize(.end, 17) == range(10, 17))
        #expect(resize(.end, 30) == range(10, 19.5))
        #expect(resize(.end, 2) == range(10, 11))
        #expect(resize(.end, 14) == nil)
    }

    @Test func aZoomUnderASecondCanOnlyGrow() throws {
        let held = try #require(scene(zooms: [(10, 10.4)]).held("0"))
        #expect(ZoomRules.resize(held.zoom, .start, to: seconds(10.2), from: held.range, in: held.room) == nil)
        #expect(ZoomRules.resize(held.zoom, .end, to: seconds(10.2), from: held.range, in: held.room) == nil)
        #expect(
            ZoomRules.resize(held.zoom, .end, to: seconds(10.6), from: held.range, in: held.room) == range(10, 10.6))
    }

    @Test func theEndThatIsNotDraggedKeepsItsMoment() throws {
        // The zoom ends in footage that is cut, half a second past the splice.
        let held = try #require(scene(zooms: [(5, 10.5)], cuts: [(10, 20)]).held("0"))
        #expect(held.zoom.span == range(5, 10))
        #expect(
            ZoomRules.resize(held.zoom, .start, to: seconds(6), from: held.range, in: held.room) == range(6, 10.5))
    }

    @Test func aMovedZoomKeepsItsLengthOnTheFilm() throws {
        let held = try #require(scene(zooms: [(2, 5), (20, 22)], cuts: [(10, 15)]).held("0"))
        func move(_ distance: Double) -> TimeRange? {
            ZoomRules.move(held.zoom, by: seconds(distance), in: held.room)
        }
        #expect(move(3) == range(5, 8))
        // Across the splice at 10 s, 1 s of it on each side.
        #expect(move(7) == range(9, 17))
        // Right after it.
        #expect(move(8) == range(15, 18))
        // Half a second short of the next zoom.
        #expect(move(30) == range(16.5, 19.5))
        #expect(move(-30) == range(0, 3))
        #expect(move(0) == nil)
    }

    @Test func zoomsMayTouchWhereFootageWasCutBetweenThem() throws {
        let held = try #require(scene(zooms: [(5, 8), (15, 18)], cuts: [(10, 15)]).held("0"))
        #expect(ZoomRules.move(held.zoom, by: seconds(30), in: held.room) == range(7, 10))
        // A cut shorter than the picture takes to pull back leaves the rest of that time.
        let near = try #require(scene(zooms: [(5, 8), (10.2, 13)], cuts: [(10, 10.2)]).held("0"))
        #expect(ZoomRules.move(near.zoom, by: seconds(30), in: near.room) == range(6.7, 9.7))
    }

    @Test func aMoveSnapsByTheNearerEnd() {
        let places = [seconds(10), seconds(20)]
        func snapped(_ distance: Double) -> MediaTime {
            ZoomRules.snap(range(5, 8), movedBy: seconds(distance), to: places, within: seconds(0.2))
        }
        #expect(snapped(4.9) == seconds(5))
        #expect(snapped(2.1) == seconds(2))
        #expect(snapped(3) == seconds(3))
        #expect(snapped(-8) == seconds(-8))
    }

    @Test func aZoomIsFullyCloseOnceItHasClosedIn() {
        let frame = seconds(0.016)
        func close(_ zoom: TimeRange, in scene: Scene) -> MediaTime? {
            scene.film.stretch(ofSource: zoom).map {
                ZoomRules.closePlace(of: zoom, at: $0, frame: frame, on: scene.film)
            }
        }
        #expect(close(range(5, 8), in: scene()) == seconds(5.6))
        // The video opens with this one.
        #expect(close(range(0, 8), in: scene()) == .zero)
        #expect(close(range(5, 12), in: scene(trim: (10, 30))) == seconds(10))
        // It closes in under the cut.
        #expect(close(range(9.8, 22), in: scene(cuts: [(10, 20)])) == seconds(10))
        #expect(close(range(5, 5.5), in: scene()) == seconds(5.484))
    }
}

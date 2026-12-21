import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineViewportTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    /// 40 s of film: 35 pt a second fits a 1400 pt view.
    let film = TimelineFilm(Timeline(sourceDuration: MediaTime(nanoseconds: 40_000_000_000)))

    @Test func theWholeFilmFitsUntilTheViewIsZoomed() {
        var view = TimelineViewport()
        #expect(!view.isZoomed)
        #expect(view.scale(for: film, in: 1400) == TimelineScale(pointsPerSecond: 35, origin: 0))
        // The fit follows the window.
        #expect(view.scale(for: film, in: 700).pointsPerSecond == 17.5)
        view.scroll(by: -200, film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).origin == 0)
    }

    @Test func zoomingKeepsThePlaceUnderThePointerStill() {
        var view = TimelineViewport()
        // The pointer is at 700 pt, over 20 s of film.
        view.zoom(by: 2, around: 700, film: film, in: 1400)
        #expect(view.isZoomed)
        var scale = view.scale(for: film, in: 1400)
        #expect(scale.pointsPerSecond == 70)
        #expect(scale.x(of: seconds(20)) == 700)
        view.fit()
        view.zoom(by: 4, around: 35, film: film, in: 1400)
        scale = view.scale(for: film, in: 1400)
        #expect(scale.pointsPerSecond == 140)
        #expect(scale.x(of: seconds(1)) == 35)
        // Zooming out never shows empty room before the film's start.
        view.zoom(by: 0.5, around: 1400, film: film, in: 1400)
        scale = view.scale(for: film, in: 1400)
        #expect(scale.pointsPerSecond == 70)
        #expect(scale.origin == 0)
    }

    @Test func zoomStopsAtSixHundredPointsASecondAndAtTheFit() {
        var view = TimelineViewport()
        view.zoom(by: 1000, around: 700, film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).pointsPerSecond == 600)
        #expect(view.scale(for: film, in: 1400).x(of: seconds(20)) == 700)
        // Zooming out past the fit is the fit again, and no longer zoomed.
        view.zoom(by: 0.001, around: 700, film: film, in: 1400)
        #expect(!view.isZoomed)
        #expect(view.scale(for: film, in: 1400) == TimelineScale(pointsPerSecond: 35, origin: 0))
        // A zoom that the window has grown past is the fit as well.
        view.zoom(by: 2, around: 0, film: film, in: 1400)
        #expect(view.scale(for: film, in: 3000).pointsPerSecond == 75)
        // Numbers that are not numbers change nothing.
        let before = view
        view.zoom(by: .nan, around: 700, film: film, in: 1400)
        view.zoom(by: 0, around: 700, film: film, in: 1400)
        view.zoom(by: 2, around: .infinity, film: film, in: 1400)
        view.zoom(by: 2, around: 700, film: film, in: 0)
        view.scroll(by: .nan, film: film, in: 1400)
        #expect(view == before)
    }

    @Test func scrollingMovesAlongTheFilmAndStopsAtItsEnds() {
        var view = TimelineViewport()
        view.zoom(by: 2, around: 0, film: film, in: 1400)
        // The film is 2800 pt wide now. Two fingers to the left move on along it.
        view.scroll(by: -500, film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).origin == -500)
        view.scroll(by: -5000, film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).origin == -1400)
        view.scroll(by: 9000, film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).origin == 0)
        // A window made wider shows the end of the film at its right edge, not past it.
        view.scroll(by: -1400, film: film, in: 1400)
        #expect(view.scale(for: film, in: 2000).origin == -800)
    }

    @Test func thePlayheadIsKeptInViewAPageAtATimeWhilePlaying() {
        var view = TimelineViewport()
        view.zoom(by: 4, around: 0, film: film, in: 1400)
        // 140 pt a second: the view shows the first 10 s. Playing reaches its right edge.
        view.reveal(seconds(10), film: film, in: 1400, isPlaying: true)
        #expect(view.scale(for: film, in: 1400).origin == -1400)
        // Inside the view nothing moves, and paused its edges are inside it.
        view.reveal(seconds(15), film: film, in: 1400, isPlaying: true)
        view.reveal(seconds(10), film: film, in: 1400, isPlaying: false)
        view.reveal(seconds(20), film: film, in: 1400, isPlaying: false)
        #expect(view.scale(for: film, in: 1400).origin == -1400)
        // A jump elsewhere, by a click on a splice or a key, puts the playhead mid-view.
        view.reveal(seconds(35), film: film, in: 1400, isPlaying: false)
        #expect(view.scale(for: film, in: 1400).x(of: seconds(35)) == 700)
        view.reveal(seconds(1), film: film, in: 1400, isPlaying: false)
        #expect(view.scale(for: film, in: 1400).origin == 0)
        // The last page stops at the end of the film.
        view.reveal(seconds(31), film: film, in: 1400, isPlaying: false)
        view.reveal(seconds(36.5), film: film, in: 1400, isPlaying: true)
        #expect(view.scale(for: film, in: 1400).origin == -4200)
        // Fitted, there is nowhere to go.
        view.fit()
        view.reveal(seconds(39), film: film, in: 1400, isPlaying: true)
        #expect(view == TimelineViewport())
    }

    @Test func aScrollMovesAlongTheFilmAndWithCommandOrAPinchItZooms() {
        // Two fingers: points, and the larger of the two directions.
        #expect(TimelineScroll(deltaX: -30, deltaY: 4, isPrecise: true, command: false) == .move(by: -30))
        #expect(TimelineScroll(deltaX: 2, deltaY: -12, isPrecise: true, command: false) == .move(by: -12))
        // A mouse wheel counts lines, 10 pt each.
        #expect(TimelineScroll(deltaX: 0, deltaY: 3, isPrecise: false, command: false) == .move(by: 30))
        // With ⌘, up is closer: 100 pt doubles, and one event stops at four times.
        #expect(TimelineScroll(deltaX: 0, deltaY: 100, isPrecise: true, command: true) == .zoom(by: 2))
        #expect(TimelineScroll(deltaX: 0, deltaY: -100, isPrecise: true, command: true) == .zoom(by: 0.5))
        #expect(TimelineScroll(deltaX: 0, deltaY: 10, isPrecise: false, command: true) == .zoom(by: 2))
        #expect(TimelineScroll(deltaX: 0, deltaY: 9000, isPrecise: true, command: true) == .zoom(by: 4))
        #expect(TimelineScroll(deltaX: 0, deltaY: -9000, isPrecise: false, command: true) == .zoom(by: 0.25))
        // A pinch says how much closer since the last event, within a half and a double.
        #expect(TimelineScroll(magnification: 0.25) == .zoom(by: 1.25))
        #expect(TimelineScroll(magnification: -0.9) == .zoom(by: 0.5))
        #expect(TimelineScroll(magnification: 7) == .zoom(by: 2))
        // Nothing moved, or numbers that are not numbers: nothing is asked for.
        #expect(TimelineScroll(deltaX: 0, deltaY: 0, isPrecise: true, command: false) == nil)
        #expect(TimelineScroll(deltaX: 40, deltaY: 0, isPrecise: true, command: true) == nil)
        #expect(TimelineScroll(deltaX: .nan, deltaY: 3, isPrecise: true, command: false) == nil)
        #expect(TimelineScroll(deltaX: 0, deltaY: .infinity, isPrecise: true, command: true) == nil)
        #expect(TimelineScroll(magnification: 0) == nil)
        #expect(TimelineScroll(magnification: .nan) == nil)
    }

    @Test func theMenuZoomsByHalvesAndDoublesAroundAPlace() {
        var view = TimelineViewport()
        view.zoomIn(around: seconds(20), film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400) == TimelineScale(pointsPerSecond: 70, origin: -700))
        view.zoomIn(around: seconds(20), film: film, in: 1400)
        #expect(view.scale(for: film, in: 1400).x(of: seconds(20)) == 700)
        view.zoomOut(around: seconds(20), film: film, in: 1400)
        view.zoomOut(around: seconds(20), film: film, in: 1400)
        #expect(!view.isZoomed)
        // A place that is out of view is brought to the middle.
        view.zoomIn(around: seconds(39), film: film, in: 1400)
        view.scroll(by: 5000, film: film, in: 1400)
        view.zoomIn(around: seconds(39), film: film, in: 1400)
        let scale = view.scale(for: film, in: 1400)
        #expect(scale.pointsPerSecond == 140)
        #expect(scale.origin == -4200)
    }
}

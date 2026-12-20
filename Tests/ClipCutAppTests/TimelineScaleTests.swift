import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineScaleTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }

    @Test func theWholeFilmFitsTheWidth() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(40)))
        let scale = TimelineScale(fitting: film, in: 1400)
        #expect(scale.pointsPerSecond == 35)
        #expect(scale.x(of: .zero) == 0)
        #expect(scale.x(of: seconds(40)) == 1400)
        #expect(scale.position(atX: 700) == seconds(20))
        #expect(scale.time(forPoints: 6) == MediaTime(nanoseconds: 171_428_571))
    }

    @Test func aScrolledFilmStartsLeftOfTheView() {
        let scale = TimelineScale(pointsPerSecond: 100, origin: -250)
        #expect(scale.x(of: seconds(2.5)) == 0)
        #expect(scale.position(atX: 0) == seconds(2.5))
        #expect(scale.position(atX: 150) == seconds(4))
    }

    @Test func pointsOffTheFilmAndNumbersThatAreNotNumbersGiveItsStart() {
        let scale = TimelineScale(pointsPerSecond: 35, origin: 0)
        #expect(scale.position(atX: -20) == .zero)
        #expect(scale.position(atX: .nan) == .zero)
        #expect(scale.position(atX: -.infinity) == .zero)
        #expect(scale.time(forPoints: .infinity) == .zero)
        // Far past the film is still a time a project could hold.
        #expect(scale.position(atX: 1e300) == ProjectLimits.maxDuration)
    }

    @Test func aScaleIsAlwaysFiniteAndAboveZero() {
        let empty = TimelineFilm(Timeline(sourceDuration: .zero))
        #expect(TimelineScale(fitting: empty, in: 1400).pointsPerSecond == 600)
        let film = TimelineFilm(Timeline(sourceDuration: seconds(40)))
        #expect(TimelineScale(fitting: film, in: 0).pointsPerSecond == 600)
        #expect(TimelineScale(fitting: film, in: .nan).pointsPerSecond == 600)
        #expect(TimelineScale(pointsPerSecond: 0, origin: 0).pointsPerSecond == 600)
        #expect(TimelineScale(pointsPerSecond: -3, origin: 0).pointsPerSecond == 600)
        let widest = TimelineScale(pointsPerSecond: 600, origin: 0)
        #expect(TimelineScale(pointsPerSecond: .infinity, origin: .nan) == widest)
        #expect(TimelineScale(pointsPerSecond: 5000, origin: 0).pointsPerSecond == 600)
        // A day of film in a narrow window is a small scale, not zero.
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration))
        #expect(TimelineScale(fitting: day, in: 1080).pointsPerSecond == 0.0125)
    }

    @Test func rulerLabelsCountTheFinishedVideoFromTheLeftHandle() {
        // 42 s of film with 2 s trimmed from the start and 5 s from the end, 35 pt a second.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 37)))
        let scale = TimelineScale(pointsPerSecond: 35, origin: 0)
        let labels = scale.labels(for: film)
        // Every 5 s: 175 pt apart. The label at 35 s would sit on the right handle, so it is left out.
        #expect(labels.map(\.text) == ["00:00", "00:05", "00:10", "00:15", "00:20", "00:25", "00:30"])
        #expect(labels.map(\.x) == [70, 245, 420, 595, 770, 945, 1120])
        // The first label stays even when nothing else fits.
        let short = TimelineFilm(Timeline(sourceDuration: seconds(0.5)))
        #expect(TimelineScale(pointsPerSecond: 35, origin: 0).labels(for: short).map(\.text) == ["00:00"])
    }

    @Test func ticksAreEverySecondUntilTheyCrowd() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 37)))
        let ticks = TimelineScale(pointsPerSecond: 35, origin: 0).ticks(for: film)
        #expect(ticks.count == 36)
        #expect(ticks.first == 70)
        #expect(ticks.last == 1295)
        // Ten minutes in 1400 pt: a second is 2.3 pt, so the ticks are every 2 s.
        let long = TimelineFilm(Timeline(sourceDuration: seconds(600)))
        let wide = TimelineScale(fitting: long, in: 1400).ticks(for: long)
        #expect(wide.count == 301)
        // A day fitted to the window stays a handful of ticks.
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration))
        #expect(TimelineScale(fitting: day, in: 1400).ticks(for: day).count == 289)
    }

    @Test func aBoxThatWouldLeaveTheStripIsMovedBackIn() {
        // The strip is 1400 pt wide with 12 pt to draw in past each end.
        #expect(TimelineLayout.leftEdge(-25, width: 50, from: -12, to: 1412) == -12)
        #expect(TimelineLayout.leftEdge(1382, width: 47, from: -12, to: 1412) == 1365)
        #expect(TimelineLayout.leftEdge(600, width: 50, from: -12, to: 1412) == 600)
        // One that is wider than the room starts at the left.
        #expect(TimelineLayout.leftEdge(40, width: 90, from: -12, to: 60) == -12)
    }

    @Test func spliceLabelsKeepClearOfEachOther() {
        let splices = [(id: "a", x: 100.0), (id: "b", x: 120.0), (id: "c", x: 300.0), (id: "d", x: 340.0)]
        let plain = TimelineLayout.labels(splices: splices, chosen: nil, spacing: 48, clearFrom: 0, clearTo: 1400)
        #expect(plain == TimelineLayout.Labels(splices: ["a", "c"], startTrim: true, endTrim: true))
        // The chosen splice always has its label, and a neighbour on either side gives way.
        let chosen = TimelineLayout.labels(splices: splices, chosen: "b", spacing: 48, clearFrom: 0, clearTo: 1400)
        #expect(chosen.splices == ["b", "c"])
        let later = TimelineLayout.labels(splices: splices, chosen: "d", spacing: 48, clearFrom: 0, clearTo: 1400)
        #expect(later.splices == ["a", "d"])
    }

    @Test func spliceLabelsKeepClearOfTheTrimmedEndsLabels() {
        let splices = [(id: "a", x: 52.0), (id: "b", x: 700.0), (id: "c", x: 1380.0)]
        let plain = TimelineLayout.labels(splices: splices, chosen: nil, spacing: 48, clearFrom: 68, clearTo: 1332)
        #expect(plain == TimelineLayout.Labels(splices: ["b"], startTrim: true, endTrim: true))
        // A chosen splice beside a trimmed end shows its own label in place of the end's.
        let start = TimelineLayout.labels(splices: splices, chosen: "a", spacing: 48, clearFrom: 68, clearTo: 1332)
        #expect(start == TimelineLayout.Labels(splices: ["a", "b"], startTrim: false, endTrim: true))
        let end = TimelineLayout.labels(splices: splices, chosen: "c", spacing: 48, clearFrom: 68, clearTo: 1332)
        #expect(end == TimelineLayout.Labels(splices: ["b", "c"], startTrim: true, endTrim: false))
        // With no label at an end, nothing there is in the way.
        let open = TimelineLayout.labels(
            splices: splices, chosen: nil, spacing: 48, clearFrom: -.infinity, clearTo: .infinity)
        #expect(open.splices == ["a", "b", "c"])
        // A strip too narrow for both ends' labels leaves no room for a splice's.
        let narrow = TimelineLayout.labels(splices: splices, chosen: nil, spacing: 48, clearFrom: 900, clearTo: 500)
        #expect(narrow.splices.isEmpty)
    }
}

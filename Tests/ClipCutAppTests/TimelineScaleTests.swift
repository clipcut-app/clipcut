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
        let labels = scale.labels(for: film, from: 0, to: 1470)
        // Every 5 s: 175 pt apart. The label at 35 s would sit on the right handle, so it is left out.
        #expect(labels.map(\.text) == ["00:00", "00:05", "00:10", "00:15", "00:20", "00:25", "00:30"])
        #expect(labels.map(\.x) == [70, 245, 420, 595, 770, 945, 1120])
        // The first label stays even when nothing else fits.
        let short = TimelineFilm(Timeline(sourceDuration: seconds(0.5)))
        let scaleOfShort = TimelineScale(pointsPerSecond: 35, origin: 0)
        #expect(scaleOfShort.labels(for: short, from: 0, to: 1400).map(\.text) == ["00:00"])
        // Only the labels that show any part of themselves between the two points.
        #expect(scale.labels(for: film, from: 500, to: 900).map(\.text) == ["00:15", "00:20"])
        // 100:00 needs 44 pt before the right handle.
        let long = TimelineFilm(Timeline(sourceDuration: seconds(6040)))
        let hundred = TimelineScale(pointsPerSecond: 1, origin: 0).labels(for: long, from: 0, to: 6040)
        #expect(hundred.last?.text == "95:00")
        let longer = TimelineFilm(Timeline(sourceDuration: seconds(6044)))
        let hundredFits = TimelineScale(pointsPerSecond: 1, origin: 0).labels(for: longer, from: 0, to: 6044)
        #expect(hundredFits.last?.text == "100:00")
    }

    @Test func theRulerIsLaidOutAcrossWhatShowsNotTheWholeFilm() {
        // Twenty minutes at the closest zoom is 720,000 pt of film, seen through 1400 pt.
        let film = TimelineFilm(Timeline(sourceDuration: seconds(1200)))
        let middle = TimelineScale(pointsPerSecond: 600, origin: -360_000)
        #expect(middle.labels(for: film, from: 0, to: 1400).map(\.text) == ["10:00", "10:01", "10:02"])
        #expect(middle.ticks(for: film, from: 0, to: 1400) == [0, 600, 1200])
        // Scrolled to the end: 20:00 would sit on the right handle, its tick is there.
        let end = TimelineScale(pointsPerSecond: 600, origin: 1400 - 720_000)
        let labels = end.labels(for: film, from: 0, to: 1400)
        #expect(labels.map(\.text) == ["19:58", "19:59"])
        #expect(labels.map(\.x) == [200, 800])
        #expect(end.ticks(for: film, from: 0, to: 1400) == [200, 800, 1400])
        // The end of a day of film, far past any count of labels from its start.
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration))
        let last = TimelineScale(pointsPerSecond: 600, origin: 1400 - ProjectLimits.maxDuration.seconds * 600)
        #expect(last.labels(for: day, from: 0, to: 1400).map(\.text) == ["1439:58", "1439:59"])
        #expect(last.ticks(for: day, from: 0, to: 1400).count == 3)
        // Nothing for a stretch that is not one, or that the film does not reach.
        #expect(end.labels(for: film, from: 1400, to: 0).isEmpty)
        #expect(end.ticks(for: film, from: .nan, to: 1400).isEmpty)
        #expect(end.ticks(for: film, from: 2000, to: 3000).isEmpty)
        #expect(middle.labels(for: film, from: -.infinity, to: .infinity).isEmpty)
    }

    @Test func ticksAreEverySecondUntilTheyCrowd() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 37)))
        let ticks = TimelineScale(pointsPerSecond: 35, origin: 0).ticks(for: film, from: 0, to: 1470)
        #expect(ticks.count == 36)
        #expect(ticks.first == 70)
        #expect(ticks.last == 1295)
        // Ten minutes in 1400 pt: a second is 2.3 pt, so the ticks are every 2 s.
        let long = TimelineFilm(Timeline(sourceDuration: seconds(600)))
        let wide = TimelineScale(fitting: long, in: 1400).ticks(for: long, from: 0, to: 1400)
        #expect(wide.count == 301)
        // A day fitted to the window stays a handful of ticks.
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration))
        #expect(TimelineScale(fitting: day, in: 1400).ticks(for: day, from: 0, to: 1400).count == 289)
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
        // Each label is 50 pt wide, centred on its splice, and they keep 4 pt apart.
        let splices = [
            (id: "a", x: 100.0, width: 50.0), (id: "b", x: 120.0, width: 50.0), (id: "c", x: 300.0, width: 50.0),
            (id: "d", x: 340.0, width: 50.0),
        ]
        let plain = TimelineLayout.labels(splices: splices, chosen: nil, gap: 4, clearFrom: 0, clearTo: 1400)
        #expect(plain == TimelineLayout.Labels(splices: ["a", "c"], startTrim: true, endTrim: true))
        // The chosen splice always has its label, and a neighbour on either side gives way.
        let chosen = TimelineLayout.labels(splices: splices, chosen: "b", gap: 4, clearFrom: 0, clearTo: 1400)
        #expect(chosen.splices == ["b", "c"])
        let later = TimelineLayout.labels(splices: splices, chosen: "d", gap: 4, clearFrom: 0, clearTo: 1400)
        #expect(later.splices == ["a", "d"])
        // Wider labels need more room: two of 57 pt are clear at 61 pt between centres.
        func pair(_ distance: Double) -> Set<String> {
            TimelineLayout.labels(
                splices: [(id: "a", x: 500, width: 57), (id: "b", x: 500 + distance, width: 57)], chosen: nil, gap: 4,
                clearFrom: 0, clearTo: 1400
            ).splices
        }
        #expect(pair(60) == ["a"])
        #expect(pair(61) == ["a", "b"])
    }

    @Test func spliceLabelsKeepClearOfTheTrimmedEndsLabels() {
        // The start's label ends 4 pt before 44, and the end's begins 4 pt after 1356.
        let splices = [
            (id: "a", x: 52.0, width: 50.0), (id: "b", x: 700.0, width: 50.0), (id: "c", x: 1380.0, width: 50.0),
        ]
        let plain = TimelineLayout.labels(splices: splices, chosen: nil, gap: 4, clearFrom: 44, clearTo: 1356)
        #expect(plain == TimelineLayout.Labels(splices: ["b"], startTrim: true, endTrim: true))
        // A chosen splice beside a trimmed end shows its own label in place of the end's.
        let start = TimelineLayout.labels(splices: splices, chosen: "a", gap: 4, clearFrom: 44, clearTo: 1356)
        #expect(start == TimelineLayout.Labels(splices: ["a", "b"], startTrim: false, endTrim: true))
        let end = TimelineLayout.labels(splices: splices, chosen: "c", gap: 4, clearFrom: 44, clearTo: 1356)
        #expect(end == TimelineLayout.Labels(splices: ["b", "c"], startTrim: true, endTrim: false))
        // With no label at an end, nothing there is in the way.
        let open = TimelineLayout.labels(
            splices: splices, chosen: nil, gap: 4, clearFrom: -.infinity, clearTo: .infinity)
        #expect(open.splices == ["a", "b", "c"])
        // A strip too narrow for both ends' labels leaves no room for a splice's.
        let narrow = TimelineLayout.labels(splices: splices, chosen: nil, gap: 4, clearFrom: 900, clearTo: 500)
        #expect(narrow.splices.isEmpty)
    }
}

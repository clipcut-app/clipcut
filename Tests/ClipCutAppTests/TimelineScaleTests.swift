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

    @Test func onlyLabelsThatMightFitAreMeasured() {
        // Ten thousand splices across 1400 pt, each label 44 pt wide.
        let splices = (0..<10_000).map { (id: "cut-\($0)", x: Double($0) * 0.14) }
        var measured = 0
        func labels(leastWidth: Double, chosen: String? = nil) -> TimelineLayout.Labels {
            measured = 0
            return TimelineLayout.labels(
                splices: splices, leastWidth: leastWidth,
                width: {
                    measured += 1
                    return $0 % 2 == 0 ? 44 : 50
                }, chosen: chosen, gap: 4, clearFrom: 40, clearTo: 1360)
        }
        // Told nothing about how narrow a label can be, the layout measures thousands. Told
        // the least width, it measures the few with room, and the answer is the same.
        let all = labels(leastWidth: 0)
        #expect(measured > 4000)
        let few = labels(leastWidth: 38)
        #expect(few == all)
        #expect(few.splices.count == 27)
        #expect(measured < 1500)
        // The chosen one is measured wherever it is, and its neighbours are not.
        let chosen = labels(leastWidth: 38, chosen: "cut-5000")
        #expect(chosen == labels(leastWidth: 0, chosen: "cut-5000"))
        #expect(chosen.splices.contains("cut-5000"))
        _ = labels(leastWidth: 38, chosen: "cut-5000")
        #expect(measured < 1500)
    }

    @Test func aClickChoosesTheNearestSpliceWithinReach() {
        let places: [Double] = [10, 40, 50, 300]
        #expect(TimelineLayout.nearest(places, to: 21, within: 12) == 0)
        #expect(TimelineLayout.nearest(places, to: 22, within: 12) == nil)
        #expect(TimelineLayout.nearest(places, to: 44, within: 12) == 1)
        #expect(TimelineLayout.nearest(places, to: 46, within: 12) == 2)
        // Of two as near, the first.
        #expect(TimelineLayout.nearest(places, to: 45, within: 12) == 1)
        #expect(TimelineLayout.nearest(places, to: 400, within: 12) == nil)
        #expect(TimelineLayout.nearest(places, to: -1, within: 12) == 0)
        #expect(TimelineLayout.nearest([], to: 10, within: 12) == nil)
        #expect(TimelineLayout.nearest(places, to: .nan, within: 12) == nil)
        // Ten thousand splices: a search, not a walk.
        let many = (0..<10_000).map { Double($0) * 0.14 }
        #expect(TimelineLayout.nearest(many, to: 700.03, within: 12) == 5000)
    }

    @Test func aPressIsOnALineUpToAQuarterOfThePieceBesideIt() {
        // Handles at 0 and 400, and pieces of 100, 20, 180 and 100 pt between.
        let lines = [100.0, 120, 300]
        func line(_ x: Double) -> Int? { TimelineLayout.line(at: x, of: lines, from: 0, to: 400, within: 12) }
        #expect(line(89) == 0)
        #expect(line(87) == nil)
        // The narrow piece keeps its middle half.
        #expect(line(105) == 0)
        #expect(line(106) == nil)
        #expect(line(114) == nil)
        #expect(line(115) == 1)
        #expect(line(131) == 1)
        #expect(line(311) == 2)
        #expect(line(313) == nil)
        // A splice on the left handle can be pressed from outside it, where no piece is.
        #expect(TimelineLayout.line(at: -8, of: [0], from: 0, to: 400, within: 12) == 0)
        #expect(TimelineLayout.line(at: 8, of: [0], from: 0, to: 400, within: 12) == 0)
        #expect(TimelineLayout.line(at: 8, of: [0], from: 0, to: 20, within: 12) == nil)
        #expect(TimelineLayout.line(at: 8, of: [], from: 0, to: 20, within: 12) == nil)
    }

    @Test func splicesTooCloseToTellApartShareOnePlaceToPress() {
        let places = [-40.0, 10, 12, 13.9, 14, 600, 601, 1405, 1500]
        // Each is 4 pt or more from the last one that got a place.
        #expect(TimelineLayout.pressable(places, apart: 4) == [0, 1, 4, 5, 7, 8])
        // The selected splice keeps its place, and takes no one else's.
        #expect(TimelineLayout.pressable(places, apart: 4, keeping: [2]) == [0, 1, 2, 4, 5, 7, 8])
        // Ten thousand splices across the strip are a few hundred places, 4.06 pt apart.
        // Few of them get a button, also when the film is zoomed in and Tab goes to more.
        let many = (0..<10_000).map { Double($0) * 0.14 }
        #expect(TimelineLayout.pressable(many, apart: 4).count == 345)
        let film = TimelineFilm(Timeline(sourceDuration: .milliseconds(3_600_000)))
        let cuts = (0..<10_000).map { MediaTime.milliseconds($0 * 360) }
        var viewport = TimelineViewport()
        for closer in [1.0, 10] {
            viewport.zoom(by: closer, around: 700, film: film, in: 1400)
            let (scale, fit) = (viewport.scale(for: film, in: 1400), viewport.fit(for: film, in: 1400))
            #expect(TimelineLayout.pressable(cuts, scale: scale, fit: fit).count > 300)
            let buttons = TimelineLayout.inReach(
                partsAt: cuts, scale: scale, fit: fit, width: 1400, selected: [5], near: [5000])
            #expect(buttons.count <= 60 + 45)
            #expect(buttons.contains(5) && buttons.contains(5000))
        }
    }

    @Test func onALongFilmOnlyTheZoomsNearTheViewAreInReach() {
        // Every 50 pt from 1000 pt before the view, 21 of them in it.
        let places = (0..<100).map { Double($0) * 50 - 1000 }
        let all = Array(places.indices)
        func inReach(from left: Double, to right: Double, keeping: Set<Int> = [], near: Set<Int> = []) -> [Int] {
            TimelineLayout.inReach(
                all, at: places, from: left, to: right, most: 60, beyond: 2, keeping: keeping, near: near)
        }
        // The first and the last too, where Tab and VoiceOver come in.
        #expect(inReach(from: 0, to: 1000) == [0] + Array(18...42) + [99])
        // The selected one stays, and one that has the keyboard with the next few around it.
        #expect(inReach(from: 0, to: 1000, keeping: [70]) == [0] + Array(18...42) + [70, 99])
        #expect(inReach(from: 0, to: 1000, near: [70]) == [0] + Array(18...42) + Array(68...72) + [99])
        #expect(inReach(from: 0, to: 1000, near: [0, 99]) == [0, 1, 2] + Array(18...42) + [97, 98, 99])
        // With none in view, the next few either side.
        #expect(inReach(from: 10, to: 40) == [0, 19, 20, 21, 22, 99])
        #expect(inReach(from: 9000, to: 9100) == [0, 98, 99])
        #expect(inReach(from: -9100, to: -9000) == [0, 1, 99])
        // With more than 60 in view, only those 24 pt apart, so at most 58 across 1400 pt.
        let close = (0..<300).map { Double($0) * 4.6 }
        let spaced = TimelineLayout.inReach(Array(close.indices), at: close, from: 0, to: 1400)
        #expect(spaced == Array(stride(from: 0, to: 300, by: 6)) + [299])
        // Tab still goes to each one: the next few around the keyboard's are there.
        let around = TimelineLayout.inReach(Array(close.indices), at: close, from: 0, to: 1400, near: [100])
        #expect(around.filter { (85...115).contains($0) } == Array(90...110) + [114])
        // Few enough are all in reach.
        #expect(TimelineLayout.inReach(all, at: places, from: 0, to: 1000, most: 100) == all)
    }

    /// Tab goes from one splice or zoom to the next that has a button, and brings it into view.
    @Test(arguments: [(400, 40.0), (400, 1), (300, 8), (61, 1)])
    func tabStepsThroughEverySpliceAndZoomBothWays(count: Int, closer: Double) {
        let film = TimelineFilm(Timeline(sourceDuration: .milliseconds(3_600_000)))
        let starts = (0..<count).map { MediaTime.milliseconds(Int64($0) * 3_600_000 / Int64(count) + 500) }
        var viewport = TimelineViewport()
        viewport.zoom(by: closer, around: 700, film: film, in: 1400)
        let fit = closer > 1 ? TimelineScale(fitting: film, in: 1400) : nil
        func buttons(near zoom: Int?) -> [Int] {
            TimelineLayout.inReach(
                partsAt: starts, scale: viewport.scale(for: film, in: 1400), fit: fit, width: 1400, selected: [],
                near: zoom.map { [$0] } ?? [])
        }
        let every = TimelineLayout.pressable(
            starts, scale: viewport.scale(for: film, in: 1400), fit: fit)
        for order in [every, every.reversed()] {
            var reached: [Int] = []
            var zoom = order.first == 0 ? buttons(near: nil).first : buttons(near: nil).last
            while let now = zoom, reached.count <= count {
                reached.append(now)
                viewport.reveal(starts[now], film: film, in: 1400, isPlaying: false)
                let shown = buttons(near: now)
                #expect(shown.count <= 60 + 45)
                zoom = order.first == 0 ? shown.first { $0 > now } : shown.last { $0 < now }
            }
            // At the fit some share a place, and one that has the keyboard gives its up.
            #expect(Set(reached).isSuperset(of: every))
            if closer > 1 { #expect(reached == Array(0..<count) || reached == (0..<count).reversed()) }
        }
    }

    @Test func aPatternIsCountedOnlyWhereItShows() {
        // Perforations 7 pt wide every 16 pt from the film's left end, in a 1400 pt view.
        let fitted = TimelineLayout.repeats(from: 0, every: 16, reach: 0...7, showingFrom: -12, to: 1412)
        #expect(fitted == 0..<89)
        // A day of film at 600 pt a second, scrolled to its middle: still one view's worth.
        let far = TimelineLayout.repeats(from: -25_920_000, every: 16, reach: 0...7, showingFrom: -12, to: 1412)
        #expect(far == 1_619_999..<1_620_089)
        // One that only reaches into the view from the left counts; one that ends before it does not.
        #expect(TimelineLayout.repeats(from: -20, every: 16, reach: 0...7, showingFrom: -12, to: 0) == 1..<2)
        #expect(TimelineLayout.repeats(from: -20, every: 16, reach: 0...7, showingFrom: -13, to: 0) == 0..<2)
        // Stripes lean back by the film's height, so they are counted from further right.
        #expect(TimelineLayout.repeats(from: 0, every: 12, reach: -79...3, showingFrom: 100, to: 200) == 9..<24)
        // Nothing shows, or the numbers are no use: no marks, and never an endless count.
        #expect(TimelineLayout.repeats(from: 2000, every: 16, reach: 0...7, showingFrom: -12, to: 1412).isEmpty)
        #expect(TimelineLayout.repeats(from: 0, every: 0, reach: 0...7, showingFrom: 0, to: 1400).isEmpty)
        #expect(TimelineLayout.repeats(from: .nan, every: 16, reach: 0...7, showingFrom: 0, to: 1400).isEmpty)
        #expect(TimelineLayout.repeats(from: -1e300, every: 1e-3, reach: 0...7, showingFrom: 0, to: 1400).isEmpty)
        let most = TimelineLayout.repeats(from: 0, every: 1e-6, reach: 0...7, showingFrom: 0, to: 1400)
        #expect(most.count == 100_001)
    }

    @Test func aClickFindsTheBoxUnderItOrTheNearestInReach() {
        let boxes = [(left: 10.0, right: 50.0), (left: 40, right: 80), (left: 90, right: 95)]
        #expect(TimelineLayout.box(at: 20, in: boxes, within: 4) == 0)
        // Where two overlap it is the later one, which is on top.
        #expect(TimelineLayout.box(at: 45, in: boxes, within: 4) == 1)
        #expect(TimelineLayout.box(at: 83, in: boxes, within: 4) == 1)
        #expect(TimelineLayout.box(at: 87, in: boxes, within: 4) == 2)
        #expect(TimelineLayout.box(at: 85, in: boxes, within: 4) == nil)
        #expect(TimelineLayout.box(at: .nan, in: boxes, within: 4) == nil)
        #expect(TimelineLayout.box(at: 20, in: [], within: 4) == nil)
    }
}

extension TimelineLayout {
    /// The layout with every label's width known up front, as the tests above write it.
    static func labels(
        splices: [(id: String, x: Double, width: Double)], chosen: String?, gap: Double, clearFrom: Double,
        clearTo: Double
    ) -> Labels {
        labels(
            splices: splices.map { ($0.id, $0.x) }, leastWidth: 0, width: { splices[$0].width }, chosen: chosen,
            gap: gap, clearFrom: clearFrom, clearTo: clearTo)
    }
}

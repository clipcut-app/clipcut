import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineFilmTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }
    func cut(_ id: String, _ start: Double, _ end: Double) -> Timeline.Cut {
        Timeline.Cut(id: id, range: range(start, end))
    }

    @Test func anUntouchedRecordingIsOnePieceOfFilmFromEndToEnd() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42)))
        #expect(film.length == seconds(42))
        #expect(film.start == .zero)
        #expect(film.end == seconds(42))
        #expect(film.window == range(0, 42))
        #expect(film.finished == seconds(42))
        #expect(film.splices.isEmpty)
        #expect(film.position(ofSource: seconds(12.4)) == seconds(12.4))
        #expect(film.sourceTime(at: seconds(12.4), side: .earliest) == seconds(12.4))
        #expect(film.sourceTime(at: seconds(12.4), side: .latest) == seconds(12.4))
    }

    @Test func aCutClosesUpAndLeavesASpliceAtTheJoin() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), cuts: [cut("cut-1", 10, 14.2)]))
        #expect(film.length == seconds(37.8))
        #expect(film.splices == [.init(id: "cut-1", position: seconds(10), removed: range(10, 14.2), cuts: ["cut-1"])])
        // Footage after the cut moves left by its length; a moment inside it is at the join.
        #expect(film.position(ofSource: seconds(20)) == seconds(15.8))
        #expect(film.position(ofSource: seconds(12)) == seconds(10))
        // Two moments share the join.
        #expect(film.sourceTime(at: seconds(10), side: .earliest) == seconds(10))
        #expect(film.sourceTime(at: seconds(10), side: .latest) == seconds(14.2))
        #expect(film.sourceTime(at: seconds(15.8), side: .earliest) == seconds(20))
        #expect(film.sourceTime(at: seconds(9), side: .latest) == seconds(9))
    }

    @Test func theTrimmedEndsStayOnTheFilmOutsideTheHandles() {
        let timeline = Timeline(sourceDuration: seconds(42), trim: range(1.8, 40), cuts: [cut("cut-1", 10, 14.2)])
        let film = TimelineFilm(timeline)
        #expect(film.length == seconds(37.8))
        #expect(film.start == seconds(1.8))
        #expect(film.end == seconds(35.8))
        #expect(film.trimmedFromStart == seconds(1.8))
        #expect(film.trimmedFromEnd == seconds(2))
        #expect(film.finished == timeline.outputDuration)
        // The ruler's 00:00 is the left handle.
        #expect(film.outputTime(at: seconds(1.8)) == .zero)
        #expect(film.outputTime(at: seconds(10)) == seconds(8.2))
        #expect(film.position(ofOutput: seconds(8.2)) == seconds(10))
        // A place in a trimmed end counts as its handle, and so does a time past the end.
        #expect(film.outputTime(at: seconds(0.5)) == .zero)
        #expect(film.outputTime(at: seconds(37)) == seconds(34))
        #expect(film.position(ofOutput: seconds(99)) == seconds(35.8))
    }

    @Test func outputTimesAgreeWithTheTimelinesOwnMap() throws {
        let timeline = Timeline(
            sourceDuration: seconds(60), trim: range(3, 55),
            cuts: [cut("cut-1", 10, 14), cut("cut-2", 30, 31.5), cut("cut-3", 50, 58)])
        let film = TimelineFilm(timeline)
        let map = timeline.makeMap()
        #expect(film.finished == map.outputDuration)
        for tenth in 0..<Int(map.outputDuration.seconds * 10) {
            let output = seconds(Double(tenth) / 10)
            let source = try #require(map.sourceTime(atOutput: output))
            #expect(film.sourceTime(at: film.position(ofOutput: output), side: .latest) == source)
            #expect(film.outputTime(at: film.position(ofSource: source)) == output)
        }
    }

    @Test func cutsThatOverlapOrTouchAreOneSplice() {
        let film = TimelineFilm(
            Timeline(
                sourceDuration: seconds(42),
                cuts: [cut("cut-2", 12, 20), cut("cut-1", 10, 14), cut("cut-3", 20, 21), cut("cut-4", 30, 31)]))
        #expect(film.splices.map(\.id) == ["cut-1", "cut-4"])
        #expect(film.splices[0].cuts == ["cut-1", "cut-2", "cut-3"])
        #expect(film.splices[0].removed == range(10, 21))
        #expect(film.splices[1].position == seconds(19))
        #expect(film.length == seconds(30))
    }

    @Test func aSpliceKeepsItsIDWhateverOrderItsCutsAreStoredIn() {
        let cuts = [cut("cut-7", 10, 14), cut("cut-3", 10, 12), cut("cut-5", 10, 20)]
        for order in [cuts, cuts.reversed(), [cuts[1], cuts[2], cuts[0]]] {
            let film = TimelineFilm(Timeline(sourceDuration: seconds(42), cuts: order))
            #expect(film.splices.map(\.id) == ["cut-3"])
            #expect(film.splices[0].cuts == ["cut-3", "cut-5", "cut-7"])
        }
    }

    @Test func aSpliceKeepsItsIDWhenALaterCutStartsWhereItDoes() {
        // `cut-10` sorts before `cut-9` as text, and is the newer of the two.
        let cuts = [cut("cut-9", 10, 14), cut("cut-10", 10, 16)]
        for order in [cuts, cuts.reversed()] {
            let film = TimelineFilm(Timeline(sourceDuration: seconds(42), cuts: order))
            #expect(film.splices.map(\.id) == ["cut-9"])
            #expect(film.splices[0].cuts == ["cut-9", "cut-10"])
        }
    }

    @Test func aSpliceShowsOnlyWhatItTakesOutBetweenTheHandles() {
        // One cut is wholly in the trimmed start, one straddles the right handle.
        let timeline = Timeline(
            sourceDuration: seconds(42), trim: range(8, 30), cuts: [cut("cut-1", 2, 4), cut("cut-2", 28, 33)])
        let film = TimelineFilm(timeline)
        #expect(film.splices == [.init(id: "cut-2", position: seconds(26), removed: range(28, 30), cuts: ["cut-2"])])
        // Both are still closed up, so the handles do not jump when a trim passes a cut.
        #expect(film.length == seconds(35))
        #expect(film.start == seconds(6))
        #expect(film.end == seconds(26))
        #expect(film.finished == timeline.outputDuration)
    }

    @Test func aSpliceLeavesOutACutInATrimmedEndThatTouchesIt() {
        let film = TimelineFilm(
            Timeline(sourceDuration: seconds(42), trim: range(8, 30), cuts: [cut("cut-1", 2, 8), cut("cut-2", 8, 12)]))
        #expect(film.splices == [.init(id: "cut-2", position: seconds(2), removed: range(8, 12), cuts: ["cut-2"])])
    }

    @Test func aHandleInsideACutSitsAtItsSpliceAndKeepsItsOwnTime() {
        // Set from outside the editor: both handles are inside a cut.
        let timeline = Timeline(
            sourceDuration: seconds(60), trim: range(8, 55), cuts: [cut("cut-1", 2, 10), cut("cut-2", 50, 58)])
        let film = TimelineFilm(timeline)
        #expect(film.window == range(8, 55))
        #expect(film.start == seconds(2))
        #expect(film.end == seconds(42))
        #expect(film.finished == timeline.outputDuration)
        #expect(film.splices.map(\.removed) == [range(8, 10), range(50, 55)])
        // The film only knows the cut's edges there, not the trim's own time.
        #expect(film.sourceTime(at: film.start, side: .earliest) == seconds(2))
        #expect(film.sourceTime(at: film.start, side: .latest) == seconds(10))
    }

    @Test func cutsAtTheEdgesOfTheRecording() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(10), cuts: [cut("cut-1", 0, 2), cut("cut-2", 9, 10)]))
        #expect(film.length == seconds(7))
        #expect(film.splices.map(\.position) == [.zero, seconds(7)])
        #expect(film.sourceTime(at: .zero, side: .earliest) == .zero)
        #expect(film.sourceTime(at: .zero, side: .latest) == seconds(2))
        #expect(film.sourceTime(at: seconds(7), side: .earliest) == seconds(9))
        #expect(film.sourceTime(at: seconds(7), side: .latest) == seconds(10))
        #expect(film.position(ofSource: seconds(1)) == .zero)
        #expect(film.position(ofSource: seconds(9.5)) == seconds(7))
        // Places off the strip count as its ends.
        #expect(film.sourceTime(at: seconds(-1), side: .latest) == seconds(2))
        #expect(film.sourceTime(at: seconds(8), side: .earliest) == seconds(9))
    }

    @Test func cutsOutsideTheRecordingAreLeftOut() {
        let film = TimelineFilm(
            Timeline(sourceDuration: seconds(10), cuts: [cut("cut-1", 8, 15), cut("cut-2", 12, 13)]))
        #expect(film.length == seconds(8))
        #expect(film.splices.map(\.cuts) == [["cut-1"]])
        #expect(film.splices[0].removed == range(8, 10))
    }

    @Test func aRecordingCutAwayWholeHasNoFilm() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(10), cuts: [cut("cut-1", 0, 10)]))
        #expect(film.length == .zero)
        #expect(film.finished == .zero)
        #expect(film.sourceTime(at: .zero, side: .earliest) == .zero)
        #expect(film.sourceTime(at: .zero, side: .latest) == seconds(10))
        #expect(film.position(ofSource: seconds(5)) == .zero)
    }

    @Test func tenThousandCutsMapWithoutWalkingThemAll() {
        // Every other 10 ms of 200 s is cut: the largest number of cuts a project may hold.
        let cuts = (0..<10_000).map { cut("cut-\($0)", Double($0) * 0.02, Double($0) * 0.02 + 0.01) }
        let film = TimelineFilm(Timeline(sourceDuration: seconds(200), cuts: cuts))
        #expect(film.length == seconds(100))
        #expect(film.splices.count == 10_000)
        #expect(film.position(ofSource: seconds(150.015)) == seconds(75.005))
        #expect(film.sourceTime(at: seconds(75.005), side: .latest) == seconds(150.015))
        #expect(film.sourceTime(at: seconds(75), side: .earliest) == seconds(150))
        #expect(film.sourceTime(at: seconds(75), side: .latest) == seconds(150.01))
    }

    @Test func splitsShowInOrderBetweenTheHandlesAndOutsideCuts() {
        let splits = [(1, 30.0), (2, 6), (3, 1), (4, 2), (5, 10), (6, 12), (7, 14), (8, 38), (9, 40)].map {
            Timeline.Split(id: "split-\($0)", time: seconds($1))
        }
        let timeline = Timeline(
            sourceDuration: seconds(42), trim: range(2, 38), cuts: [cut("cut-1", 10, 14)], splits: splits)
        let film = TimelineFilm(timeline)
        // Only the two in the kept footage: on a handle or the edge of a cut there is a line already.
        #expect(
            film.splits == [
                TimelineFilm.Split(id: "split-2", position: seconds(6)),
                TimelineFilm.Split(id: "split-1", position: seconds(26)),
            ])
        #expect(film.lines == [seconds(6), seconds(10), seconds(26)])
        let edges: [Double] = [2, 6, 10, 26, 34]
        #expect(
            film.playedPieces
                == zip(edges, edges.dropFirst()).map { TimelineMark(start: seconds($0), end: seconds($1)) })
        // The film is drawn as if they weren't there.
        var plain = timeline
        plain.splits = []
        #expect(film.runs == TimelineFilm(plain).runs)
    }

    @Test func aFilmThatIsNotCutIsOnePiece() {
        let film = TimelineFilm(Timeline(sourceDuration: seconds(42), trim: range(2, 38)))
        #expect(film.playedPieces == [TimelineMark(start: seconds(2), end: seconds(38))])
    }
}

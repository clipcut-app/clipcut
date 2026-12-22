import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineFramesTests {
    func seconds(_ value: Double) -> MediaTime { MediaTime(nanoseconds: Int64((value * 1000).rounded()) * 1_000_000) }
    /// The last moment of footage that ends at `value`, which itself is the next's first.
    func justBefore(_ value: Double) -> MediaTime { seconds(value) - MediaTime(nanoseconds: 1) }
    func range(_ start: Double, _ end: Double) -> TimeRange { TimeRange(start: seconds(start), end: seconds(end)) }
    func film(cut: TimeRange? = nil, trim: TimeRange? = nil) -> TimelineFilm {
        let cuts = cut.map { [Timeline.Cut(id: "cut-1", range: $0)] } ?? []
        return TimelineFilm(Timeline(sourceDuration: seconds(40), trim: trim, cuts: cuts))
    }
    /// 35 pt a second, and a frame every 70 pt: two seconds of film each.
    let scale = TimelineScale(pointsPerSecond: 35, origin: 0)

    @Test func framesRunAlongTheFilmEachShowingTheMomentAtItsLeftEdge() {
        let places = FilmFrameLayout.places(on: film(), scale: scale, frameWidth: 70, from: -12, to: 1412)
        // From 6 pt in to 6 pt from the end, 68 pt wide with 2 pt between, the last cut off.
        #expect(places.count == 20)
        let edges: [Double] = (0..<20).map { 6 + Double($0) * 70 }
        #expect(places.map(\.x) == edges)
        #expect(places.dropLast().allSatisfy { $0.width == 68 })
        #expect(places.last?.width == 58)
        // Moments on a 2 s grid.
        let moments: [MediaTime] = (0..<20).map { seconds(Double($0) * 2) }
        #expect(places.map(\.moment) == moments)
        // A frame from up to half a step before can stand for each, but none from before the film.
        let earliest: [MediaTime] = [seconds(0)] + (1..<20).map { seconds(Double($0) * 2 - 1) }
        #expect(places.map(\.earliest) == earliest)
        // Until its own is read, a frame within one place's length of film stands in.
        #expect(places[0].near == seconds(0)...seconds(2))
        #expect(places[7].near == seconds(12)...seconds(16))
        #expect(places[19].near == seconds(36)...justBefore(40))
    }

    @Test func eachPieceOfFilmStartsItsOwnRunAfterTheFootageTakenOut() {
        // 10 to 14 s is cut: the splice is at 350 pt and the second piece shows from 14 s.
        let places = FilmFrameLayout.places(
            on: film(cut: range(10, 14)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        let second: [Double] = (0..<13).map { 356 + Double($0) * 70 }
        let edges: [Double] = [6, 76, 146, 216, 286] + second
        #expect(places.map(\.x) == edges)
        #expect(places[4].width == 58)
        #expect(places[5].moment == seconds(14))
        #expect(places[6].moment == seconds(16))
        #expect(places.last?.moment == seconds(38))
        // A piece that starts between two grid moments shows nothing from before itself,
        // nor does a frame from the footage taken out stand in.
        let odd = FilmFrameLayout.places(
            on: film(cut: range(10, 15)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        #expect(odd[4].moment == seconds(8))
        #expect(odd[4].near == seconds(6)...justBefore(10))
        #expect(odd[5].moment == seconds(16))
        #expect(odd[6].moment == seconds(18))
        #expect(odd[5].earliest == seconds(15))
        #expect(odd[5].near == seconds(15)...seconds(18))
        // The end handle is dragged in a little: every frame stays the one it was.
        let dragged = FilmFrameLayout.places(
            on: film(cut: range(10, 15), trim: range(0, 39.9)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        #expect(dragged.map(\.moment) == odd.map(\.moment))
        // The start handle is dragged in: the first frame changes only at a step of the grid.
        let started = FilmFrameLayout.places(
            on: film(trim: range(0.3, 40)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        let further = FilmFrameLayout.places(
            on: film(trim: range(1.7, 40)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        #expect(started.first?.moment == seconds(2))
        #expect(further.first?.moment == seconds(2))
        #expect(further.first?.earliest == seconds(1.7))
        // Trimmed ends have no frames: the first is 6 pt inside the left handle.
        let trimmed = FilmFrameLayout.places(
            on: film(trim: range(4, 30)), scale: scale, frameWidth: 70, from: -12, to: 1412)
        let first = FilmFramePlace(
            x: 146, width: 68, moment: seconds(4), earliest: seconds(4), near: seconds(4)...seconds(6))
        #expect(trimmed.first == first)
        #expect(trimmed.last?.x == 986)
        #expect(trimmed.last?.width == 58)
    }

    @Test func onlyFramesThatShowAreLaidOutHoweverLongTheFilm() {
        // 140 pt a second, scrolled so 20 s is at the left edge: half a second a frame.
        let zoomed = TimelineScale(pointsPerSecond: 140, origin: -2800)
        let places = FilmFrameLayout.places(on: film(), scale: zoomed, frameWidth: 70, from: -12, to: 1412)
        #expect(places.count == 22)
        let first = FilmFramePlace(
            x: -64, width: 68, moment: seconds(19.5), earliest: seconds(19.25), near: seconds(19)...seconds(20))
        #expect(places.first == first)
        #expect(places.last?.x == 1406)
        // A day of film at the closest zoom is still one view's worth, and never over the most.
        let day = TimelineFilm(Timeline(sourceDuration: ProjectLimits.maxDuration))
        let far = TimelineScale(pointsPerSecond: 600, origin: -25_920_000)
        let ofADay = FilmFrameLayout.places(on: day, scale: far, frameWidth: 70, from: -12, to: 1412)
        #expect(ofADay.count == 21)
        let capped = FilmFrameLayout.places(on: film(), scale: scale, frameWidth: 70, from: -12, to: 1412, most: 7)
        #expect(capped.count == 7)
        // Frames too narrow to see, or a width that is no number, are none.
        let narrow = FilmFrameLayout.places(on: film(), scale: scale, frameWidth: 3, from: -12, to: 1412)
        let noNumber = FilmFrameLayout.places(on: film(), scale: scale, frameWidth: .nan, from: -12, to: 1412)
        #expect(narrow.isEmpty && noNumber.isEmpty)
    }

    @Test func aFrameReadForAMomentNearbyStandsInUntilAPlacesOwnIsRead() {
        let place = FilmFramePlace(
            x: 0, width: 68, moment: seconds(16), earliest: seconds(15), near: seconds(15)...seconds(18))
        func standIn(_ read: [Double]) -> MediaTime? {
            FilmFrameLayout.standIn(for: place, among: read.map { seconds($0) })
        }
        #expect(standIn([]) == nil)
        #expect(standIn([2, 14.9, 18.5, 30]) == nil)
        // The nearest in range, on either side.
        #expect(standIn([2, 15.5, 30]) == seconds(15.5))
        #expect(standIn([2, 17.5, 30]) == seconds(17.5))
        #expect(standIn([15.2, 15.5, 17, 17.5]) == seconds(15.5))
        #expect(standIn([15, 16.4, 18]) == seconds(16.4))
        #expect(standIn([14, 16, 17]) == seconds(16))
        // One out of range is passed over for one in range that is further off.
        #expect(standIn([14.9, 17.9]) == seconds(17.9))
        // So is one that can't show there.
        let read = [15.2, 15.5, 16.4, 17].map { seconds($0) }
        #expect(FilmFrameLayout.standIn(for: place, among: read) { $0 < seconds(15.5) } == seconds(15.2))
        #expect(FilmFrameLayout.standIn(for: place, among: read) { $0 > seconds(16.5) } == seconds(17))
        #expect(FilmFrameLayout.standIn(for: place, among: read) { _ in false } == nil)
    }

    @Test func aFrameStaysWhileTheHandleIsDraggedButNotFromACut() throws {
        // Read at 5 s for the moment at 6 s, with the handle at 4 s.
        for (trim, uncut) in [(4.0, 0.0), (5.5, 0), (5.9, 0)] {
            let trimmed = FilmFrameLayout.places(
                on: film(trim: range(trim, 30)), scale: scale, frameWidth: 70, from: -12, to: 1412)
            let place = try #require(trimmed.first)
            #expect(place.uncutFrom == seconds(uncut))
            #expect(place.canShow(from: seconds(5), earliest: seconds(4)))
        }
        // 1 to 5.2 s is cut, before the handle or across it.
        for trim in [3, 5.5] {
            let cut = FilmFrameLayout.places(
                on: film(cut: range(1, 5.2), trim: range(trim, 30)), scale: scale, frameWidth: 70, from: -12, to: 1412)
            let place = try #require(cut.first)
            #expect(place.uncutFrom == seconds(5.2))
            #expect(!place.canShow(from: seconds(5), earliest: seconds(4)))
        }
    }

    @Test func aPictureFromBeforeAPieceShowsOnlyWhenItWasReadForIt() {
        let place = FilmFramePlace(
            x: 0, width: 68, moment: seconds(15), earliest: seconds(14), near: seconds(14)...seconds(16),
            uncutFrom: seconds(14))
        #expect(place.canShow(from: seconds(14.5), earliest: seconds(13)))
        #expect(place.canShow(from: seconds(14), earliest: seconds(12)))
        // The frame on screen when the piece starts began before it.
        #expect(place.canShow(from: seconds(13.9), earliest: seconds(14)))
        // Read while playing, before the cut.
        #expect(!place.canShow(from: seconds(13.9), earliest: seconds(13)))
    }

    @Test func theGridDoublesFromAnEighthOfASecondWhileAFrameCoversIt() {
        #expect(FilmFrameLayout.step(forSeconds: 0.05) == seconds(0.125))
        #expect(FilmFrameLayout.step(forSeconds: 0.26) == seconds(0.25))
        #expect(FilmFrameLayout.step(forSeconds: 2) == seconds(2))
        #expect(FilmFrameLayout.step(forSeconds: 3.99) == seconds(2))
        #expect(FilmFrameLayout.step(forSeconds: 1e12) == seconds(131_072))
        #expect(FilmFrameLayout.step(forSeconds: .nan) == seconds(0.125))
        #expect(FilmFrameLayout.step(forSeconds: -4) == seconds(0.125))
    }

    @Test func whilePlayingAFrameMayBeFromTheKeyFrameBeforeIt() {
        // 10 to 14 s is cut. At 300 pt a second a place covers a quarter of a second.
        let film = self.film(cut: range(10, 14))
        let scale = TimelineScale(pointsPerSecond: 300, origin: -2700)
        func places(isPlaying: Bool) -> [FilmFramePlace] {
            FilmFrameLayout.places(
                on: film, scale: scale, frameWidth: 75, from: -12, to: 1412, isPlaying: isPlaying)
        }
        let (paused, playing) = (places(isPlaying: false), places(isPlaying: true))
        #expect(paused.count > 15)
        #expect(paused.map(\.moment) == playing.map(\.moment))
        for place in paused { #expect(place.moment - place.earliest <= seconds(0.125)) }
        // Two seconds back, the time from one key frame to the next, but not into the cut.
        for place in playing {
            let first = place.moment < seconds(10) ? seconds(0) : seconds(14)
            #expect(place.earliest == max(place.moment - seconds(2), first))
            #expect(place.uncutFrom == first)
        }
        #expect(playing.contains { $0.earliest == seconds(14) })
        // Zoomed out, half a place's step is further back than that, playing or not.
        let far = TimelineScale(pointsPerSecond: 5, origin: 0)
        #expect(
            FilmFrameLayout.places(on: film, scale: far, frameWidth: 75, from: 0, to: 200, isPlaying: true)
                == FilmFrameLayout.places(on: film, scale: far, frameWidth: 75, from: 0, to: 200))
    }

    @Test func whatFailsIsTriedThreeTimesARoundApart() {
        var tries = FilmFrameTries<Int>()
        #expect(tries.canTry(1) && !tries.isWaiting(1))
        for round in 1...3 {
            tries.failed(1)
            // Not again in the same round, and after the third not at all.
            #expect(!tries.canTry(1))
            #expect(tries.isWaiting(1) == (round < 3))
            tries.startRound()
            #expect(tries.canTry(1) == (round < 3))
        }
        #expect(tries.canTry(2))
        // Two failures, a success, and the next failure is the first again.
        for _ in 0..<2 {
            tries.failed(2)
            tries.startRound()
        }
        tries.succeeded(2)
        tries.failed(2)
        #expect(tries.isWaiting(2))
    }

    @Test func aViewWhereEverythingFailsIsGivenUp() {
        var tries = FilmFrameTries<Int>()
        // Other views before it have failed too, so what is kept runs over on the way.
        for key in 10_000..<13_500 { tries.failed(key) }
        var reads = 0
        for _ in 0..<20 {
            for key in 0..<1000 where tries.canTry(key) {
                tries.failed(key)
                reads += 1
            }
            guard (0..<1000).contains(where: { tries.isWaiting($0) }) else { break }
            tries.startRound()
        }
        #expect(reads >= 3000 && reads < 5000, "\(reads)")
        #expect(!(0..<1000).contains { tries.canTry($0) })
    }
}

import Synchronization
import Testing

@testable import ClipCutCapture

struct FirstPictureWatchTests {
    /// What came of the looks: those that asked, how many there were, and whether the watch
    /// was content.
    private struct Looks: Equatable {
        var asked: [Int] = []
        var count = 0
        var isContent = false
    }

    /// Looks until the picture has come, which it does at the look numbered `pictureAt`.
    /// There can be one from the look `shownFrom` on.
    private func follow(pictureAt: Int?, endAt: Int? = nil, shownFrom: Int = 1) async -> Looks {
        var looks = Looks()
        looks.isContent = await FirstPictureWatch.follow {
            looks.count >= pictureAt ?? .max
        } canShow: {
            looks.count >= shownFrom
        } ask: {
            looks.asked.append(looks.count)
        } wait: {
            if looks.count == endAt { throw CancellationError() }
            looks.count += 1
        }
        return looks
    }

    @Test func aRecordingWithItsPictureIsLookedAtOnce() async {
        #expect(await follow(pictureAt: 1) == Looks(count: 1, isContent: true))
    }

    @Test func thePictureIsAskedForUntilItComes() async {
        #expect(await follow(pictureAt: 2) == Looks(asked: [1], count: 2, isContent: true))
        #expect(await follow(pictureAt: 11) == Looks(asked: [1, 5, 9], count: 11, isContent: true))
    }

    @Test func aPictureThatNeverComesIsGivenUp() async {
        let asked = Array(stride(from: 1, through: 37, by: 4))
        #expect(await follow(pictureAt: nil) == Looks(asked: asked, count: 40, isContent: false))
        #expect(await follow(pictureAt: 40) == Looks(asked: asked, count: 40, isContent: true))
    }

    /// A window minimised before its first picture is recorded once it is back.
    @Test func aPictureThatCannotBeThereYetIsWaitedFor() async {
        #expect(await follow(pictureAt: 502, shownFrom: 500) == Looks(asked: [500], count: 502, isContent: true))
        #expect(await follow(pictureAt: nil, shownFrom: 500).count == 539)
    }

    @Test func theEndOfTheRecordingIsNoFailure() async {
        #expect(await follow(pictureAt: nil, endAt: 2) == Looks(asked: [1], count: 2, isContent: true))
    }

    /// The first ask is never answered. The later ones are made all the same, and the
    /// recording's end reaches them all.
    @Test(.timeLimit(.minutes(1))) func anAskThatIsNeverAnsweredHoldsUpNothing() async throws {
        let asks = Atomic(0)
        let (cancelled, cancel) = AsyncStream.makeStream(of: Void.self)
        let watch = FirstPictureWatch()
        watch.prepare(pause: .milliseconds(1), canShow: { true }) { _ in
            asks.add(1, ordering: .relaxed)
            try? await Task.sleep(for: .seconds(600))
            cancel.yield()
        }
        await withCheckedContinuation { given in
            watch.start(hasPicture: { false }) { given.resume() }
        }
        while asks.load(ordering: .relaxed) < 10 { try await Task.sleep(for: .milliseconds(1)) }
        watch.end()
        var ended = 0
        for await _ in cancelled {
            ended += 1
            if ended == 10 { break }
        }
        #expect(asks.load(ordering: .relaxed) == 10)
    }

    @Test func nothingIsAskedAfterTheEnd() async throws {
        let watch = FirstPictureWatch()
        watch.prepare(pause: .milliseconds(1), canShow: { true }) { _ in Issue.record("asked after the end") }
        watch.end()
        watch.prepare(pause: .milliseconds(1), canShow: { true }) { _ in Issue.record("asked after the end") }
        watch.start(hasPicture: { false }) { Issue.record("failed after the end") }
        try await Task.sleep(for: .milliseconds(200))
    }

    /// What is filmed can change while the picture is waited for: icons left out, for one. An
    /// ask from before the change is told that its picture isn't wanted any more.
    @Test(.timeLimit(.minutes(1))) func onlyTheNewestWayToAskCounts() async throws {
        typealias Asked = (name: String, isCurrent: @Sendable () -> Bool)
        let watch = FirstPictureWatch()
        let (asked, ask) = AsyncStream.makeStream(of: Asked.self)
        watch.prepare(pause: .milliseconds(1), canShow: { true }) { ask.yield(("before", $0)) }
        watch.start(hasPicture: { false }) {}
        var asks = asked.makeAsyncIterator()
        let before = try #require(await asks.next())
        #expect(before.name == "before" && before.isCurrent())
        watch.prepare(pause: .milliseconds(1), canShow: { true }) { ask.yield(("after", $0)) }
        #expect(!before.isCurrent())
        var after = before
        while after.name != "after", let next = await asks.next() { after = next }
        #expect(after.name == "after" && after.isCurrent())
        watch.end()
        #expect(!after.isCurrent())
    }
}

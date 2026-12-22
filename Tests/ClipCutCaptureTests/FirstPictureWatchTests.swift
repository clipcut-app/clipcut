import Synchronization
import Testing

@testable import ClipCutCapture

struct FirstPictureWatchTests {
    /// Looks until the picture has come, which it does at the look numbered `pictureAt`.
    private func follow(pictureAt: Int?, endAt: Int? = nil) async -> (asked: [Int], looks: Int, came: Bool) {
        var look = 0
        var asked: [Int] = []
        let came = await FirstPictureWatch.follow {
            look >= pictureAt ?? .max
        } ask: {
            asked.append(look)
        } wait: {
            if look == endAt { throw CancellationError() }
            look += 1
        }
        return (asked, look, came)
    }

    @Test func aRecordingWithItsPictureIsLookedAtOnce() async {
        let result = await follow(pictureAt: 1)
        #expect(result == ([], 1, true))
    }

    @Test func thePictureIsAskedForUntilItComes() async {
        let result = await follow(pictureAt: 4)
        #expect(result == ([1, 2, 3], 4, true))
    }

    @Test func aPictureThatNeverComesIsGivenUp() async {
        let result = await follow(pictureAt: nil)
        #expect(result == (Array(1..<FirstPictureWatch.looks), FirstPictureWatch.looks, false))
        // It can still come in answer to the last ask.
        #expect(await follow(pictureAt: FirstPictureWatch.looks).came)
    }

    @Test func theEndOfTheRecordingIsNoFailure() async {
        let result = await follow(pictureAt: nil, endAt: 2)
        #expect(result == ([1, 2], 2, true))
    }

    /// The system can take long to answer, and one question at a time is enough.
    @Test(.timeLimit(.minutes(1))) func anAskThatTakesLongIsNotRepeatedMeanwhile() async {
        let asks = Atomic(0)
        let watch = FirstPictureWatch()
        watch.prepare(pause: .milliseconds(1)) {
            asks.add(1, ordering: .relaxed)
            try? await Task.sleep(for: .seconds(600))
        }
        await withCheckedContinuation { given in
            watch.start(hasPicture: { false }) { given.resume() }
        }
        #expect(asks.load(ordering: .relaxed) == 1)
    }

    @Test func nothingIsAskedAfterTheEnd() async throws {
        let watch = FirstPictureWatch()
        watch.prepare(pause: .milliseconds(1)) { Issue.record("asked after the end") }
        watch.end()
        watch.start(hasPicture: { false }) { Issue.record("failed after the end") }
        try await Task.sleep(for: .milliseconds(200))
    }
}

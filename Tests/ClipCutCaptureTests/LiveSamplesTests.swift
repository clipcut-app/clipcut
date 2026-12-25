import ClipCutCore
import CoreVideo
import Synchronization
import Testing

@testable import ClipCutCapture

/// The rules of `CaptureSource`, as the channel behind every live source keeps them.
@Suite struct LiveSamplesTests {
    enum Seen: Equatable {
        case frame(MediaTime)
        case event(InputEvent)
        case end
        case failure(CaptureError)
    }

    final class EndCount: Sendable {
        let value = Atomic(0)
    }

    /// A channel and how many times it told its source that the samples ended.
    struct Fixture {
        let ends = EndCount()
        let channel: SampleChannel

        init(eventBacklog: Int = SampleChannel.eventBacklog) {
            channel = SampleChannel(eventBacklog: eventBacklog) { [ends] in ends.value.add(1, ordering: .relaxed) }
        }

        var endCount: Int { ends.value.load(ordering: .relaxed) }
    }

    func pictures(_ count: Int, width: Int = 64) async throws -> [CVPixelBuffer] {
        var pictures: [CVPixelBuffer] = []
        let source = try SyntheticCaptureSource(.init(width: width, height: 16, framesPerSecond: 30, frameCount: count))
        for try await sample in try await source.start() {
            if case .frame(let frame) = sample { pictures.append(frame.pixelBuffer) }
        }
        return pictures
    }

    func frame(_ milliseconds: Int64, _ picture: CVPixelBuffer) -> CaptureFrame {
        CaptureFrame(time: .milliseconds(milliseconds), pixelBuffer: picture)
    }

    func move(_ milliseconds: Int64) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: .move(x: Double(milliseconds), y: 0))
    }

    /// Reads up to `count` samples, stopping early at the end of the samples.
    func read(_ iterator: inout LiveSamples.Iterator, _ count: Int) async -> [Seen] {
        var seen: [Seen] = []
        for _ in 0..<count {
            do throws(CaptureError) {
                switch try await iterator.next() {
                case .frame(let frame): seen.append(.frame(frame.time))
                case .input(let event): seen.append(.event(event))
                case nil: return seen + [.end]
                }
            } catch {
                return seen + [.failure(error)]
            }
        }
        return seen
    }

    /// Waits until the reader is parked in `next()`. The limit is only reached if it never is:
    /// on a busy machine a task can take seconds to run.
    func waitForReader(of channel: SampleChannel) async -> Bool {
        for _ in 0..<30_000 where !channel.hasWaitingReader { try? await Task.sleep(for: .milliseconds(1)) }
        return channel.hasWaitingReader
    }

    @Test func aSlowReaderGetsTheFirstFrameTheNewestFrameAndEveryEvent() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(4)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        for (index, picture) in pictures.enumerated() {
            fixture.channel.offer(frame(Int64(index) * 10, picture))
            fixture.channel.offer(move(Int64(index) * 10 + 5))
        }
        // Time starts at the first frame, so it is kept for the reader whatever comes after it.
        let first = try await iterator.next()
        guard case .frame(let first) = first else {
            Issue.record("expected the first frame")
            return
        }
        #expect(first.time == .zero)
        #expect(first.pixelBuffer === pictures[0])
        #expect(
            await read(&iterator, 4) == [
                .event(move(5)), .event(move(15)), .event(move(25)), .frame(.milliseconds(30)),
            ])
        #expect(await read(&iterator, 1) == [.event(move(35))])
        #expect(fixture.channel.framesLeftOut == 2)
        #expect(fixture.endCount == 0)
    }

    @Test func countsSayWhereFramesWereLeftOut() async throws {
        let pictures = try await pictures(4)
        let fixture = Fixture()
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(0, pictures[0]))
        #expect(await read(&iterator, 1) == [.frame(.zero)])
        fixture.channel.offer(frame(10, pictures[1]))
        fixture.channel.offer(frame(20, pictures[2]))
        fixture.channel.offer(frame(20, pictures[3]))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(20))])
        fixture.channel.repeatNewestFrame(at: .milliseconds(30))
        // Delivered once more, and not a picture the system sent.
        fixture.channel.repeatNewestFrame(at: .milliseconds(400))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(400))])

        let counts = FrameCounts(sent: 4, unchanged: 2, outOfOrder: 1, replaced: 1)
        #expect(fixture.channel.counts == counts)
        fixture.channel.stop(at: .milliseconds(500))
        fixture.channel.offer(frame(510, pictures[3]))
        fixture.channel.repeatNewestFrame(at: .milliseconds(900))
        #expect(fixture.channel.counts == counts, "nothing counts once the samples have ended")
        #expect(
            counts.description
                == "4 frames sent by the system, 2 times nothing new, 1 out of order, 1 replaced before they were read")
    }

    /// The first picture can come just as the source gives up on it.
    @Test func onlySamplesWithNoPictureFailForThatReason() async throws {
        let error = CaptureError.interrupted("no picture")
        let fixture = Fixture()
        fixture.channel.offer(frame(0, try await pictures(1)[0]))
        #expect(fixture.channel.hasPicture)
        fixture.channel.failWithNoPicture(error)
        #expect(fixture.endCount == 0)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        #expect(await read(&iterator, 1) == [.frame(.zero)])

        let empty = Fixture()
        #expect(!empty.channel.hasPicture)
        empty.channel.failWithNoPicture(error)
        #expect(empty.endCount == 1)
        var none = LiveSamples(empty.channel).makeAsyncIterator()
        #expect(await read(&none, 1) == [.failure(error)])
    }

    @Test func aWaitingReaderWakesForASampleAndForStop() async throws {
        let fixture = Fixture()
        let picture = try await pictures(1)[0]
        let samples = LiveSamples(fixture.channel)
        let reader = Task {
            var iterator = samples.makeAsyncIterator()
            return await read(&iterator, 3)
        }
        #expect(await waitForReader(of: fixture.channel))
        fixture.channel.offer(frame(0, picture))
        #expect(await waitForReader(of: fixture.channel))
        fixture.channel.offer(move(4))
        #expect(await waitForReader(of: fixture.channel))
        fixture.channel.stop()
        #expect(await reader.value == [.frame(.zero), .event(move(4)), .end])
        #expect(fixture.endCount == 1)
    }

    @Test func aBusySourceLosesNoEventAndKeepsFramesInOrder() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(2)
        let channel = fixture.channel
        let count: Int64 = 3000
        // Offers come from the source's own thread while the reader waits and wakes.
        let source = Task.detached { [self] in
            for time in 0..<count {
                channel.offer(frame(time, pictures[Int(time % 2)]))
                channel.offer(move(time))
                if time.isMultiple(of: 64) { await Task.yield() }
            }
        }
        var iterator = LiveSamples(channel).makeAsyncIterator()
        var events: [InputEvent] = []
        var frameTimes: [MediaTime] = []
        while events.count < count, let sample = try await iterator.next() {
            switch sample {
            case .frame(let frame): frameTimes.append(frame.time)
            case .input(let event): events.append(event)
            }
        }
        await source.value
        #expect(events == (0..<count).map { move($0) })
        #expect(frameTimes.first == .zero)
        #expect(zip(frameTimes, frameTimes.dropFirst()).allSatisfy { $0 < $1 })
        #expect(frameTimes.count + channel.framesLeftOut >= Int(count) - 1)
        #expect(fixture.endCount == 0)
    }

    @Test func onlyTheFirstIteratorGetsSamples() async throws {
        let fixture = Fixture()
        let samples = LiveSamples(fixture.channel)
        var first = samples.makeAsyncIterator()
        var second = samples.makeAsyncIterator()
        fixture.channel.offer(move(1))
        fixture.channel.offer(move(2))
        #expect(await read(&first, 1) == [.event(move(1))])
        #expect(await read(&second, 1) == [.end])
        // Nor do other samples over the same channel.
        var third = LiveSamples(fixture.channel).makeAsyncIterator()
        #expect(await read(&third, 1) == [.end])
        #expect(await read(&first, 1) == [.event(move(2))])
        // The iterators that ended did not end the recording.
        #expect(fixture.endCount == 0)
        withExtendedLifetime(third) {}
    }

    @Test func stopDropsUnreadSamplesAndRepeatsThePictureAtTheMomentOfStop() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(2)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(0, pictures[0]))
        #expect(await read(&iterator, 1) == [.frame(.zero)])
        fixture.channel.offer(frame(30, pictures[1]))
        fixture.channel.offer(move(31))
        fixture.channel.stop(at: .milliseconds(5000))
        // Offers after the stop are ignored.
        fixture.channel.offer(frame(6000, pictures[0]))
        fixture.channel.offer(move(6000))
        fixture.channel.fail(.fellBehind)
        let last = try await iterator.next()
        guard case .frame(let tail) = last else {
            Issue.record("expected the picture at the moment of stop")
            return
        }
        #expect(tail.time == .milliseconds(5000))
        #expect(tail.pixelBuffer === pictures[1])
        #expect(await read(&iterator, 2) == [.end])
        #expect(fixture.endCount == 1)
    }

    @Test func stopWithoutALaterTimeJustEnds() async throws {
        let picture = try await pictures(1)[0]
        for stopTime in [nil, MediaTime.milliseconds(40), .milliseconds(10), ProjectLimits.maxDuration] {
            let fixture = Fixture()
            var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
            if stopTime != .milliseconds(10) {
                fixture.channel.offer(frame(40, picture))
                #expect(await read(&iterator, 1) == [.frame(.milliseconds(40))])
            }
            fixture.channel.stop(at: stopTime)
            #expect(await read(&iterator, 2) == [.end])
        }
    }

    @Test func aStopBeforeTheFirstFrameIsReadDeliversNoFrame() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(2)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(0, pictures[0]))
        fixture.channel.offer(frame(30, pictures[1]))
        // A picture at the moment of stop alone would be a recording that starts after its own beginning.
        fixture.channel.stop(at: .milliseconds(5000))
        #expect(await read(&iterator, 2) == [.end])
        #expect(fixture.endCount == 1)
    }

    @Test func aFullEventBacklogEndsWithFellBehind() async throws {
        let fixture = Fixture(eventBacklog: 4)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        for time in 0..<3 { fixture.channel.offer(move(Int64(time))) }
        // Reading makes room again.
        #expect(await read(&iterator, 2) == [.event(move(0)), .event(move(1))])
        for time in 3..<6 { fixture.channel.offer(move(Int64(time))) }
        #expect(fixture.endCount == 0)
        fixture.channel.offer(move(6))
        #expect(fixture.endCount == 1)
        #expect(await read(&iterator, 2) == [.failure(.fellBehind)])
        #expect(await read(&iterator, 1) == [.failure(.fellBehind)])
    }

    @Test func eventsAlreadyReadAreNotKept() async throws {
        let fixture = Fixture(eventBacklog: 4)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(move(0))
        // The reader keeps up but is always one event behind.
        var mostHeld = 0
        for time in 1...100 {
            fixture.channel.offer(move(Int64(time)))
            guard await read(&iterator, 1) == [.event(move(Int64(time - 1)))] else {
                Issue.record("event \(time - 1) was not read next")
                return
            }
            mostHeld = max(mostHeld, fixture.channel.eventsHeld)
        }
        #expect(mostHeld <= 8)
        #expect(fixture.endCount == 0)
    }

    @Test func aFailureEndsTheSamplesWithItsError() async throws {
        let fixture = Fixture()
        let picture = try await pictures(1)[0]
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(0, picture))
        fixture.channel.fail(.interrupted("test"))
        fixture.channel.stop(at: .milliseconds(900))
        #expect(await read(&iterator, 2) == [.failure(.interrupted("test"))])
        #expect(fixture.endCount == 1)
    }

    @Test func cancellingTheReaderStopsTheRecording() async throws {
        let fixture = Fixture()
        let samples = LiveSamples(fixture.channel)
        let reader = Task {
            var iterator = samples.makeAsyncIterator()
            return await read(&iterator, 1)
        }
        #expect(await waitForReader(of: fixture.channel))
        reader.cancel()
        #expect(await reader.value == [.end])
        #expect(fixture.endCount == 1)
    }

    @Test func cancellingAReaderThatNeverWaitsStopsTheRecording() async throws {
        let fixture = Fixture()
        let samples = LiveSamples(fixture.channel)
        for time in 0..<8 { fixture.channel.offer(move(Int64(time))) }
        let reader = Task {
            var iterator = samples.makeAsyncIterator()
            let first = await read(&iterator, 2)
            withUnsafeCurrentTask { $0?.cancel() }
            return first + (await read(&iterator, 2))
        }
        #expect(await reader.value == [.event(move(0)), .event(move(1)), .end])
        #expect(fixture.endCount == 1)
    }

    @Test func releasingTheSamplesStopsTheRecording() async throws {
        let fixture = Fixture()
        do {
            var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
            fixture.channel.offer(move(1))
            #expect(await read(&iterator, 1) == [.event(move(1))])
            #expect(fixture.endCount == 0)
        }
        #expect(fixture.endCount == 1)
    }

    @Test func aStillPictureIsRepeatedNoMoreThanFourTimesASecond() async throws {
        let fixture = Fixture()
        let picture = try await pictures(1)[0]
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        // Nothing to repeat yet.
        fixture.channel.repeatNewestFrame(at: .milliseconds(500))
        fixture.channel.offer(frame(1000, picture))
        // Not while a frame waits to be read.
        fixture.channel.repeatNewestFrame(at: .milliseconds(2000))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(1000))])
        // Not too soon, and never back in time.
        fixture.channel.repeatNewestFrame(at: .milliseconds(1249))
        fixture.channel.repeatNewestFrame(at: .milliseconds(900))
        fixture.channel.offer(move(1100))
        #expect(await read(&iterator, 1) == [.event(move(1100))])
        fixture.channel.repeatNewestFrame(at: .milliseconds(1250))
        let repeated = try await iterator.next()
        guard case .frame(let again) = repeated else {
            Issue.record("expected the picture again")
            return
        }
        #expect(again.time == .milliseconds(1250))
        #expect(again.pixelBuffer === picture)
        #expect(fixture.channel.framesLeftOut == 0)
    }

    @Test func aFrameOnItsWayWhenThePictureWasRepeatedIsStillDelivered() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(2)
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(1000, pictures[0]))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(1000))])
        fixture.channel.repeatNewestFrame(at: .milliseconds(1300))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(1300))])
        // The picture changed at 1200, and that frame arrives after the repeat.
        fixture.channel.offer(frame(1200, pictures[1]))
        let changed = try await iterator.next()
        guard case .frame(let changed) = changed else {
            Issue.record("expected the changed picture")
            return
        }
        #expect(changed.time == MediaTime(nanoseconds: 1_300_000_001))
        #expect(changed.pixelBuffer === pictures[1])
        // A frame from before the last one the source sent is still left out.
        fixture.channel.offer(frame(1100, pictures[0]))
        fixture.channel.offer(frame(1200, pictures[0]))
        fixture.channel.stop()
        #expect(await read(&iterator, 1) == [.end])
        #expect(fixture.channel.framesLeftOut == 0)
    }

    @Test func framesThatBreakTheRulesAreLeftOutOrEndTheRecording() async throws {
        let fixture = Fixture()
        let pictures = try await pictures(2)
        let wider = try await self.pictures(1, width: 128)[0]
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(-1, pictures[0]))
        fixture.channel.offer(frame(20, pictures[0]))
        // Not later than the frame before it.
        fixture.channel.offer(frame(20, pictures[1]))
        fixture.channel.offer(frame(10, pictures[1]))
        #expect(await read(&iterator, 1) == [.frame(.milliseconds(20))])
        #expect(fixture.endCount == 0)
        fixture.channel.offer(frame(30, wider))
        #expect(await read(&iterator, 1) == [.failure(.interrupted("the picture changed size or format"))])
        #expect(fixture.endCount == 1)
    }

    @Test func aFrameAtTheLongestRecordingEndsTheSamples() async throws {
        let fixture = Fixture()
        let picture = try await pictures(1)[0]
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(frame(0, picture))
        fixture.channel.offer(CaptureFrame(time: ProjectLimits.maxDuration, pixelBuffer: picture))
        #expect(await read(&iterator, 2) == [.end])
        #expect(fixture.endCount == 1)
    }

    @Test func eventsPassThroughTheGate() async throws {
        let fixture = Fixture()
        var iterator = LiveSamples(fixture.channel).makeAsyncIterator()
        fixture.channel.offer(InputEvent(time: .milliseconds(1), kind: .move(x: .nan, y: 0)))
        fixture.channel.offer(InputEvent(time: .milliseconds(2), kind: .scroll(dx: 5e8, dy: 0)))
        let clamped = InputEvent(time: .milliseconds(2), kind: .scroll(dx: InputEvent.maxMagnitude, dy: 0))
        #expect(await read(&iterator, 1) == [.event(clamped)])
        #expect(fixture.channel.eventsLeftOut == 1)
    }
}

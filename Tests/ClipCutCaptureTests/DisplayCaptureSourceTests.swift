import AVFoundation
import ClipCutCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing

@testable import ClipCutCapture

/// The parts of the display source that need no screen and no permission.
@Suite struct DisplayCaptureSourceTests {
    final class EndCount: Sendable {
        let value = Atomic(0)
    }

    func pictures(_ count: Int) async throws -> [CVPixelBuffer] {
        var pictures: [CVPixelBuffer] = []
        let source = try SyntheticCaptureSource(.init(width: 64, height: 16, framesPerSecond: 30, frameCount: count))
        for try await sample in try await source.start() {
            if case .frame(let frame) = sample { pictures.append(frame.pixelBuffer) }
        }
        return pictures
    }

    @Test func refusesAFrameRateItCannotUse() {
        for rate in [0, -60, 241] {
            #expect(throws: CaptureError.invalidConfiguration("frame rate must be 1 to 240 frames per second")) {
                try DisplayCaptureSource(.init(framesPerSecond: rate))
            }
        }
        #expect(throws: Never.self) { try DisplayCaptureSource(.init(displayID: 7, framesPerSecond: 240)) }
    }

    @Test func errorTextIsADomainAndACode() {
        let named = NSError(
            domain: "ExampleDomain", code: -7,
            userInfo: [NSLocalizedDescriptionKey: "The window “Salaries 2027” of Numbers is gone"])
        let error = DisplayCaptureSource.captureError(for: named)
        #expect(error == .interrupted("ExampleDomain error -7"))
        #expect(!error.description.contains("Salaries"))
        #expect(DisplayCaptureSource.captureError(for: SCStreamError(.userDeclined)) == .permissionDenied)
    }

    @Test func frameSizesAreEven() {
        #expect(DisplayCaptureSource.evenPixels(3024) == 3024)
        #expect(DisplayCaptureSource.evenPixels(1964.6) == 1964)
        #expect(DisplayCaptureSource.evenPixels(1117) == 1116)
        for length in [0, 1.2, -400, .nan, .infinity, 4e12] { #expect(DisplayCaptureSource.evenPixels(length) == 0) }
    }

    @Test func framesFromTheSystemBecomeSamplesOnTheRecordingClock() async throws {
        let pictures = try await pictures(2)
        let channel = SampleChannel {}
        let output = DisplayCaptureSource.StreamOutput(channel: channel)
        output.pixelsPerPoint.withLock { $0 = 1.5 }
        var iterator = LiveSamples(channel).makeAsyncIterator()
        let start = DisplayCaptureSource.StreamOutput.nanoseconds(CMClockGetTime(CMClockGetHostTimeClock()))
        func stamp(_ milliseconds: Int64) -> Int64 { start - 2_000_000_000 + milliseconds * 1_000_000 }
        func nextFrame() async throws -> CaptureFrame? {
            guard case .frame(let frame) = try await iterator.next() else { return nil }
            return frame
        }

        // Nothing to repeat, and nothing to deliver, before the first whole frame.
        output.receive(.idle, at: stamp(0), picture: nil)
        output.receive(.complete, at: stamp(5), picture: nil)
        output.receive(.blank, at: stamp(8), picture: pictures[0])
        output.receive(nil, at: stamp(9), picture: pictures[0])
        // macOS names the curve of Rec. 709 on frames that hold sRGB values.
        CVBufferSetAttachment(
            pictures[0], kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate
        )
        output.receive(.complete, at: stamp(10), picture: pictures[0])
        let first = try #require(try await nextFrame())
        #expect(first.time == .zero)
        #expect(first.pixelsPerPoint == 1.5)
        #expect(SyntheticCaptureSourceTests.colorNames(on: first.pixelBuffer) == RecordedColors.movieSettings)

        // A frame timed far ahead of the present is left out, and so does not hide the frames after it.
        output.receive(.complete, at: stamp(600_000), picture: pictures[0])
        output.receive(.idle, at: stamp(600_000), picture: nil)
        output.receive(.complete, at: stamp(60), picture: pictures[1])
        #expect(try await nextFrame()?.time == .milliseconds(50))

        // The picture is still: it comes again, but no more often than the channel allows.
        output.receive(.idle, at: stamp(100), picture: nil)
        output.receive(.idle, at: stamp(400), picture: nil)
        let again = try #require(try await nextFrame())
        #expect(again.time == .milliseconds(390))
        #expect(again.pixelBuffer === pictures[1])
        #expect(again.pixelsPerPoint == 1.5)

        // Stopping delivers it once more, at the present, about two seconds after the first frame.
        output.stop()
        let last = try #require(try await nextFrame())
        #expect(last.time >= .milliseconds(1990))
        #expect(last.time < .milliseconds(60_000))
        #expect(last.pixelBuffer === pictures[1])
        #expect(last.pixelsPerPoint == 1.5)
        #expect(try await iterator.next() == nil)
    }

    @Test func aPictureInAnotherFormatEndsTheRecording() async throws {
        let channel = SampleChannel {}
        let output = DisplayCaptureSource.StreamOutput(channel: channel)
        var iterator = LiveSamples(channel).makeAsyncIterator()
        let start = DisplayCaptureSource.StreamOutput.now() - 1_000_000_000
        var pictures: [CVPixelBuffer] = []
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA] {
            var picture: CVPixelBuffer?
            #expect(CVPixelBufferCreate(nil, 64, 16, format, nil, &picture) == kCVReturnSuccess)
            pictures.append(try #require(picture))
        }
        output.receive(.complete, at: start, picture: pictures[0])
        guard case .frame = try await iterator.next() else {
            Issue.record("expected the first frame")
            return
        }
        output.receive(.complete, at: start + 20_000_000, picture: pictures[1])
        await #expect(throws: CaptureError.interrupted("the picture changed size or format")) {
            _ = try await iterator.next()
        }
    }

    @Test func aStreamStoppedFromTheSystemEndsLikeStop() async throws {
        let ends = EndCount()
        let channel = SampleChannel { ends.value.add(1, ordering: .relaxed) }
        let output = DisplayCaptureSource.StreamOutput(channel: channel)
        var iterator = LiveSamples(channel).makeAsyncIterator()
        output.stopped(with: SCStreamError(.userStopped))
        #expect(try await iterator.next() == nil)
        #expect(ends.value.load(ordering: .relaxed) == 1)
    }

    @Test func aStreamThatFailsEndsWithItsErrorCode() async throws {
        let channel = SampleChannel {}
        let output = DisplayCaptureSource.StreamOutput(channel: channel)
        var iterator = LiveSamples(channel).makeAsyncIterator()
        let failure = NSError(
            domain: "ExampleDomain", code: 12, userInfo: [NSLocalizedDescriptionKey: "Secret.app quit"])
        output.stopped(with: failure)
        await #expect(throws: CaptureError.interrupted("ExampleDomain error 12")) { _ = try await iterator.next() }
    }
}

/// A stream that records what was asked of it. `make` hands one to a source, after
/// waiting at `gate` if there is one.
final class FakeStream: CaptureStream, Sendable {
    struct Calls: Equatable {
        var starts = 0
        var stops = 0
    }

    let calls = Mutex(Calls())
    let output = Mutex<DisplayCaptureSource.StreamOutput?>(nil)
    let startError: (any Error & Sendable)?
    /// A start waits here, if there is one, whether or not its task is cancelled.
    let startGate: Gate?

    init(startError: (any Error & Sendable)? = nil, startGate: Gate? = nil) {
        self.startError = startError
        self.startGate = startGate
    }

    func startCapture() async throws {
        calls.withLock { $0.starts += 1 }
        await startGate?.wait()
        if let startError { throw startError }
    }

    func stopCapture() async throws {
        calls.withLock { $0.stops += 1 }
    }

    /// Waits until the source has asked the stream to start.
    func waitForStart() async {
        while calls.withLock({ $0.starts }) == 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
    }

    /// Waits until the source has asked the stream to stop `count` times: it does so from a task of its own.
    func waitForStops(_ count: Int) async -> Bool {
        for _ in 0..<30_000 where calls.withLock({ $0.stops }) < count { try? await Task.sleep(for: .milliseconds(1)) }
        return calls.withLock { $0.stops } == count
    }
}

/// Holds whoever waits until it is opened, as a system that doesn't answer does: a cancelled
/// task waits on.
final class Gate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { waiter in
            let isOpen = state.withLock { state -> Bool in
                if !state.isOpen { state.waiting.append(waiter) }
                return state.isOpen
            }
            if isOpen { waiter.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            defer { state = (true, []) }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }
}

/// Gives up on the first start once the test says so, and waits for every later one.
final class ImpatientOnce: Sendable {
    typealias Started = DisplayCaptureSource.Started
    private let start = Mutex<Task<Started, Never>?>(nil)
    private let isOver: @Sendable () async -> Void

    init(until isOver: @escaping @Sendable () async -> Void) { self.isOver = isOver }

    func wait(for start: @escaping @Sendable () async -> Started) async -> Started? {
        let isFirst = self.start.withLock { first -> Bool in
            guard first == nil else { return false }
            first = Task { await start() }
            return true
        }
        guard isFirst else { return await start() }
        await isOver()
        return nil
    }

    /// Returns when the start that was given up has ended.
    func firstStartEnded() async { _ = await start.withLock { $0 }?.value }
}

/// Starting and stopping, with a stream that needs no screen.
@Suite(.timeLimit(.minutes(1))) struct DisplayCaptureSourceLifecycleTests {
    /// `make` yields to `entered`, if there is one, then waits at `gate`, if there is one.
    func makeSource(
        _ stream: FakeStream, makeError: CaptureError? = nil, gate: AsyncStream<Void>? = nil,
        entered: AsyncStream<Void>.Continuation? = nil, endsWhileMaking: Bool = false,
        asking ask: (@Sendable (DisplayCaptureSource.StreamOutput, @escaping @Sendable () -> Bool) -> Void)? = nil
    ) throws -> DisplayCaptureSource {
        // However busy the Mac is, these starts are waited for.
        try DisplayCaptureSource(.init(), waitForStart: { await $0() }) { _, output async throws(CaptureError) in
            entered?.yield()
            if let gate { for await _ in gate { break } }
            if let makeError { throw makeError }
            stream.output.withLock { $0 = output }
            // As if the system ended the stream's samples before the start had stored it.
            if endsWhileMaking { output.stop() }
            if let ask { output.first.prepare(pause: .milliseconds(5), canShow: { true }) { ask(output, $0) } }
            return stream
        }
    }

    func picture() async throws -> CVPixelBuffer {
        let source = try SyntheticCaptureSource(.init(width: 64, height: 16, framesPerSecond: 30, frameCount: 1))
        for try await sample in try await source.start() {
            if case .frame(let frame) = sample { return frame.pixelBuffer }
        }
        throw CaptureError.resourceAllocation("a test picture")
    }

    @Test func aRecordingStartsItsStreamOnceAndStopsItOnce() async throws {
        let stream = FakeStream()
        let source = try makeSource(stream)
        let samples = try await source.start()
        #expect(stream.calls.withLock { $0 } == .init(starts: 1, stops: 0))
        await #expect(throws: CaptureError.alreadyRunning) { _ = try await source.start() }

        let output = try #require(stream.output.withLock { $0 })
        let first = try await picture()
        output.receive(.complete, at: 1_000_000_000, picture: first)
        var iterator = samples.makeAsyncIterator()
        guard case .frame(let frame) = try await iterator.next() else {
            Issue.record("expected the frame the stream sent")
            return
        }
        #expect(frame.time == .zero)

        await source.stop()
        await source.stop()
        while try await iterator.next() != nil {}
        #expect(await stream.waitForStops(1))

        // Stopped, the source records again, with a new stream output.
        let again = try await source.start()
        #expect(stream.calls.withLock { $0.starts } == 2)
        #expect(stream.output.withLock { $0 } !== output)
        await source.stop()
        for try await _ in again {}
        #expect(await stream.waitForStops(2))
    }

    /// As the system does on a very busy Mac with a still screen: every frame says that
    /// nothing has changed, until it is asked for a picture.
    @Test func aRecordingThatGetsNoPictureAsksForOne() async throws {
        let stream = FakeStream()
        // A frame can be handed to another task, a bare picture can't.
        let first = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let asked = Atomic(0)
        let source = try makeSource(stream) { output, _ in
            output.receive(.idle, at: 1_000_000_000, picture: nil)
            if asked.add(1, ordering: .relaxed).newValue == 3 {
                output.receive(.complete, at: 2_000_000_000, picture: first.pixelBuffer)
            }
        }
        let samples = try await source.start()
        var iterator = samples.makeAsyncIterator()
        guard case .frame(let frame) = try await iterator.next() else {
            Issue.record("expected the picture that was asked for")
            return
        }
        #expect(frame.time == .zero)
        await source.stop()
        while try await iterator.next() != nil {}
        #expect(asked.load(ordering: .relaxed) == 3)
    }

    /// The stream of a still window sends nothing even then, so the picture that was taken is
    /// the recording's first. One that comes after another picture is left out.
    @Test func thePictureThatWasAskedForIsTheFirst() async throws {
        let pictures = [
            CaptureFrame(time: .zero, pixelBuffer: try await picture()),
            CaptureFrame(time: .zero, pixelBuffer: try await picture()),
        ]
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        output.receive(.idle, at: 900_000_000, picture: nil)
        // Taken before the desktop's icons changed, for one.
        output.receiveFirst(pictures[1].pixelBuffer, askedAt: 950_000_000) { false }
        output.receiveFirst(pictures[0].pixelBuffer, askedAt: 1_000_000_000) { true }
        let first = try await iterator.next()
        output.receiveFirst(pictures[1].pixelBuffer, askedAt: 1_100_000_000) { true }
        output.queue.sync {}
        output.receive(.complete, at: 1_500_000_000, picture: pictures[1].pixelBuffer)
        let second = try await iterator.next()
        guard case .frame(let first) = first, case .frame(let second) = second else {
            Issue.record("expected two frames, got \(String(describing: (first, second)))")
            return
        }
        #expect(first.time == .zero && first.pixelBuffer === pictures[0].pixelBuffer)
        #expect(second.time == .milliseconds(500) && second.pixelBuffer === pictures[1].pixelBuffer)
        #expect(output.channel.framesLeftOut == 0)
    }

    /// On a busy Mac a picture comes a while after it was asked for. A sheet can have closed since,
    /// and the part that is filmed is then the wrong one.
    @Test(arguments: [true, false])
    func aPictureOfAWindowCountsOnlyIfItsSheetIsStillThere(_ isStillThere: Bool) async throws {
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let window = CGRect(x: 250, y: 278, width: 300, height: 240)
        let sheet = WindowCut.Other(id: 2, bounds: CGRect(x: 0, y: 310, width: 800, height: 300))
        let isOpen = Atomic(true)
        let cut = WindowCut()
        cut.start {
            WindowCut.Seen(window: window, others: isOpen.load(ordering: .relaxed) ? [sheet] : [])
        } change: { _ in
        }
        let now = DisplayCaptureSource.StreamOutput.now()
        #expect(!cut.takes(CGSize(width: 800, height: 332), at: now - 400_000_000))
        #expect(cut.answered(at: now - 350_000_000, refused: false) != nil)
        #expect(cut.takes(window.size, at: now - 250_000_000))
        cut.idled(at: now - 20_000_000)
        isOpen.store(isStillThere, ordering: .relaxed)
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {}, cut: cut)
        output.receive(.idle, at: now - 20_000_000, picture: nil)
        output.receiveFirst(taken.pixelBuffer, askedAt: now - 30_000_000) { true }
        output.queue.sync {}
        #expect(output.channel.hasPicture == isStillThere)
    }

    /// A slow stream sends its first sample only after pictures were asked for. The recording
    /// starts with the first of them that is still wanted.
    @Test(arguments: [SCFrameStatus.idle, .complete])
    func aPictureFromBeforeTheStreamSentAnythingIsUsedOnceItDoes(_ status: SCFrameStatus) async throws {
        let outdated = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let later = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        let isWanted = Atomic(true)
        output.receiveFirst(outdated.pixelBuffer, askedAt: 500_000_000) { isWanted.load(ordering: .relaxed) }
        output.queue.sync {}
        // The desktop's icons changed, for one.
        isWanted.store(false, ordering: .relaxed)
        output.receiveFirst(taken.pixelBuffer, askedAt: 1_000_000_000) { true }
        output.receiveFirst(later.pixelBuffer, askedAt: 2_000_000_000) { true }
        output.queue.sync {}
        #expect(!output.channel.hasPicture)
        output.receive(status, at: 2_500_000_000, picture: status == .complete ? later.pixelBuffer : nil)
        guard case .frame(let first) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        #expect(first.time == .zero && first.pixelBuffer === taken.pixelBuffer)
        guard status == .complete else { return }
        guard case .frame(let second) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        #expect(second.time == .milliseconds(1500) && second.pixelBuffer === later.pixelBuffer)
    }

    /// A kept picture that is no longer wanted is not used, and the next one is.
    @Test func aKeptPictureThatIsOutOfDateIsLeftOut() async throws {
        let outdated = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        let isWanted = Atomic(true)
        output.receiveFirst(outdated.pixelBuffer, askedAt: 500_000_000) { isWanted.load(ordering: .relaxed) }
        output.queue.sync {}
        isWanted.store(false, ordering: .relaxed)
        output.receive(.idle, at: 900_000_000, picture: nil)
        #expect(!output.channel.hasPicture)
        output.receiveFirst(taken.pixelBuffer, askedAt: 1_000_000_000) { true }
        guard case .frame(let first) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        #expect(first.time == .zero && first.pixelBuffer === taken.pixelBuffer)
    }

    /// A sample with no time can't be used, but the stream that sent it isn't silent.
    @Test func aSampleWithNoTimeEndsTheSilence() async throws {
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        output.receiveFirst(taken.pixelBuffer, askedAt: 1_000_000_000) { true }
        output.queue.sync {}
        #expect(!output.channel.hasPicture)
        let sample = try CMSampleBuffer(
            dataBuffer: nil, formatDescription: nil, numSamples: 0, sampleTimings: [], sampleSizes: [])
        #expect(!sample.presentationTimeStamp.isNumeric)
        output.receive(sample)
        guard case .frame(let first) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        #expect(first.time == .zero && first.pixelBuffer === taken.pixelBuffer)
    }

    /// The stream's own first picture is from before the one that was asked for.
    @Test func anEarlierPictureOfTheStreamIsTheFirst() async throws {
        let sent = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        output.receiveFirst(taken.pixelBuffer, askedAt: 1_000_000_000) { true }
        output.queue.sync {}
        output.receive(.complete, at: 900_000_000, picture: sent.pixelBuffer)
        guard case .frame(let first) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        #expect(first.time == .zero && first.pixelBuffer === sent.pixelBuffer)
        #expect(output.channel.counts.sent == 1 && output.channel.framesLeftOut == 0)
    }

    /// The icons on the desktop are left out from two seconds on, and the stream says only
    /// that nothing has changed. The picture that was taken shows them gone, though it took
    /// more asks than a recording with no picture at all gets.
    @Test func aChangeTheStreamSendsNoPictureOfIsAskedFor() async throws {
        let pictures = [
            CaptureFrame(time: .zero, pixelBuffer: try await picture()),
            CaptureFrame(time: .zero, pixelBuffer: try await picture()),
        ]
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        output.receive(.complete, at: 1_000_000_000, picture: pictures[0].pixelBuffer)
        guard case .frame(let before) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        let asks = Atomic(0)
        output.first.prepare(pause: .milliseconds(1), canShow: { true }) { isCurrent in
            guard asks.add(1, ordering: .relaxed).newValue > FirstPictureWatch.looks / FirstPictureWatch.looksPerAsk
            else { return }
            output.receiveFirst(pictures[1].pixelBuffer, askedAt: 2_500_000_000, isCurrent: isCurrent)
            // Another one, as if the first ask had been answered late.
            output.receiveFirst(pictures[1].pixelBuffer, askedAt: 2_600_000_000, isCurrent: isCurrent)
        }
        output.awaitPicture(from: 2_000_000_000)
        guard case .frame(let after) = try await iterator.next() else { throw CaptureError.interrupted("no frame") }
        output.queue.sync {}
        #expect(before.pixelBuffer === pictures[0].pixelBuffer)
        #expect(after.pixelBuffer === pictures[1].pixelBuffer && after.time == .milliseconds(1500))
        #expect(output.channel.counts.sent == 2)
        output.first.end()
    }

    /// The stream sends the picture itself, as it nearly always does.
    @Test func aChangeTheStreamSendsAPictureOfIsNotAskedFor() async throws {
        let sent = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        output.receive(.complete, at: 1_000_000_000, picture: sent.pixelBuffer)
        output.receive(.complete, at: 2_100_000_000, picture: sent.pixelBuffer)
        output.first.prepare(pause: .milliseconds(1), canShow: { true }) { _ in
            Issue.record("asked for a picture that had come")
        }
        output.awaitPicture(from: 2_000_000_000)
        try await Task.sleep(for: .milliseconds(200))
        output.first.end()
    }

    @Test func aRecordingThatNeverGetsAPictureEnds() async throws {
        let stream = FakeStream()
        let source = try makeSource(stream) { _, _ in }
        let samples = try await source.start()
        await #expect(throws: CaptureError.interrupted("the system sent no picture")) {
            for try await _ in samples { Issue.record("a recording with no picture delivered a sample") }
        }
        #expect(await stream.waitForStops(1))
    }

    /// The stream started but sends nothing at all. A screenshot can still be taken, but as the
    /// first picture it would be the only one, however much moves on the screen.
    @Test func aStreamThatSendsNothingEndsTheRecording() async throws {
        let stream = FakeStream()
        let taken = CaptureFrame(time: .zero, pixelBuffer: try await picture())
        let wasKept = Atomic(false)
        let source = try makeSource(stream) { output, isCurrent in
            output.receiveFirst(taken.pixelBuffer, askedAt: 1_000_000_000, isCurrent: isCurrent)
            output.queue.sync {}
            if output.isKeepingPicture { wasKept.store(true, ordering: .relaxed) }
        }
        let samples = try await source.start()
        await #expect(throws: CaptureError.interrupted("the system sent no picture")) {
            for try await _ in samples { Issue.record("a recording of a silent stream delivered a sample") }
        }
        #expect(await stream.waitForStops(1))
        // The screenshot is gone too, though the output is still there.
        let output = try #require(stream.output.withLock { $0 })
        output.queue.sync {}
        #expect(wasKept.load(ordering: .relaxed) && !output.isKeepingPicture)
    }

    @Test func releasingTheSamplesStopsTheStream() async throws {
        let stream = FakeStream()
        let source = try makeSource(stream)
        do { _ = try await source.start() }
        #expect(await stream.waitForStops(1))
        _ = try await source.start()
        await source.stop()
    }

    @Test func aStopWhileStartingLeavesNothingRunning() async throws {
        let stream = FakeStream()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let source = try makeSource(stream, gate: gate, entered: enter)
        let starting = Task { try await source.start() }
        // Wait until that start is making its stream, so the stop arrives in the middle of it.
        for await _ in entered { break }
        await #expect(throws: CaptureError.alreadyRunning) { _ = try await source.start() }
        await source.stop()
        open.yield()
        let samples = try await starting.value
        for try await _ in samples { Issue.record("a stopped recording delivered a sample") }
        #expect(stream.calls.withLock { $0 } == .init(starts: 0, stops: 0))
        // And the source is free again.
        open.finish()
        let again = try await source.start()
        #expect(stream.calls.withLock { $0.starts } == 1)
        await source.stop()
        for try await _ in again {}
    }

    @Test func samplesThatEndWhileStartingLeaveNothingRunning() async throws {
        let stream = FakeStream()
        let source = try makeSource(stream, endsWhileMaking: true)
        let samples = try await source.start()
        for try await _ in samples {}
        #expect(stream.calls.withLock { $0.starts } == 0)
        // And the source is free again.
        let again = try await source.start()
        await source.stop()
        for try await _ in again {}
    }

    @Test func aStreamThatCannotBeMadeOrStartedLeavesTheSourceFree() async throws {
        let refused = try makeSource(FakeStream(), makeError: .permissionDenied)
        await #expect(throws: CaptureError.permissionDenied) { _ = try await refused.start() }
        await #expect(throws: CaptureError.permissionDenied) { _ = try await refused.start() }

        let failure = NSError(domain: "ExampleDomain", code: 3, userInfo: [NSLocalizedDescriptionKey: "Private.app"])
        let stream = FakeStream(startError: failure)
        let failing = try makeSource(stream)
        await #expect(throws: CaptureError.interrupted("ExampleDomain error 3")) { _ = try await failing.start() }
        await #expect(throws: CaptureError.interrupted("ExampleDomain error 3")) { _ = try await failing.start() }
        #expect(stream.calls.withLock { $0.starts } == 2)
    }

    @Test func aStreamThatNeverStartsFailsAndLeavesTheSourceFree() async throws {
        let gate = Gate()
        let hung = FakeStream(startGate: gate)
        let next = FakeStream()
        let streams = Mutex([hung, next])
        let limit = ImpatientOnce { await hung.waitForStart() }
        let source = try DisplayCaptureSource(.init(), waitForStart: limit.wait) { _, _ in
            streams.withLock { $0.removeFirst() }
        }
        await #expect(throws: CaptureError.interrupted("the system did not start the capture in time")) {
            _ = try await source.start()
        }
        // It may be filming, with only the answer lost.
        #expect(await hung.waitForStops(1))
        let samples = try await source.start()
        #expect(next.calls.withLock { $0 } == .init(starts: 1, stops: 0))
        // The first one starts after all, and is stopped again. The recording since goes on.
        gate.open()
        await limit.firstStartEnded()
        #expect(hung.calls.withLock { $0 } == .init(starts: 1, stops: 2))
        #expect(next.calls.withLock { $0 } == .init(starts: 1, stops: 0))
        await #expect(throws: CaptureError.alreadyRunning) { _ = try await source.start() }
        await source.stop()
        for try await _ in samples {}
        #expect(await next.waitForStops(1))
    }

    @Test func aStreamThatIsMadeTooLateIsNeverStarted() async throws {
        let gate = Gate()
        let stream = FakeStream()
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let limit = ImpatientOnce { for await _ in entered { break } }
        let source = try DisplayCaptureSource(.init(), waitForStart: limit.wait) { _, _ in
            enter.yield()
            await gate.wait()
            return stream
        }
        await #expect(throws: CaptureError.interrupted("the system did not start the capture in time")) {
            _ = try await source.start()
        }
        await source.stop()
        gate.open()
        await limit.firstStartEnded()
        #expect(stream.calls.withLock { $0 } == .init(starts: 0, stops: 0))
    }

    @Test func aStreamThatFailsWhileRecordingFreesTheSource() async throws {
        let stream = FakeStream()
        let source = try makeSource(stream)
        let samples = try await source.start()
        let output = try #require(stream.output.withLock { $0 })
        output.stopped(with: NSError(domain: "ExampleDomain", code: 9))
        await #expect(throws: CaptureError.interrupted("ExampleDomain error 9")) { for try await _ in samples {} }
        #expect(await stream.waitForStops(1))
        let again = try await source.start()
        await source.stop()
        for try await _ in again {}
    }
}

/// Recording the real screen. These run when asked for with `CLIPCUT_REAL_CAPTURE=1`, and
/// on CI. Without the Screen Recording permission they check that its absence is reported;
/// with it they record the displays of the machine they run on.
///
/// Set `CLIPCUT_QA_FOLDER` to a folder to keep the recording there and look at it,
/// `CLIPCUT_QA_SECONDS` for its length, and `CLIPCUT_QA_DISPLAY` to 2 or more to record
/// another display than the main one.
@Suite(.serialized, .enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(2)))
struct RealDisplayCaptureTests {
    static let environment = RealCapture.environment

    /// A display recording needs this process to have a window, as ClipCut has its toolbar.
    init() async {
        if RealCapture.isAllowed { await KeeperWindow.ensure() }
    }

    static func pixelSize(of display: CGDirectDisplayID) -> (width: Int, height: Int)? {
        guard let mode = CGDisplayCopyDisplayMode(display) else { return nil }
        return (mode.pixelWidth / 2 * 2, mode.pixelHeight / 2 * 2)
    }

    static func displays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        return Array(displays.prefix(Int(count)))
    }

    @Test(.enabled(if: !RealCapture.isAllowed)) func withoutThePermissionStartSaysSo() async throws {
        let source = try DisplayCaptureSource()
        await #expect(throws: CaptureError.permissionDenied) { _ = try await source.start() }
        // The failed start left nothing running.
        await #expect(throws: CaptureError.permissionDenied) { _ = try await source.start() }
        await source.stop()
    }

    /// One recording made through the recorder, and what its movie decodes to.
    struct Take {
        var outcome: Recorder.Outcome
        var decoded: [RecorderTests.DecodedFrame]
        var firstFrameAfter: Duration
        /// Seconds from the first written frame to the call to `stop()`.
        var asked: Double
        var stopToSaved: Duration
        var movieSize: Int
        var events: [InputEvent]
    }

    /// Records `display` for `seconds` after its first frame is written, then stops.
    static func record(_ source: DisplayCaptureSource, for seconds: Double, to package: URL) async throws -> Take {
        let clock = ContinuousClock()
        let begun = clock.now
        let noting = NotingSource(source)
        let recording = Task { try await Recorder.record(noting, to: package) }
        // The movie is there once the first frame is written. The first recording after a
        // restart can take seconds to get that far, so the length asked for counts from then.
        let movie = package.appendingPathComponent(Recorder.videoPath)
        while !FileManager.default.fileExists(atPath: movie.path), clock.now - begun < .seconds(60) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let firstFrame = clock.now
        // Frames are timed by a clock that stands still while the machine sleeps.
        let firstFrameAwake = SuspendingClock.now
        #expect(FileManager.default.fileExists(atPath: movie.path), "no frame was written in a minute")
        try await Task.sleep(for: .seconds(seconds))
        let stopAsked = clock.now
        let askedAwake = SuspendingClock.now - firstFrameAwake
        await source.stop()
        let outcome = try await recording.value
        let saved = clock.now

        #expect(outcome.captureError == nil)
        let decoded = try await RecorderTests().decode(movie)
        // Every frame the recorder counted is in the movie once, and nothing else is.
        #expect(
            decoded.count == outcome.writtenFrames,
            """
            decoded at \(decoded.map { ($0.seconds * 1e6).rounded() / 1e6 }), \
            given to the recorder at \(noting.frameTimes.withLock { $0 }.map { Double($0.nanoseconds / 1000) / 1e6 })
            """)
        #expect(try ProjectFile.load(package: package) == outcome.project)
        // The recording runs from its first frame to the stop, however still the screen was.
        let length = outcome.project.timeline.sourceDuration.seconds
        let asked = (stopAsked - firstFrame) / .seconds(1)
        // One that is shorter says whether its samples ended before the stop, or its frames came late.
        #expect(
            length > asked - 0.5,
            """
            \(askedAwake) without sleep, samples ended \(noting.ended.withLock { $0 }.map { "\($0 - stopAsked)" } ?? "never") \
            after the stop was asked for, given to the recorder at \
            \(noting.frameTimes.withLock { $0 }.map { Double($0.nanoseconds / 1000) / 1e6 }), \(outcome.writtenFrames) written
            """)
        #expect(length < (stopAsked - begun) / .seconds(1) + 0.5)
        let size = (try FileManager.default.attributesOfItem(atPath: movie.path)[.size] as? Int) ?? 0
        return Take(
            outcome: outcome, decoded: decoded, firstFrameAfter: firstFrame - begun, asked: asked,
            stopToSaved: saved - stopAsked, movieSize: size, events: noting.events.withLock { $0 })
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func recordsADisplayIntoAPackage() async throws {
        let keep = Self.environment["CLIPCUT_QA_FOLDER"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let folder =
            keep ?? FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { if keep == nil { try? FileManager.default.removeItem(at: folder) } }
        let package = folder.appendingPathComponent("display-\(UUID().uuidString.prefix(8)).clipcut")
        let seconds = Double(Self.environment["CLIPCUT_QA_SECONDS"] ?? "") ?? 3

        // The first display in the list is the main one.
        let displays = Self.displays()
        let number = Int(Self.environment["CLIPCUT_QA_DISPLAY"] ?? "") ?? 1
        let display = try #require(displays.indices.contains(number - 1) ? displays[number - 1] : nil)
        let source = try DisplayCaptureSource(.init(displayID: display))
        let take = try await Self.record(source, for: seconds, to: package)

        #expect(take.outcome.writtenFrames >= 2)
        // Every pointer event can be stored, in time order.
        #expect(take.events.allSatisfy { $0.isValid })
        #expect(zip(take.events, take.events.dropFirst()).allSatisfy { $0.time <= $1.time })
        if take.outcome.pointerEvents > 0 {
            let saved = try InputEventLog.load(package.appendingPathComponent(Recorder.eventsPath))
            #expect(saved.count == take.outcome.pointerEvents)
        }
        let movie = AVURLAsset(url: package.appendingPathComponent(take.outcome.project.recording.video))
        let track = try #require(try await movie.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(RecorderTests.colorNames(of: format) == RecordedColors.movieSettings)
        let size = try #require(Self.pixelSize(of: display))
        #expect(take.outcome.project.recording.pixelWidth == size.width)
        #expect(take.outcome.project.recording.pixelHeight == size.height)
        #expect(
            take.outcome.project.recording.pixelsPerPoint == Double(size.width) / Double(CGDisplayBounds(display).width)
        )
        let length = take.outcome.project.timeline.sourceDuration.seconds
        print(
            """
            QA display \(number) recording: \(size.width)x\(size.height), \
            first frame written after \(take.firstFrameAfter), asked for \(take.asked) s, movie \(length) s, \
            \(take.outcome.writtenFrames) frames written, \(take.outcome.droppedFrames) left out by the recorder, \
            \(take.movieSize) bytes (\(Int(Double(take.movieSize) / max(length, 0.001))) bytes a second), \
            \(take.stopToSaved) from stop to saved, \(take.events.count) pointer events\(keep == nil ? "" : ", kept at \(package.path)")
            """)

        // The source can record again.
        let again = try await source.start()
        await source.stop()
        for try await _ in again {}
    }

    /// Short recordings one after another, each with a new encoder: starting and stopping
    /// are where a frame is most easily lost or counted twice.
    @Test(.enabled(if: RealCapture.isAllowed)) func shortRecordingsHoldEveryFrameOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try DisplayCaptureSource()
        // The last two are long enough for the movie to be written in more than one part.
        for (round, seconds) in [0, 0.3, 0.6, 2.2, 2.6].enumerated() {
            let take = try await Self.record(
                source, for: seconds, to: folder.appendingPathComponent("\(round).clipcut"))
            #expect(take.outcome.writtenFrames >= 1)
        }
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func aSecondStartIsRefusedWhileRecording() async throws {
        let source = try DisplayCaptureSource()
        let samples = try await source.start()
        await #expect(throws: CaptureError.alreadyRunning) { _ = try await source.start() }
        await source.stop()
        var frames = 0
        for try await sample in samples {
            if case .frame = sample { frames += 1 }
        }
        // After a stop, at most the picture at the moment of stop is delivered.
        #expect(frames <= 1)
        await source.stop()
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func everyDisplayRecordsAtItsOwnSize() async throws {
        let displays = Self.displays()
        #expect(!displays.isEmpty)
        for display in displays {
            let size = try #require(Self.pixelSize(of: display))
            let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
            let clock = ContinuousClock()
            let begun = clock.now
            let samples = try await source.start()
            let started = clock.now
            var first: CaptureFrame?
            for try await sample in samples {
                guard case .frame(let frame) = sample else { continue }
                first = frame
                break
            }
            await source.stop()
            let frame = try #require(first)
            #expect(frame.time == .zero)
            #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == size.width)
            #expect(CVPixelBufferGetHeight(frame.pixelBuffer) == size.height)
            #expect(frame.pixelsPerPoint == Double(size.width) / Double(CGDisplayBounds(display).width))
            print(
                "QA display \(display): \(size.width)x\(size.height), started in \(started - begun), "
                    + "first frame \(clock.now - started) later")
        }
        await #expect(throws: CaptureError.sourceUnavailable("the display is not connected")) {
            _ = try await DisplayCaptureSource(.init(displayID: 0xFFFF_FFF0)).start()
        }
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func anAreaRecordsAtItsOwnSize() async throws {
        let display = CGMainDisplayID()
        let points = CGDisplayBounds(display)
        let size = try #require(Self.pixelSize(of: display))
        let scale = Double(size.width) / Double(points.width)
        // 400 by 300 points, 100 from the left and 120 from the bottom.
        let area = CGRect(x: 100, y: 120, width: 400, height: 300)
        let source = try DisplayCaptureSource(.init(displayID: display, area: area, framesPerSecond: 30))
        let samples = try await source.start()
        var first: CaptureFrame?
        for try await sample in samples {
            guard case .frame(let frame) = sample else { continue }
            first = frame
            break
        }
        await source.stop()
        let frame = try #require(first)
        #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == Int(400 * scale / 2) * 2)
        #expect(CVPixelBufferGetHeight(frame.pixelBuffer) == Int(300 * scale / 2) * 2)
        #expect(frame.pixelsPerPoint == scale)
        print(
            "QA area: \(CVPixelBufferGetWidth(frame.pixelBuffer))x\(CVPixelBufferGetHeight(frame.pixelBuffer)) at @\(scale)x"
        )

        // An area off the display is refused before anything starts.
        let off = CGRect(x: points.width - 50, y: 0, width: 200, height: 200)
        await #expect(
            throws: CaptureError.invalidConfiguration("the area must be on the display and at least 64 by 64 points")
        ) {
            _ = try await DisplayCaptureSource(.init(displayID: display, area: off)).start()
        }
    }
}

/// Passes a source's samples on and keeps the time of each frame, to compare with what was written.
final class NotingSource<Base: CaptureSource>: CaptureSource {
    let base: Base
    let frameTimes = Mutex<[MediaTime]>([])
    let events = Mutex<[InputEvent]>([])
    /// When the samples ended without an error.
    let ended = Mutex<ContinuousClock.Instant?>(nil)

    init(_ base: Base) {
        self.base = base
    }

    func start() async throws(CaptureError) -> Noted {
        Noted(base: try await base.start(), source: self)
    }

    func stop() async {
        await base.stop()
    }

    struct Noted: AsyncSequence, Sendable {
        typealias Element = CaptureSample
        typealias Failure = CaptureError

        let base: Base.Samples
        let source: NotingSource

        func makeAsyncIterator() -> Iterator {
            Iterator(base: base.makeAsyncIterator(), source: source)
        }

        struct Iterator: AsyncIteratorProtocol {
            typealias Element = CaptureSample
            typealias Failure = CaptureError

            var base: Base.Samples.AsyncIterator
            let source: NotingSource

            mutating func next() async throws(CaptureError) -> CaptureSample? {
                let sample = try await base.next(isolation: #isolation)
                switch sample {
                case .frame(let frame): source.frameTimes.withLock { $0.append(frame.time) }
                case .input(let event): source.events.withLock { $0.append(event) }
                case nil: source.ended.withLock { $0 = $0 ?? .now }
                }
                return sample
            }
        }
    }
}

enum RealCapture {
    static let environment = ProcessInfo.processInfo.environment
    /// Set by the macOS CI jobs. Not keyed on `CI`, which other tools set too.
    static let isAskedFor = environment["CLIPCUT_REAL_CAPTURE"] != nil
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }
}

import AVFoundation
import ClipCutCore
import CoreVideo
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite struct SyntheticCaptureSourceTests {
    func configuration(
        frames: Int? = 10, framesPerSecond: Int = 30, pointer: [InputEvent] = [],
        failure: SyntheticCaptureSource.Failure? = nil
    ) -> SyntheticCaptureSource.Configuration {
        SyntheticCaptureSource.Configuration(
            width: 96, height: 64, framesPerSecond: framesPerSecond, frameCount: frames,
            pointerEvents: pointer, failure: failure)
    }

    func collect(_ source: SyntheticCaptureSource) async throws -> [CaptureSample] {
        var samples: [CaptureSample] = []
        for try await sample in try await source.start() { samples.append(sample) }
        return samples
    }

    func frames(_ samples: [CaptureSample]) -> [CaptureFrame] {
        samples.compactMap { sample -> CaptureFrame? in
            if case .frame(let frame) = sample { return frame }
            return nil
        }
    }

    func events(_ samples: [CaptureSample]) -> [InputEvent] {
        samples.compactMap { sample -> InputEvent? in
            if case .input(let event) = sample { return event }
            return nil
        }
    }

    @Test func producesTheRequestedFramesAndTimestamps() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: 10, framesPerSecond: 30))
        let frames = frames(try await collect(source))
        #expect(frames.count == 10)
        #expect(frames.map(\.time.nanoseconds) == (0..<10).map { Int64($0) * 1_000_000_000 / 30 })
        for frame in frames {
            #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == 96)
            #expect(CVPixelBufferGetHeight(frame.pixelBuffer) == 64)
            #expect(CVPixelBufferGetPixelFormatType(frame.pixelBuffer) == kCVPixelFormatType_32BGRA)
            #expect(Self.colorNames(on: frame.pixelBuffer) == RecordedColors.movieSettings)
        }
    }

    /// The primaries, the curve and the matrix a frame names, by the movie writer's keys.
    static func colorNames(on buffer: CVPixelBuffer) -> [String: String] {
        let names = [
            AVVideoColorPrimariesKey: kCVImageBufferColorPrimariesKey,
            AVVideoTransferFunctionKey: kCVImageBufferTransferFunctionKey,
            AVVideoYCbCrMatrixKey: kCVImageBufferYCbCrMatrixKey,
        ]
        return names.compactMapValues { CVBufferCopyAttachment(buffer, $0, nil) as? String }
    }

    @Test func eachFrameShowsItsNumber() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: 12))
        let frames = frames(try await collect(source))
        #expect(frames.map { SyntheticPattern.frameNumber(in: $0.pixelBuffer) } == Array(0..<12))
    }

    @Test func pixelsMatchThePattern() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: 6))
        let frame = try #require(frames(try await collect(source)).last)
        let pixels = try #require(SyntheticPattern.pixels(of: frame.pixelBuffer))
        let width = 96
        let height = 64
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }

        // Frame 5 is binary 101: the last three cells of the band are white, black, white.
        let cell = width / SyntheticPattern.bitCount
        let white: [UInt8] = [255, 255, 255, 255]
        let black: [UInt8] = [0, 0, 0, 255]
        #expect(pixel(0, 0) == black)
        #expect(pixel(cell * 29, 0) == white)
        #expect(pixel(cell * 30, 0) == black)
        #expect(pixel(cell * 31 + cell - 1, SyntheticPattern.bandHeight(forHeight: height) - 1) == white)

        // Below the band is a fixed gradient: red rises to the right, green rises downwards.
        let band = SyntheticPattern.bandHeight(forHeight: height)
        #expect(pixel(0, band) == SyntheticPattern.backgroundColor(x: 0, y: band, width: width, height: height))
        #expect(pixel(width - 1, height - 1) == [64, 255, 255, 255])
        #expect(pixel(0, height - 1) == [64, 255, 0, 255])
    }

    @Test func outputIsDeterministic() async throws {
        let first = try await collect(try SyntheticCaptureSource(configuration(frames: 4)))
        let second = try await collect(try SyntheticCaptureSource(configuration(frames: 4)))
        #expect(frames(first).map(\.time) == frames(second).map(\.time))
        #expect(
            frames(first).map { SyntheticPattern.pixels(of: $0.pixelBuffer) }
                == frames(second).map { SyntheticPattern.pixels(of: $0.pixelBuffer) })
    }

    @Test func pointerEventsShareTheFrameClock() async throws {
        let script = [
            InputEvent(time: .zero, kind: .move(x: 1, y: 1)),
            InputEvent(time: .milliseconds(40), kind: .press(.left, x: 2, y: 2)),
            InputEvent(time: .milliseconds(100), kind: .release(.left, x: 2, y: 2)),
            // After the last frame (at 300 ms), so never delivered.
            InputEvent(time: .milliseconds(400), kind: .move(x: 3, y: 3)),
        ]
        let source = try SyntheticCaptureSource(configuration(frames: 10, framesPerSecond: 30, pointer: script))
        let samples = try await collect(source)
        #expect(events(samples) == Array(script.prefix(3)))

        // Every sample arrives in time order, and an event comes before a frame with the same time.
        let times = samples.map { sample in
            switch sample {
            case .frame(let frame): frame.time
            case .input(let event): event.time
            }
        }
        #expect(times == times.sorted())
        if case .input = samples.first {} else { Issue.record("expected the event at 0 before the first frame") }
    }

    @Test func pointerScriptDrawsALine() throws {
        let line = PointerScript.line(
            from: (x: 10, y: 20), to: (x: 110, y: 220), start: .milliseconds(100), duration: .milliseconds(1000),
            eventsPerSecond: 10)
        #expect(line.count == 11)
        #expect(line.first == InputEvent(time: .milliseconds(100), kind: .move(x: 10, y: 20)))
        #expect(line.last == InputEvent(time: .milliseconds(1100), kind: .move(x: 110, y: 220)))
        #expect(line[5] == InputEvent(time: .milliseconds(600), kind: .move(x: 60, y: 120)))

        let click = PointerScript.click(at: (x: 5, y: 6), time: .milliseconds(50), hold: .milliseconds(80))
        #expect(
            click == [
                InputEvent(time: .milliseconds(50), kind: .press(.left, x: 5, y: 6)),
                InputEvent(time: .milliseconds(130), kind: .release(.left, x: 5, y: 6)),
            ])
    }

    @Test func pointerScriptRefusesLinesItCannotDraw() {
        func line(duration: MediaTime, eventsPerSecond: Int) -> [InputEvent] {
            PointerScript.line(
                from: (x: 0, y: 0), to: (x: 10, y: 10), start: .milliseconds(5), duration: duration,
                eventsPerSecond: eventsPerSecond)
        }
        #expect(line(duration: .milliseconds(-100), eventsPerSecond: 60).isEmpty)
        #expect(line(duration: .milliseconds(100), eventsPerSecond: 0).isEmpty)
        #expect(line(duration: .milliseconds(100), eventsPerSecond: -5).isEmpty)
        // More events than an events log may hold, and a product past Int.max, give no line.
        #expect(line(duration: MediaTime(nanoseconds: .max), eventsPerSecond: 240).isEmpty)
        #expect(line(duration: .milliseconds(100), eventsPerSecond: .max).isEmpty)
        let still = line(duration: .zero, eventsPerSecond: 60)
        #expect(still.map(\.time) == [.milliseconds(5), .milliseconds(5)])
    }

    /// Frame 1 is due a second after frame 0, and the source is stopped while the consumer
    /// waits for it. The clock is the test's own, so a busy machine changes nothing.
    @Test func stopWakesAConsumerWaitingForTheNextFrame() async throws {
        // Three frames, so the test also ends if stop() does nothing.
        var settings = configuration(frames: 3, framesPerSecond: 1)
        settings.pacing = .realTime
        let clock = StoppingClock()
        let source = try SyntheticCaptureSource(
            settings, clock: .init(now: { clock.now.withLock { $0 } }, sleep: { await clock.sleep(until: $0) }))
        clock.stopsNext.withLock { $0 = source }
        let times = frames(try await collect(source)).map(\.time)
        #expect(times == [.zero], "no frame comes after the stop")
        #expect(clock.now.withLock { $0 } <= SyntheticCaptureSource.stopCheckInterval)
    }

    @Test func stopEndsTheSamples() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: nil))
        var count = 0
        for try await sample in try await source.start() {
            guard case .frame = sample else { continue }
            count += 1
            if count == 3 { await source.stop() }
        }
        #expect(count == 3)
    }

    @Test func leavingTheLoopEarlyReleasesTheSource() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: nil))
        for try await sample in try await source.start() {
            if case .frame = sample { break }
        }
        _ = try await source.start()
    }

    @Test func aFailureCanFollowTheLastFrame() async throws {
        let failure = SyntheticCaptureSource.Failure(afterFrames: 3, error: .interrupted("system stopped capture"))
        let source = try SyntheticCaptureSource(configuration(frames: 3, failure: failure))
        var count = 0
        do {
            for try await sample in try await source.start() {
                if case .frame = sample { count += 1 }
            }
            Issue.record("expected the capture to fail")
        } catch {
            #expect(error == .interrupted("system stopped capture"))
        }
        #expect(count == 3)
    }

    @Test func startingTwiceIsRefusedAndRestartingBeginsAgain() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: nil))
        let samples = try await source.start()
        await #expect(throws: CaptureError.alreadyRunning) { try await source.start() }
        await source.stop()
        var iterator = samples.makeAsyncIterator()
        #expect(try await iterator.next() == nil)

        let again = try await source.start()
        var second = again.makeAsyncIterator()
        guard case .frame(let frame) = try await second.next() else {
            Issue.record("expected a frame")
            return
        }
        #expect(frame.time == .zero)
        #expect(SyntheticPattern.frameNumber(in: frame.pixelBuffer) == 0)
        await source.stop()
    }

    @Test func aFailureEndsCaptureWithItsError() async throws {
        let failure = SyntheticCaptureSource.Failure(afterFrames: 2, error: .sourceUnavailable("display removed"))
        let source = try SyntheticCaptureSource(configuration(frames: nil, failure: failure))
        var count = 0
        do {
            for try await sample in try await source.start() {
                if case .frame = sample { count += 1 }
            }
            Issue.record("expected the capture to fail")
        } catch {
            #expect(error == .sourceUnavailable("display removed"))
        }
        #expect(count == 2)
        // A failed capture is no longer running, so it can start again.
        _ = try await source.start()
        await source.stop()
    }

    @Test func cancellingTheConsumerEndsTheSamples() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: nil))
        let consumer = Task {
            var count = 0
            for try await _ in try await source.start() { count += 1 }
            return count
        }
        try await Task.sleep(for: .milliseconds(50))
        consumer.cancel()
        _ = try await consumer.value
        // The cancelled capture no longer counts as running.
        _ = try await source.start()
        await source.stop()
    }

    @Test func realTimePacingFollowsTheFrameRate() async throws {
        var settings = configuration(frames: 7, framesPerSecond: 60)
        settings.pacing = .realTime
        let source = try SyntheticCaptureSource(settings)
        let clock = ContinuousClock()
        let started = clock.now
        let frames = frames(try await collect(source))
        #expect(frames.count == 7)
        // The last frame is at 100 ms; only the lower bound is reliable on shared CI machines.
        #expect(clock.now - started >= .milliseconds(95))
    }

    @Test(arguments: [
        (width: 0, height: 64, fps: 30),
        (width: 63, height: 64, fps: 30),
        (width: 96, height: 15, fps: 30),
        (width: 20_000, height: 64, fps: 30),
        (width: 96, height: 64, fps: 0),
        (width: 96, height: 64, fps: 241),
    ])
    func refusesInvalidSizesAndRates(_ values: (width: Int, height: Int, fps: Int)) {
        let settings = SyntheticCaptureSource.Configuration(
            width: values.width, height: values.height, framesPerSecond: values.fps)
        #expect(throws: CaptureError.self) { try SyntheticCaptureSource(settings) }
    }

    @Test func refusesInvalidPointerScripts() {
        let outOfOrder = [
            InputEvent(time: .milliseconds(20), kind: .move(x: 1, y: 1)),
            InputEvent(time: .milliseconds(10), kind: .move(x: 1, y: 1)),
        ]
        let negative = [InputEvent(time: .milliseconds(-1), kind: .move(x: 1, y: 1))]
        let notFinite = [InputEvent(time: .zero, kind: .move(x: .nan, y: 1))]
        let badShape = [InputEvent(time: .zero, kind: .cursorShape("arrow pointer"))]
        for script in [outOfOrder, negative, notFinite, badShape] {
            #expect(throws: CaptureError.self) { try SyntheticCaptureSource(configuration(pointer: script)) }
        }
        #expect(throws: CaptureError.self) { try SyntheticCaptureSource(configuration(frames: 0)) }
        for afterFrames in [-1, 11] {
            let failure = SyntheticCaptureSource.Failure(afterFrames: afterFrames, error: .interrupted("x"))
            let settings = configuration(frames: 10, failure: failure)
            #expect(throws: CaptureError.self) { try SyntheticCaptureSource(settings) }
        }
    }

    @Test func acceptsExactlyTheEventsAProjectCanStore() {
        let far = MediaTime(nanoseconds: .max)
        let candidates: [InputEvent] = [
            InputEvent(time: .zero, kind: .move(x: 1, y: 1)),
            InputEvent(time: .zero, kind: .move(x: 1e9, y: -1e9)),
            InputEvent(time: .zero, kind: .press(.left, x: .infinity, y: 1)),
            InputEvent(time: .zero, kind: .scroll(dx: 1e12, dy: 0)),
            InputEvent(time: .zero, kind: .scroll(dx: 0, dy: .nan)),
            InputEvent(time: .zero, kind: .cursorShape("arrow")),
            InputEvent(time: .zero, kind: .cursorShape("")),
            InputEvent(time: far, kind: .move(x: 1, y: 1)),
            InputEvent(time: .milliseconds(-1), kind: .release(.left, x: 1, y: 1)),
        ]
        for event in candidates {
            let accepted = (try? SyntheticCaptureSource(configuration(pointer: [event]))) != nil
            #expect(accepted == event.isValid, "\(event)")
        }
    }
}

/// A clock that is at the end of every sleep at once, and stops a source during the first.
private final class StoppingClock: Sendable {
    let now = Mutex(Duration.zero)
    let stopsNext = Mutex<SyntheticCaptureSource?>(nil)

    func sleep(until time: Duration) async {
        now.withLock { $0 = max($0, time) }
        let source = stopsNext.withLock { source in
            defer { source = nil }
            return source
        }
        await source?.stop()
    }
}

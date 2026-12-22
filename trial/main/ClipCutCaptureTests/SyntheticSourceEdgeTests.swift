import ClipCutCore
import CoreVideo
import Testing

@testable import ClipCutCapture

@Suite struct SyntheticSourceEdgeTests {
    func configuration(
        width: Int = 96, height: Int = 64, frames: Int? = 10, pointer: [InputEvent] = [],
        maxBuffersInFlight: Int? = nil
    ) -> SyntheticCaptureSource.Configuration {
        SyntheticCaptureSource.Configuration(
            width: width, height: height, framesPerSecond: 30, frameCount: frames, pointerEvents: pointer,
            maxBuffersInFlight: maxBuffersInFlight)
    }

    /// The picture for frame `number`, worked out from the pattern's description rather than its code.
    func expectedPixels(number: UInt32, width: Int, height: Int) -> [UInt8] {
        let band = SyntheticPattern.bandHeight(forHeight: height)
        let cell = width / SyntheticPattern.bitCount
        var pixels: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                if y >= band {
                    pixels += SyntheticPattern.backgroundColor(x: x, y: y, width: width, height: height)
                } else if x < cell * SyntheticPattern.bitCount {
                    let bit = (number >> UInt32(SyntheticPattern.bitCount - 1 - x / cell)) & 1
                    pixels += bit == 1 ? [255, 255, 255, 255] : [0, 0, 0, 255]
                } else {
                    pixels += [0, 0, 0, 255]
                }
            }
        }
        return pixels
    }

    @Test func reusedBuffersShowTheWholePicture() async throws {
        // Each frame is released before the next one, so the source can reuse its buffers.
        let source = try SyntheticCaptureSource(configuration(width: 128, height: 48, frames: 8))
        var numbers: [UInt32] = []
        for try await sample in try await source.start() {
            guard case .frame(let frame) = sample else { continue }
            let number = UInt32(numbers.count)
            // Compared outside #expect so a failure does not print every pixel.
            let matches =
                SyntheticPattern.pixels(of: frame.pixelBuffer) == expectedPixels(number: number, width: 128, height: 48)
            #expect(matches, "frame \(number) differs from the pattern")
            numbers.append(number)
        }
        #expect(numbers.count == 8)
    }

    @Test func reusedBuffersSkipTheBackground() async throws {
        // Released frames go back to the pool, so after the first frame every buffer is reused.
        let released = try SyntheticCaptureSource(configuration(frames: 8))
        for try await _ in try await released.start() {}
        // Usually 1. The pool frees buffers idle for about a second, so a stalled runner may
        // draw again; a draw on every frame is the regression this guards against.
        #expect(released.backgroundDraws.load(ordering: .relaxed) < 8)

        // Held frames each need a new buffer, and each new buffer gets the whole picture once.
        let held = try SyntheticCaptureSource(configuration(frames: 3))
        var frames: [CaptureSample] = []
        for try await sample in try await held.start() { frames.append(sample) }
        #expect(frames.count == 3)
        #expect(held.backgroundDraws.load(ordering: .relaxed) == 3)
    }

    @Test func fallingBehindNamesNoUserData() {
        #expect(
            CaptureError.fellBehind.description
                == "capture stopped: the recording fell too far behind to keep every pointer event")
    }

    @Test func onlyTheFirstIteratorToAskGetsTheSamples() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: 3))
        let samples = try await source.start()
        // Making an iterator does not claim the samples; asking for one does.
        _ = samples.makeAsyncIterator()
        var first = samples.makeAsyncIterator()
        var second = samples.makeAsyncIterator()
        var count = 0
        if case .frame = try await first.next() { count += 1 }
        #expect(try await second.next() == nil)
        // The second iterator ending does not end the recording for the first.
        while let sample = try await first.next() {
            if case .frame = sample { count += 1 }
        }
        #expect(count == 3)
    }

    @Test func framesAreDroppedButEventsAreNotWhenTheConsumerHoldsBuffers() async throws {
        let script = (0..<10).map { InputEvent(time: .milliseconds(Int64($0) * 30), kind: .move(x: 1, y: 1)) }
        let source = try SyntheticCaptureSource(configuration(frames: 10, pointer: script, maxBuffersInFlight: 3))
        var held: [CaptureFrame] = []
        var events: [InputEvent] = []
        for try await sample in try await source.start() {
            switch sample {
            case .frame(let frame): held.append(frame)
            case .input(let event): events.append(event)
            }
        }
        #expect(held.map { SyntheticPattern.frameNumber(in: $0.pixelBuffer) } == [0, 1, 2])
        #expect(held.map(\.time.nanoseconds) == [0, 1, 2].map { Int64($0) * 1_000_000_000 / 30 })
        #expect(events == script)
    }

    @Test func aConsumerThatKeepsUpGetsEveryFrameUnderACap() async throws {
        let source = try SyntheticCaptureSource(configuration(frames: 10, maxBuffersInFlight: 1))
        var numbers: [Int?] = []
        for try await sample in try await source.start() {
            if case .frame(let frame) = sample { numbers.append(SyntheticPattern.frameNumber(in: frame.pixelBuffer)) }
        }
        #expect(numbers == Array(0..<10))
    }

    @Test func clickRefusesHoldsItCannotPlace() {
        #expect(PointerScript.click(at: (x: 1, y: 1), time: .milliseconds(10), hold: .milliseconds(-1)).isEmpty)
        #expect(
            PointerScript.click(at: (x: 1, y: 1), time: MediaTime(nanoseconds: .max - 5), hold: .milliseconds(1))
                .isEmpty)
        #expect(PointerScript.click(at: (x: 1, y: 1), time: .milliseconds(10), hold: .zero).count == 2)
    }

    @Test func widthAndHeightHaveTheirOwnRanges() throws {
        #expect(SyntheticCaptureSource.widthRange == 64...8192)
        #expect(SyntheticCaptureSource.heightRange == 16...8192)
        _ = try SyntheticCaptureSource(configuration(width: 64, height: 16))
        #expect(throws: CaptureError.self) { try SyntheticCaptureSource(configuration(width: 63, height: 64)) }
        #expect(throws: CaptureError.self) { try SyntheticCaptureSource(configuration(width: 96, height: 15)) }
    }

    @Test func frameCountAndBufferCapErrorsNameTheirBounds() throws {
        #expect(SyntheticCaptureSource.frameCountRange == 1...Int(UInt32.max))
        _ = try SyntheticCaptureSource(configuration(frames: Int(UInt32.max)))
        #expect(throws: CaptureError.invalidConfiguration("frame count must be 1 to 4294967295")) {
            try SyntheticCaptureSource(configuration(frames: Int(UInt32.max) + 1))
        }
        #expect(throws: CaptureError.invalidConfiguration("frame count must be 1 to 4294967295")) {
            try SyntheticCaptureSource(configuration(frames: 0))
        }
        #expect(throws: CaptureError.invalidConfiguration("buffers in flight must be at least 1")) {
            try SyntheticCaptureSource(configuration(maxBuffersInFlight: 0))
        }
        #expect(throws: CaptureError.invalidConfiguration("a buffer cap needs a frame count or real-time pacing")) {
            try SyntheticCaptureSource(configuration(frames: nil, maxBuffersInFlight: 2))
        }
        var endless = configuration(frames: nil, maxBuffersInFlight: 2)
        endless.pacing = .realTime
        _ = try SyntheticCaptureSource(endless)
    }
}

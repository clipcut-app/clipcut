import ClipCutCore
import CoreVideo
import Synchronization

/// A capture source that draws `SyntheticPattern` frames and plays back a pointer script,
/// for tests and machines without the Screen Recording permission.
///
/// The output depends only on the configuration, so two runs give the same samples.
public final class SyntheticCaptureSource: CaptureSource {
    public struct Configuration: Sendable {
        public var width: Int
        public var height: Int
        public var framesPerSecond: Int
        /// Frames to produce before the samples end, or `nil` to run until stopped.
        public var frameCount: Int?
        /// Events in time order, positioned in recording pixels. Events after the last frame are dropped.
        public var pointerEvents: [InputEvent]
        public var pacing: Pacing
        public var failure: Failure?

        public init(
            width: Int, height: Int, framesPerSecond: Int, frameCount: Int? = nil, pointerEvents: [InputEvent] = [],
            pacing: Pacing = .immediate, failure: Failure? = nil
        ) {
            self.width = width
            self.height = height
            self.framesPerSecond = framesPerSecond
            self.frameCount = frameCount
            self.pointerEvents = pointerEvents
            self.pacing = pacing
            self.failure = failure
        }
    }

    public enum Pacing: Sendable {
        /// Each sample is produced as soon as it is asked for.
        case immediate
        /// Each sample waits until its time has passed on the wall clock, like a real recording.
        case realTime
    }

    /// Makes the capture fail after `afterFrames` frames, to test how callers handle errors.
    /// `afterFrames` may equal `frameCount`, to fail after the last frame.
    public struct Failure: Sendable {
        public var afterFrames: Int
        public var error: CaptureError

        public init(afterFrames: Int, error: CaptureError) {
            self.afterFrames = afterFrames
            self.error = error
        }
    }

    public static let sizeRange = 64...8192
    public static let framesPerSecondRange = 1...240
    /// The longest a real-time wait sleeps before it checks again for `stop()`.
    static let stopCheckInterval = Duration.milliseconds(10)

    public let configuration: Configuration
    private let state = Mutex(State())

    private struct State {
        var recording = 0
        var running = false
    }

    public init(_ configuration: Configuration) throws(CaptureError) {
        let c = configuration
        guard Self.sizeRange.contains(c.width), (16...Self.sizeRange.upperBound).contains(c.height) else {
            throw .invalidConfiguration("size must be 64 to 8192 pixels wide and 16 to 8192 high")
        }
        guard Self.framesPerSecondRange.contains(c.framesPerSecond) else {
            throw .invalidConfiguration("frame rate must be 1 to 240 frames per second")
        }
        if let count = c.frameCount, !(1...Int(UInt32.max)).contains(count) {
            throw .invalidConfiguration("frame count must be at least 1")
        }
        if let failure = c.failure, failure.afterFrames < 0 || failure.afterFrames > c.frameCount ?? Int.max {
            throw .invalidConfiguration("a failure must come after 0 to frame count frames")
        }
        var previous = MediaTime.zero
        for event in c.pointerEvents {
            guard event.time >= previous else { throw .invalidConfiguration("pointer events must be in time order") }
            guard event.isWellFormed else { throw .invalidConfiguration("pointer event at \(event.time) is invalid") }
            previous = event.time
        }
        self.configuration = configuration
    }

    public func start() async throws(CaptureError) -> Samples {
        let recording = state.withLock { current -> Int? in
            guard !current.running else { return nil }
            current.running = true
            current.recording += 1
            return current.recording
        }
        guard let recording else { throw .alreadyRunning }
        return Samples(lease: Lease(source: self, recording: recording))
    }

    public func stop() async {
        state.withLock { $0.running = false }
    }

    fileprivate func isRunning(_ recording: Int) -> Bool {
        state.withLock { $0.running && $0.recording == recording }
    }

    fileprivate func finish(_ recording: Int) {
        state.withLock { if $0.recording == recording { $0.running = false } }
    }

    /// Ends the recording when the samples and their iterator are released, so a consumer
    /// that leaves the loop early does not block the next `start()`.
    final class Lease: Sendable {
        let source: SyntheticCaptureSource
        let recording: Int

        init(source: SyntheticCaptureSource, recording: Int) {
            self.source = source
            self.recording = recording
        }

        deinit { source.finish(recording) }
    }

    /// The samples of one recording. Iterate them once.
    public struct Samples: AsyncSequence, Sendable {
        public typealias Element = CaptureSample
        public typealias Failure = CaptureError

        let lease: Lease

        public func makeAsyncIterator() -> Iterator { Iterator(lease: lease) }
    }

    public struct Iterator: AsyncIteratorProtocol {
        public typealias Element = CaptureSample
        public typealias Failure = CaptureError

        let lease: Lease
        var source: SyntheticCaptureSource { lease.source }
        var recording: Int { lease.recording }
        var configuration: Configuration { source.configuration }
        var frameIndex = 0
        var eventIndex = 0
        var done = false
        var pool: CVPixelBufferPool?
        var background: [UInt8] = []
        var startedAt: ContinuousClock.Instant?

        init(lease: Lease) {
            self.lease = lease
        }

        public mutating func next() async throws(CaptureError) -> CaptureSample? {
            guard !done, source.isRunning(recording) else { return end() }
            let failure = configuration.failure.flatMap { $0.afterFrames == frameIndex ? $0.error : nil }
            if frameIndex >= configuration.frameCount ?? Int(UInt32.max) {
                _ = end()
                if let failure { throw failure }
                return nil
            }
            let frameTime = MediaTime(
                nanoseconds: Int64(frameIndex) * 1_000_000_000 / Int64(configuration.framesPerSecond))
            let events = configuration.pointerEvents
            if eventIndex < events.count, events[eventIndex].time <= frameTime {
                guard await wait(until: events[eventIndex].time) else { return end() }
                eventIndex += 1
                return .input(events[eventIndex - 1])
            }
            if let failure {
                _ = end()
                throw failure
            }
            guard await wait(until: frameTime) else { return end() }
            let buffer = try makeFrame(number: UInt32(frameIndex))
            frameIndex += 1
            return .frame(CaptureFrame(time: frameTime, pixelBuffer: buffer))
        }

        private mutating func end() -> CaptureSample? {
            if !done { source.finish(recording) }
            done = true
            return nil
        }

        /// Returns `false` if the task was cancelled or the source stopped while waiting.
        ///
        /// Sleeps in short slices so that `stop()` ends the samples within one slice,
        /// even at low frame rates.
        private mutating func wait(until time: MediaTime) async -> Bool {
            if configuration.pacing == .realTime {
                let clock = ContinuousClock()
                let start = startedAt ?? clock.now
                startedAt = start
                let deadline = start + .nanoseconds(time.nanoseconds)
                while !Task.isCancelled, source.isRunning(recording) {
                    let now = clock.now
                    guard now < deadline else { break }
                    try? await clock.sleep(until: min(deadline, now + SyntheticCaptureSource.stopCheckInterval))
                }
            }
            return !Task.isCancelled && source.isRunning(recording)
        }

        private mutating func makeFrame(number: UInt32) throws(CaptureError) -> CVPixelBuffer {
            let width = configuration.width
            let height = configuration.height
            if pool == nil {
                let attributes: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ]
                var created: CVPixelBufferPool?
                CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
                guard let created else { throw failed("a pixel buffer pool") }
                pool = created
                background = SyntheticPattern.background(width: width, height: height)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
            guard let buffer, SyntheticPattern.draw(number: number, background: background, into: buffer) else {
                throw failed("a \(width)x\(height) frame")
            }
            return buffer
        }

        private mutating func failed(_ what: String) -> CaptureError {
            _ = end()
            return .resourceAllocation(what)
        }
    }
}

extension InputEvent {
    var isWellFormed: Bool {
        guard time >= .zero else { return false }
        switch kind {
        case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y): return x.isFinite && y.isFinite
        case .scroll(let dx, let dy): return dx.isFinite && dy.isFinite
        case .cursorShape(let shape): return ElementID.isValid(shape)
        }
    }
}

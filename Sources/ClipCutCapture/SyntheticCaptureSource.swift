import ClipCutCore
import CoreVideo
import IOSurface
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
        /// The most frames the consumer may hold at once, or `nil` for no limit. When the
        /// consumer holds this many, the next frames are dropped until it releases one, like a
        /// real source with a slow consumer. Pointer events are never dropped.
        public var maxBuffersInFlight: Int?
        /// Given with every frame, as a display's own value is.
        public var pixelsPerPoint: Double?

        public init(
            width: Int, height: Int, framesPerSecond: Int, frameCount: Int? = nil, pointerEvents: [InputEvent] = [],
            pacing: Pacing = .immediate, failure: Failure? = nil, maxBuffersInFlight: Int? = nil,
            pixelsPerPoint: Double? = nil
        ) {
            self.width = width
            self.height = height
            self.framesPerSecond = framesPerSecond
            self.frameCount = frameCount
            self.pointerEvents = pointerEvents
            self.pacing = pacing
            self.failure = failure
            self.maxBuffersInFlight = maxBuffersInFlight
            self.pixelsPerPoint = pixelsPerPoint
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

    public static let widthRange = 64...8192
    public static let heightRange = 16...8192
    public static let frameCountRange = 1...Int(UInt32.max)
    public static let framesPerSecondRange = 1...240
    /// The longest a real-time wait sleeps before it checks again for `stop()`.
    static let stopCheckInterval = Duration.milliseconds(10)

    /// The clock that real-time pacing waits by, as the time since a fixed moment.
    /// Tests pass one of their own, so what they check does not depend on how busy the machine is.
    struct PacingClock: Sendable {
        var now: @Sendable () -> Duration
        /// Returns once `now` is at least the time given, or when the task is cancelled.
        var sleep: @Sendable (_ until: Duration) async -> Void

        static func wall() -> PacingClock {
            let clock = ContinuousClock()
            let origin = clock.now
            return PacingClock(
                now: { clock.now - origin }, sleep: { try? await clock.sleep(until: origin + $0) })
        }
    }

    public let configuration: Configuration
    private let clock: PacingClock
    private let state = Mutex(State())
    /// Full pictures drawn into new buffers, so tests can see that reused buffers skip it.
    let backgroundDraws = Atomic(0)

    private struct State {
        var recording = 0
        var running = false
    }

    public convenience init(_ configuration: Configuration) throws(CaptureError) {
        try self.init(configuration, clock: .wall())
    }

    init(_ configuration: Configuration, clock: PacingClock) throws(CaptureError) {
        let c = configuration
        guard Self.widthRange.contains(c.width), Self.heightRange.contains(c.height) else {
            throw .invalidConfiguration("size must be 64 to 8192 pixels wide and 16 to 8192 high")
        }
        guard Self.framesPerSecondRange.contains(c.framesPerSecond) else {
            throw .invalidConfiguration("frame rate must be 1 to 240 frames per second")
        }
        if let count = c.frameCount, !Self.frameCountRange.contains(count) {
            throw .invalidConfiguration(
                "frame count must be \(Self.frameCountRange.lowerBound) to \(Self.frameCountRange.upperBound)")
        }
        if let cap = c.maxBuffersInFlight, cap < 1 {
            throw .invalidConfiguration("buffers in flight must be at least 1")
        }
        // Otherwise a consumer holding every buffer would make `next()` spin through frames
        // it can never deliver.
        if c.maxBuffersInFlight != nil, c.frameCount == nil, c.pacing == .immediate {
            throw .invalidConfiguration("a buffer cap needs a frame count or real-time pacing")
        }
        if let failure = c.failure, failure.afterFrames < 0 || failure.afterFrames > c.frameCount ?? Int.max {
            throw .invalidConfiguration("a failure must come after 0 to frame count frames")
        }
        var previous = MediaTime.zero
        for event in c.pointerEvents {
            guard event.time >= previous else { throw .invalidConfiguration("pointer events must be in time order") }
            guard event.isValid else { throw .invalidConfiguration("pointer event at \(event.time) is invalid") }
            previous = event.time
        }
        self.configuration = configuration
        self.clock = clock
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
        let iterated = Atomic(false)

        init(source: SyntheticCaptureSource, recording: Int) {
            self.source = source
            self.recording = recording
        }

        deinit { source.finish(recording) }
    }

    /// The samples of one recording. Iterate them once: the first iterator to ask for a
    /// sample gets them all, and any other iterator ends at once, leaving the recording running.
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
        var claimed = false
        var pool: CVPixelBufferPool?
        /// Built once with the pool, so a frame allocates nothing extra for them.
        var allocationLimit: CFDictionary?
        let backgroundDrawnKey = "io.github.clipcut-app.synthetic-background" as CFString
        var startedAt: Duration?

        init(lease: Lease) {
            self.lease = lease
        }

        public mutating func next() async throws(CaptureError) -> CaptureSample? {
            if !claimed {
                claimed = true
                if lease.iterated.exchange(true, ordering: .relaxed) { done = true }
            }
            // Loops only past frames dropped because the consumer holds every buffer.
            while true {
                guard !done, source.isRunning(recording) else { return end() }
                let failure = configuration.failure.flatMap { $0.afterFrames == frameIndex ? $0.error : nil }
                if frameIndex >= configuration.frameCount ?? SyntheticCaptureSource.frameCountRange.upperBound {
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
                if let buffer {
                    return .frame(
                        CaptureFrame(
                            time: frameTime, pixelBuffer: buffer, pixelsPerPoint: configuration.pixelsPerPoint))
                }
                // Without a wait between frames, let other tasks run before trying the next one.
                if configuration.pacing == .immediate { await Task.yield() }
            }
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
                let clock = source.clock
                let start = startedAt ?? clock.now()
                startedAt = start
                let deadline = start + .nanoseconds(time.nanoseconds)
                while !Task.isCancelled, source.isRunning(recording) {
                    let now = clock.now()
                    guard now < deadline else { break }
                    await clock.sleep(min(deadline, now + SyntheticCaptureSource.stopCheckInterval))
                }
            }
            return !Task.isCancelled && source.isRunning(recording)
        }

        /// Returns `nil` when `maxBuffersInFlight` buffers are already held by the consumer.
        private mutating func makeFrame(number: UInt32) throws(CaptureError) -> CVPixelBuffer? {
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
                if let cap = configuration.maxBuffersInFlight {
                    let limit: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: cap]
                    allocationLimit = limit as CFDictionary
                }
            }
            var buffer: CVPixelBuffer?
            let status: CVReturn
            if let allocationLimit {
                status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool!, allocationLimit, &buffer)
            } else {
                status = CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
            }
            if status == kCVReturnWouldExceedAllocationThreshold { return nil }
            guard let buffer else { throw failed("a \(width)x\(height) frame") }
            // The pool hands back the same buffer and surface but clears the buffer's
            // attachments, so the marker goes on the IOSurface, which keeps its values.
            let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
            let isNew = surface.map { IOSurfaceCopyValue($0, backgroundDrawnKey) == nil } ?? true
            guard SyntheticPattern.draw(number: number, into: buffer, includingBackground: isNew) else {
                throw failed("a \(width)x\(height) frame")
            }
            if isNew {
                if let surface { IOSurfaceSetValue(surface, backgroundDrawnKey, kCFBooleanTrue) }
                source.backgroundDraws.add(1, ordering: .relaxed)
            }
            RecordedColors.name(on: buffer)
            return buffer
        }

        private mutating func failed(_ what: String) -> CaptureError {
            _ = end()
            return .resourceAllocation(what)
        }
    }
}

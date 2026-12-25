import ClipCutCore
import CoreVideo
import Synchronization

/// How many frames of a recording got how far, to tell which stage left some out.
struct FrameCounts: Equatable, CustomStringConvertible {
    /// New pictures the system sent.
    var sent = 0
    /// Times the system said that the picture had not changed.
    var unchanged = 0
    /// Pictures sent that were not later than the one before.
    var outOfOrder = 0
    /// Pictures a newer one took the place of before they were read.
    var replaced = 0

    var description: String {
        "\(sent) frames sent by the system, \(unchanged) times nothing new, "
            + "\(outOfOrder) out of order, \(replaced) replaced before they were read"
    }
}

/// Carries the samples of a live recording from the threads a source gets them on to the
/// task that reads them, and keeps the rules written on `CaptureSource` for the source.
///
/// At most one frame waits to be read. A newer frame takes its place, so a slow reader gets
/// the newest picture and the frames left out show as gaps in the frame times. The first
/// frame is the exception: time starts at it, so it waits until it is read and nothing
/// takes its place. A recording that began later than its own time zero would open with a
/// stretch that has no picture. Pointer
/// events pass through a `PointerEventGate` and wait in a backlog of fixed size; when it is
/// full the samples end with `CaptureError.fellBehind`.
final class SampleChannel: Sendable {
    /// About half a minute of pointer events at 120 a second. A reader can stop for seconds
    /// at a time, for example while an encoder starts or a disk stalls, without ending
    /// the recording.
    static let eventBacklog = 4096
    /// The shortest time between a frame and a repeat of it.
    static let repeatInterval = MediaTime.milliseconds(250)

    private let state: Mutex<State>
    private let onEnd: @Sendable () -> Void
    /// Set by the first iterator to ask for a sample. It is here and not on the samples, so
    /// two sets of samples over one channel still have one reader between them.
    fileprivate let isClaimed = Atomic(false)

    private enum End {
        case stopped
        case failed(CaptureError)
    }

    private enum FrameOutcome {
        case taken(CheckedContinuation<Void, Never>?)
        case leftOut
        case tooLong
        case reshaped
    }

    private enum Step {
        case sample(CaptureSample)
        case ended(End)
        case wait
    }

    private struct State {
        let eventBacklog: Int
        var gate: PointerEventGate
        /// The recording's first frame, until it is read.
        var firstFrame: CaptureFrame?
        var waitingFrame: CaptureFrame?
        /// The newest frame offered, kept so its picture can be delivered again.
        var newestFrame: CaptureFrame?
        /// The time of the newest frame that came from the source and is not a repeat.
        var newestSourceTime = MediaTime.zero
        var events: [InputEvent] = []
        var firstEvent = 0
        var end: End?
        var reader: CheckedContinuation<Void, Never>?
        var counts = FrameCounts()

        mutating func takeReader() -> CheckedContinuation<Void, Never>? {
            defer { reader = nil }
            return reader
        }

        /// A frame from the source is compared with the frame the source offered before
        /// it, not with a repeat, which is timed by another clock reading and can be later
        /// than a frame already on its way. Such a frame is delivered just after the repeat.
        mutating func take(_ offered: CaptureFrame, isRepeat: Bool = false) -> FrameOutcome {
            var frame = offered
            guard end == nil else { return .leftOut }
            if !isRepeat { counts.sent += 1 }
            guard frame.time >= .zero, isRepeat || newestFrame == nil || frame.time > newestSourceTime else {
                counts.outOfOrder += 1
                return .leftOut
            }
            if let newestFrame {
                guard SampleChannel.haveOneShape(frame, newestFrame) else { return .reshaped }
                if frame.time <= newestFrame.time { frame.time = newestFrame.time + MediaTime(nanoseconds: 1) }
            }
            guard frame.time < ProjectLimits.maxDuration else { return .tooLong }
            if newestFrame == nil {
                firstFrame = frame
            } else {
                if waitingFrame != nil { counts.replaced += 1 }
                waitingFrame = frame
            }
            newestFrame = frame
            if !isRepeat { newestSourceTime = offered.time }
            return .taken(takeReader())
        }

        mutating func takeNext() -> Step {
            if let end {
                // The frame that waits after the end is the picture at the moment of stop.
                defer { waitingFrame = nil }
                return waitingFrame.map { .sample(.frame($0)) } ?? .ended(end)
            }
            let frame = firstFrame ?? waitingFrame
            if firstEvent < events.count, frame.map({ events[firstEvent].time <= $0.time }) ?? true {
                let event = events[firstEvent]
                firstEvent += 1
                // Read events are cleared in batches, so the list never holds more than
                // the backlog and one batch.
                if firstEvent == events.count || firstEvent >= eventBacklog {
                    events.removeFirst(firstEvent)
                    firstEvent = 0
                }
                return .sample(.input(event))
            }
            guard let frame else { return .wait }
            if firstFrame != nil { firstFrame = nil } else { waitingFrame = nil }
            return .sample(.frame(frame))
        }
    }

    /// `onEnd` is called once, when the samples end for any reason, so the source can stop
    /// capturing. It can run on the thread that is offering a frame or an event, so it must
    /// not wait for that thread, or for a lock held while offering.
    init(
        eventBacklog: Int = SampleChannel.eventBacklog, gate: PointerEventGate = PointerEventGate(),
        onEnd: @escaping @Sendable () -> Void
    ) {
        self.state = Mutex(State(eventBacklog: eventBacklog, gate: gate))
        self.onEnd = onEnd
    }

    /// Frames a reader never saw because a newer one took their place.
    var framesLeftOut: Int { counts.replaced }
    /// Up to now, or to the end of the samples.
    var counts: FrameCounts { state.withLock { $0.counts } }
    /// Pointer events the gate left out.
    var eventsLeftOut: Int { state.withLock { $0.gate.leftOut } }
    /// Whether the source has offered a frame.
    var hasPicture: Bool { state.withLock { $0.newestFrame != nil } }
    /// Whether the source has offered a frame timed at `time` or later. Repeats don't count.
    func hasPicture(from time: MediaTime) -> Bool {
        state.withLock { $0.newestFrame != nil && $0.newestSourceTime >= time }
    }
    var hasWaitingReader: Bool { state.withLock { $0.reader != nil } }
    /// Events held in memory, read or not.
    var eventsHeld: Int { state.withLock { $0.events.count } }

    /// Takes a frame from the source. A frame that is not later than the one before it is
    /// left out. A frame of another size or pixel format than the first ends the samples with an error, and
    /// a frame at `ProjectLimits.maxDuration` ends them without one.
    func offer(_ frame: CaptureFrame) {
        settle(state.withLock { $0.take(frame) })
    }

    /// Offers the newest picture again at `time`, for a source that only gets frames when
    /// the picture changes. Does nothing while a frame waits to be read or within
    /// `repeatInterval` of the newest frame. A reader that left a frame out while it was
    /// busy gets the same picture again this way, so it is never out of date for long.
    func repeatNewestFrame(at time: MediaTime) {
        let outcome = state.withLock { state -> FrameOutcome in
            guard state.end == nil else { return .leftOut }
            state.counts.unchanged += 1
            guard state.firstFrame == nil, state.waitingFrame == nil, let newest = state.newestFrame,
                time > newest.time,
                time - newest.time >= Self.repeatInterval
            else { return .leftOut }
            var again = newest
            again.time = time
            return state.take(again, isRepeat: true)
        }
        settle(outcome)
    }

    private func settle(_ outcome: FrameOutcome) {
        switch outcome {
        case .taken(let reader): reader?.resume()
        case .leftOut: break
        case .tooLong: stop()
        case .reshaped: fail(.interrupted("the picture changed size or format"))
        }
    }

    /// Takes a pointer event from the source.
    func offer(_ event: InputEvent) {
        let (reader, isFull) = state.withLock { state -> (CheckedContinuation<Void, Never>?, Bool) in
            guard state.end == nil, let event = state.gate.admit(event) else { return (nil, false) }
            guard state.events.count - state.firstEvent < state.eventBacklog else { return (nil, true) }
            state.events.append(event)
            return (state.takeReader(), false)
        }
        reader?.resume()
        if isFull { fail(.fellBehind) }
    }

    /// Ends the samples without an error. Samples not yet read are dropped.
    ///
    /// With a `time` later than the newest frame, that picture is delivered once more at
    /// `time` before the samples end, so a recording of a screen that had stopped changing
    /// still runs to the moment it was stopped. Not if the first frame was never read: the
    /// recording then has no frame at all.
    func stop(at time: MediaTime? = nil) {
        end(.stopped, lastFrameAt: time)
    }

    /// Ends the samples with an error. Samples not yet read are dropped.
    func fail(_ error: CaptureError) {
        end(.failed(error), lastFrameAt: nil)
    }

    /// Ends the samples with an error, unless a frame has been offered.
    func failWithNoPicture(_ error: CaptureError) {
        end(.failed(error), lastFrameAt: nil, onlyWithNoPicture: true)
    }

    private func end(_ end: End, lastFrameAt time: MediaTime?, onlyWithNoPicture: Bool = false) {
        let (reader, isFirst) = state.withLock { state -> (CheckedContinuation<Void, Never>?, Bool) in
            guard state.end == nil, !onlyWithNoPicture || state.newestFrame == nil else { return (nil, false) }
            state.end = end
            state.events = []
            state.firstEvent = 0
            state.waitingFrame = nil
            let hasBegun = state.firstFrame == nil
            state.firstFrame = nil
            if hasBegun, let time, var newest = state.newestFrame, time > newest.time,
                time < ProjectLimits.maxDuration
            {
                newest.time = time
                state.waitingFrame = newest
            }
            state.newestFrame = nil
            return (state.takeReader(), true)
        }
        reader?.resume()
        if isFirst { onEnd() }
    }

    fileprivate func next() async throws(CaptureError) -> CaptureSample? {
        while true {
            // A reader that always finds a sample waiting never reaches the wait below.
            if Task.isCancelled { stop() }
            switch state.withLock({ $0.takeNext() }) {
            case .sample(let sample): return sample
            case .ended(.stopped): return nil
            case .ended(.failed(let error)): throw error
            case .wait: await waitForSample()
            }
        }
    }

    /// Returns when there may be something to read. Cancelling the reader's task stops the recording.
    private func waitForSample() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (reader: CheckedContinuation<Void, Never>) in
                let isReady = state.withLock { state -> Bool in
                    if state.end != nil || state.firstFrame != nil || state.waitingFrame != nil
                        || state.firstEvent < state.events.count
                    {
                        return true
                    }
                    state.reader = reader
                    return false
                }
                if isReady { reader.resume() }
            }
        } onCancel: {
            stop()
        }
    }

    private static func haveOneShape(_ one: CaptureFrame, _ other: CaptureFrame) -> Bool {
        CVPixelBufferGetWidth(one.pixelBuffer) == CVPixelBufferGetWidth(other.pixelBuffer)
            && CVPixelBufferGetHeight(one.pixelBuffer) == CVPixelBufferGetHeight(other.pixelBuffer)
            && CVPixelBufferGetPixelFormatType(one.pixelBuffer) == CVPixelBufferGetPixelFormatType(other.pixelBuffer)
    }
}

/// The samples of one live recording. Iterate them once: the first iterator to ask for a
/// sample gets them all, and any other iterator ends at once. Releasing the samples and
/// their iterator stops the recording.
public struct LiveSamples: AsyncSequence, Sendable {
    public typealias Element = CaptureSample
    public typealias Failure = CaptureError

    private let lease: Lease

    init(_ channel: SampleChannel) {
        lease = Lease(channel: channel)
    }

    public func makeAsyncIterator() -> Iterator { Iterator(lease: lease) }

    fileprivate final class Lease: Sendable {
        let channel: SampleChannel

        init(channel: SampleChannel) {
            self.channel = channel
        }

        deinit { channel.stop() }
    }

    public struct Iterator: AsyncIteratorProtocol {
        public typealias Element = CaptureSample
        public typealias Failure = CaptureError

        fileprivate let lease: Lease
        private var hasAsked = false
        private var ownsSamples = false

        fileprivate init(lease: Lease) {
            self.lease = lease
        }

        public mutating func next() async throws(CaptureError) -> CaptureSample? {
            if !hasAsked {
                hasAsked = true
                ownsSamples = !lease.channel.isClaimed.exchange(true, ordering: .relaxed)
            }
            guard ownsSamples else { return nil }
            return try await lease.channel.next()
        }
    }
}

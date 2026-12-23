import ClipCutCore
import CoreVideo

/// Something that records the screen: a display, a window, an area, or a synthetic
/// source in tests.
///
/// `start()` returns the samples of one recording. Frames and pointer events share one
/// clock: `MediaTime` from zero at the first frame, the same clock as the events file.
/// Frame times always increase. Event times never decrease. A source may deliver an event
/// slightly after a frame with a later time, so consumers that need both in one order
/// should sort by time.
///
/// The samples have one consumer. Iterate them once, from one task. Every source keeps this
/// rule: the first iterator to ask for a sample gets them all, and any other iterator ends at
/// once. A source built on a stream that splits elements between iterators needs its own
/// claim on the first `next()` call to keep it.
///
/// The samples end without an error after `stop()`, when the consuming task is cancelled,
/// or when a finite source runs out. They end with a `CaptureError` when capture fails, for
/// example when the display is disconnected. Either way the source is then stopped and
/// `start()` may be called again. A consumer that leaves early should call `stop()`;
/// releasing the samples also ends the recording.
///
/// `stop()` ends the samples: frames and pointer events not yet delivered are dropped, not
/// drained. A call to `next()` already under way may still return one sample; the call after
/// it returns `nil`. A source that only gets a frame when the picture changes, such as a
/// screen, delivers one more frame before that `nil`: the picture as it was at the moment of
/// `stop()`, timed at that moment, so the recording runs to the stop and not just to the
/// last change.
///
/// A source never buffers samples without bound. When the consumer falls behind, a source
/// may drop frames, but it never drops pointer events for that reason. Frame times show
/// which frames were dropped. If the consumer stops reading while the pointer keeps moving,
/// pointer events wait in a bounded backlog; when it is full, the samples end with
/// `CaptureError.fellBehind` rather than lose an event.
///
/// Every pointer event a source delivers can be stored in an events file: it passes
/// `InputEvent.isValid`. A source that takes events from the system clamps scroll amounts to
/// `±InputEvent.maxMagnitude` and leaves out an event whose position, cursor name or time
/// cannot be stored. An events file holds `InputEventLog.maxEvents` events in
/// `InputEventLog.maxSize` bytes. A recording that gets near either limit goes on without
/// moves and scrolls, keeping presses, releases and cursor changes, and one that reaches
/// it goes on without pointer events. Such a source ends its samples without an error when
/// a frame reaches `ProjectLimits.maxDuration`.
public protocol CaptureSource: Sendable {
    associatedtype Samples: AsyncSequence<CaptureSample, CaptureError> & Sendable

    /// Begins a recording. Throws `alreadyRunning` if one is in progress, and
    /// `permissionDenied` if the user has not allowed screen recording.
    func start() async throws(CaptureError) -> Samples

    /// Ends the current recording. Does nothing if none is running.
    func stop() async
}

/// One item from a capture source.
public enum CaptureSample: Sendable {
    case frame(CaptureFrame)
    case input(InputEvent)
}

/// A captured video frame.
///
/// The pixel buffer is not written to after it is delivered, so it can be passed between
/// tasks. Consumers must not write to it either: sources reuse buffers once they are
/// released, and may rely on what they drew into them.
public struct CaptureFrame: @unchecked Sendable {
    public var time: MediaTime
    public var pixelBuffer: CVPixelBuffer
    /// Frame pixels in one point of what is recorded, when the recording started. `nil` if
    /// the source does not know it. A recording keeps the value of its first frame.
    public var pixelsPerPoint: Double?

    public init(time: MediaTime, pixelBuffer: CVPixelBuffer, pixelsPerPoint: Double? = nil) {
        self.time = time
        self.pixelBuffer = pixelBuffer
        self.pixelsPerPoint = pixelsPerPoint
    }
}

public enum CaptureError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The user has not allowed ClipCut to record the screen.
    case permissionDenied
    case alreadyRunning
    case invalidConfiguration(String)
    /// The display or window went away, for example a display was unplugged or a window closed.
    case sourceUnavailable(String)
    case resourceAllocation(String)
    /// The system stopped capture for a reason of its own.
    case interrupted(String)
    /// The consumer stopped reading for so long that pointer events could no longer be kept.
    case fellBehind
    /// ClipCut's own windows could not be left out, so a recording could show them.
    /// The system names a process for that only while it has a window open. Nothing was
    /// recorded.
    case ownWindowsNotHidden

    public var description: String {
        switch self {
        case .permissionDenied: "screen recording is not allowed in System Settings"
        case .alreadyRunning: "a recording is already running"
        case .invalidConfiguration(let detail): "invalid capture settings: \(detail)"
        case .sourceUnavailable(let detail): "the recorded source is no longer available: \(detail)"
        case .resourceAllocation(let what): "could not allocate \(what)"
        case .interrupted(let detail): "capture stopped: \(detail)"
        case .fellBehind: "capture stopped: the recording fell too far behind to keep every pointer event"
        case .ownWindowsNotHidden: "could not leave ClipCut's own windows out of the recording"
        }
    }
}

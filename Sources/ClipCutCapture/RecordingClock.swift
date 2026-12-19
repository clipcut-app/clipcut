import ClipCutCore
import Synchronization

/// Turns the system clock times on a live source's frames into recording times, which start
/// at zero with the first frame.
final class RecordingClock: Sendable {
    private let firstFrame = Mutex<Int64?>(nil)

    /// The recording time of a frame stamped `nanoseconds` on the system clock. The first
    /// frame asked about becomes time zero; a frame stamped before it gets a negative time.
    func frameTime(at nanoseconds: Int64) -> MediaTime {
        let first = firstFrame.withLock { first -> Int64 in
            if first == nil { first = nanoseconds }
            return first ?? nanoseconds
        }
        return Self.span(from: first, to: nanoseconds)
    }

    /// The recording time at `nanoseconds` on the system clock, or `nil` before the first frame.
    func time(at nanoseconds: Int64) -> MediaTime? {
        firstFrame.withLock { $0 }.map { Self.span(from: $0, to: nanoseconds) }
    }

    /// Clock times that are too far apart to subtract give the nearest time that can be stored.
    private static func span(from first: Int64, to later: Int64) -> MediaTime {
        let (span, overflowed) = later.subtractingReportingOverflow(first)
        return MediaTime(nanoseconds: overflowed ? (later > first ? .max : .min) : span)
    }
}

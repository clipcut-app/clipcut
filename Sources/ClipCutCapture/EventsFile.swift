import ClipCutCore
import Foundation

/// Writes a recording's events file as the events arrive, so the pointer data is on disk
/// with the movie if the recording is cut short, and the stop only has to write what is
/// still in the buffer.
///
/// Every line is written whole or not at all: after a failed write the file is cut back
/// to its last whole line and no more events are written, so what is on disk always loads.
/// An event the file could not hold is left out; the source's gate keeps that from
/// happening. Not for use from more than one task.
final class EventsFile {
    static let bufferSize = 64 * 1024
    /// The longest stretch of recording whose events wait in the buffer, about as long as
    /// a movie fragment, so a recording cut short loses about as much pointer data as video.
    static let flushInterval = MediaTime.milliseconds(2000)

    private var descriptor: Int32
    private let maxEvents: Int
    private let maxSize: Int
    private let encoder = JSONEncoder()
    private var buffer = Data()
    /// Bytes of whole lines written to the file, and the events in them.
    private var written = 0
    private var writtenCount = 0
    /// Bytes of whole lines written or waiting in the buffer.
    private(set) var size: Int
    private(set) var count = 0
    private(set) var leftOut = 0
    private(set) var hasFailed = false
    private var lastTime = MediaTime.zero
    /// The time of the first event in the buffer.
    private var bufferStart: MediaTime?

    /// Takes over `descriptor`, a new empty file open for writing, and starts it with the header.
    /// Writes all of the data to the descriptor, or returns the error number. Tests stand
    /// in a disk that fills part-way through a write.
    typealias Writer = (Data, Int32) -> Int32?

    private let writeAll: Writer

    init(
        descriptor: Int32, maxEvents: Int = InputEventLog.maxEvents, maxSize: Int = InputEventLog.maxSize,
        writeAll: @escaping Writer = { PackageFolder.writeAll($0, to: $1) }
    ) {
        self.descriptor = descriptor
        self.writeAll = writeAll
        self.maxEvents = min(maxEvents, InputEventLog.maxEvents)
        self.maxSize = min(maxSize, InputEventLog.maxSize)
        encoder.outputFormatting = [.sortedKeys]
        // The header and its line break, as the file format writes them.
        buffer = (try? InputEventLog.encode([])) ?? Data()
        size = buffer.count
    }

    deinit { closeFile() }

    /// Adds an event. Returns `false` if it is left out: one that cannot be stored, is
    /// earlier than the event before it, or would take the file past its limits.
    @discardableResult
    func append(_ event: InputEvent) -> Bool {
        guard !hasFailed, descriptor >= 0, event.isValid, event.time >= lastTime, count < maxEvents,
            var line = try? encoder.encode(event), size + line.count + 1 <= maxSize
        else {
            leftOut += 1
            return false
        }
        line.append(0x0A)
        buffer.append(line)
        size += line.count
        count += 1
        lastTime = event.time
        if bufferStart == nil { bufferStart = event.time }
        if buffer.count >= Self.bufferSize { flush() } else { keepUp(at: event.time) }
        return true
    }

    /// Writes the buffer if its first event is `flushInterval` older than `time`, the
    /// recording's time now, so events do not wait in memory while the pointer is still.
    func keepUp(at time: MediaTime) {
        // Times are at most 24 hours apart, so the difference cannot overflow.
        guard let bufferStart, time >= bufferStart, time - bufferStart >= Self.flushInterval else { return }
        flush()
    }

    /// Writes what is in the buffer, saves the file to disk and closes it. Returns whether
    /// the file holds at least one event.
    func finish() -> Bool {
        flush()
        if !hasFailed, descriptor >= 0, fsync(descriptor) != 0 { hasFailed = true }
        closeFile()
        return count > 0
    }

    private func flush() {
        guard !hasFailed, descriptor >= 0, !buffer.isEmpty else { return }
        if writeAll(buffer, descriptor) == nil {
            written += buffer.count
            writtenCount = count
        } else {
            // Cut back to the last whole line, so the file still loads.
            hasFailed = true
            size = written
            // If even that fails, the file may end in part of a line, so it names no events.
            count = ftruncate(descriptor, off_t(written)) == 0 ? writtenCount : 0
        }
        buffer.removeAll(keepingCapacity: true)
        bufferStart = nil
    }

    private func closeFile() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }
}

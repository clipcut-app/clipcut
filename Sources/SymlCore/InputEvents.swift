import Foundation

/// A pointer event recorded alongside the video, used to redraw the cursor and plan zooms.
///
/// Positions are in recording pixels with the origin at the top left of the recorded area.
/// Times share the video's clock, starting at zero with the first frame.
public struct InputEvent: Hashable, Sendable {
    public var time: MediaTime
    public var kind: Kind

    public init(time: MediaTime, kind: Kind) {
        self.time = time
        self.kind = kind
    }

    public enum Kind: Hashable, Sendable {
        case move(x: Double, y: Double)
        case press(MouseButton, x: Double, y: Double)
        case release(MouseButton, x: Double, y: Double)
        case scroll(dx: Double, dy: Double)
        /// The system cursor changed, for example to a text beam. Names use the same characters as IDs.
        /// Treat a name as a lookup key with a fallback for unknown names, never as part of a file path.
        case cursorShape(String)
    }

    public enum MouseButton: String, Hashable, Sendable, Codable {
        case left, right, other
    }
}

extension InputEvent: Codable {
    private enum CodingKeys: String, CodingKey { case t, type, x, y, button, dx, dy, shape }
    private enum EventType: String, Codable { case move, press, release, scroll, cursor }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(MediaTime.self, forKey: .t)
        switch try c.decode(EventType.self, forKey: .type) {
        case .move:
            kind = .move(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y))
        case .press:
            kind = .press(
                try c.decode(MouseButton.self, forKey: .button),
                x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y))
        case .release:
            kind = .release(
                try c.decode(MouseButton.self, forKey: .button),
                x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y))
        case .scroll:
            kind = .scroll(dx: try c.decode(Double.self, forKey: .dx), dy: try c.decode(Double.self, forKey: .dy))
        case .cursor:
            kind = .cursorShape(try c.decode(String.self, forKey: .shape))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(time, forKey: .t)
        switch kind {
        case .move(let x, let y):
            try c.encode(EventType.move, forKey: .type)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
        case .press(let button, let x, let y), .release(let button, let x, let y):
            if case .press = kind {
                try c.encode(EventType.press, forKey: .type)
            } else {
                try c.encode(EventType.release, forKey: .type)
            }
            try c.encode(button, forKey: .button)
            try c.encode(x, forKey: .x)
            try c.encode(y, forKey: .y)
        case .scroll(let dx, let dy):
            try c.encode(EventType.scroll, forKey: .type)
            try c.encode(dx, forKey: .dx)
            try c.encode(dy, forKey: .dy)
        case .cursorShape(let shape):
            try c.encode(EventType.cursor, forKey: .type)
            try c.encode(shape, forKey: .shape)
        }
    }
}

public enum InputEventLogError: Error, Equatable, CustomStringConvertible {
    case tooLarge(bytes: Int)
    case missingHeader
    case unsupportedVersion(Int)
    case malformedLine(Int, String)
    case outOfOrder(line: Int)
    case tooManyEvents
    case tooManyLines
    case unreadable(String)

    public var description: String {
        switch self {
        case .tooLarge: "events file is larger than the \(InputEventLog.maxSize)-byte limit"
        case .missingHeader: "events file must start with {\"format\":\"syml-events\",\"version\":1}"
        case .unsupportedVersion(let version): "events format version \(version) is not supported"
        case .malformedLine(let line, let detail): "line \(line): \(detail)"
        case .outOfOrder(let line): "line \(line): events must be in time order"
        case .tooManyEvents: "events file has more than \(InputEventLog.maxEvents) events"
        case .tooManyLines: "events file has more than \(InputEventLog.maxLines) lines"
        case .unreadable(let reason): "events file \(reason)"
        }
    }
}

/// The events file: JSON Lines, a header line followed by one event per line in time order.
///
/// The file can be written by Syml while recording, or supplied by another tool
/// (for example browser automation that never moves the real pointer).
public enum InputEventLog {
    public static let formatName = "syml-events"
    /// The name in recordings made while the app was called ClipCut. Read, never written.
    static let formerFormatName = "clipcut-events"
    public static let currentVersion = 1
    /// About two million events: several hours of pointer data at 120 Hz.
    public static let maxSize = 64 * 1024 * 1024
    public static let maxLineLength = 4096
    public static let maxEvents = 2_000_000
    /// Counts blank lines too, so a file of empty lines is refused early.
    public static let maxLines = 4_000_000

    private struct Header: Codable {
        var format: String
        var version: Int
    }

    /// The limits `decode` and `encode` apply. Tests pass smaller ones so that each
    /// boundary can be checked without building a file at full size.
    struct Limits {
        var size = InputEventLog.maxSize
        var lineLength = InputEventLog.maxLineLength
        var events = InputEventLog.maxEvents
        var lines = InputEventLog.maxLines

        static let standard = Limits()
    }

    /// Reads and decodes an events file, refusing links and files over `maxSize`.
    public static func load(_ url: URL) throws -> [InputEvent] {
        let data: Data
        do {
            data = try BoundedFile.contents(of: url, limit: maxSize)
        } catch .tooLarge {
            throw InputEventLogError.tooLarge(bytes: maxSize + 1)
        } catch {
            throw InputEventLogError.unreadable(error.description)
        }
        return try decode(data)
    }

    public static func decode(_ data: Data) throws(InputEventLogError) -> [InputEvent] {
        try decode(data, limits: .standard)
    }

    static func decode(_ data: Data, limits: Limits) throws(InputEventLogError) -> [InputEvent] {
        guard data.count <= limits.size else { throw .tooLarge(bytes: data.count) }
        let decoder = JSONDecoder()
        var lines = LineIterator(data: data)

        guard let first = lines.next(), first.count <= limits.lineLength,
            let header = try? decoder.decode(Header.self, from: first),
            [formatName, formerFormatName].contains(header.format)
        else { throw .missingHeader }
        guard header.version == currentVersion else { throw .unsupportedVersion(header.version) }

        var events: [InputEvent] = []
        var lineNumber = 1
        while let line = lines.next() {
            lineNumber += 1
            guard lineNumber <= limits.lines else { throw .tooManyLines }
            guard line.count <= limits.lineLength else { throw .malformedLine(lineNumber, "line is too long") }
            if line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) { continue }
            guard events.count < limits.events else { throw .tooManyEvents }
            let event: InputEvent
            do {
                event = try decoder.decode(InputEvent.self, from: line)
            } catch let error as DecodingError {
                throw .malformedLine(lineNumber, error.summary)
            } catch {
                throw .malformedLine(lineNumber, "not valid JSON")
            }
            if let previous = events.last, event.time < previous.time { throw .outOfOrder(line: lineNumber) }
            if !event.isValid { throw .malformedLine(lineNumber, "has an invalid value") }
            events.append(event)
        }
        return events
    }

    /// Yields one line at a time without copying the file or building a list of lines.
    private struct LineIterator {
        let data: Data
        var position: Data.Index

        init(data: Data) {
            self.data = data
            self.position = data.startIndex
        }

        mutating func next() -> Data.SubSequence? {
            guard position < data.endIndex else { return nil }
            let end = data[position...].firstIndex(of: 0x0A) ?? data.endIndex
            let line = data[position..<end]
            position = end < data.endIndex ? data.index(after: end) : end
            return line
        }
    }

    /// Writes events in the file format. Refuses an invalid event or events out of time
    /// order, reporting the line the event would have been on, and output over the file
    /// limits, so every file this writes can be read back.
    public static func encode(_ events: [InputEvent]) throws -> Data {
        try encode(events, limits: .standard)
    }

    static func encode(_ events: [InputEvent], limits: Limits) throws -> Data {
        guard events.count <= limits.events else { throw InputEventLogError.tooManyEvents }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(Header(format: formatName, version: currentVersion))
        for (index, event) in events.enumerated() {
            let lineNumber = index + 2
            if index > 0, event.time < events[index - 1].time {
                throw InputEventLogError.outOfOrder(line: lineNumber)
            }
            if !event.isValid { throw InputEventLogError.malformedLine(lineNumber, "has an invalid value") }
            data.append(0x0A)
            data.append(try encoder.encode(event))
            if data.count >= limits.size { throw InputEventLogError.tooLarge(bytes: data.count + 1) }
        }
        data.append(0x0A)
        return data
    }
}

extension InputEvent {
    /// The largest absolute value of a position or scroll delta. About 60 times the
    /// largest recording, so a pointer far outside the recorded area still fits, while
    /// any valid value can be scaled and converted to a 32-bit integer without overflow.
    public static let maxMagnitude = 1_000_000.0

    /// Whether the event can be stored in an events file: its time is from zero to
    /// `ProjectLimits.maxDuration`, positions and scroll deltas are within
    /// `±maxMagnitude`, and a cursor shape name is a valid ID.
    ///
    /// `InputEventLog` applies this rule when it reads and writes, so code that reads
    /// loaded events can rely on it. Anything that produces events, such as a capture
    /// source, should check events with it too.
    public var isValid: Bool {
        guard time >= .zero, time <= ProjectLimits.maxDuration else { return false }
        return switch kind {
        case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y):
            Self.isInRange(x) && Self.isInRange(y)
        case .scroll(let dx, let dy): Self.isInRange(dx) && Self.isInRange(dy)
        case .cursorShape(let shape): ElementID.isValid(shape)
        }
    }

    /// False for NaN as well as for values out of range.
    private static func isInRange(_ value: Double) -> Bool {
        (-maxMagnitude...maxMagnitude).contains(value)
    }
}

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
        /// The system cursor changed, for example to a text beam. Names are listed in the format docs.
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

    public var description: String {
        switch self {
        case .tooLarge(let bytes): "events file is \(bytes) bytes; the limit is \(InputEventLog.maxSize)"
        case .missingHeader: "events file must start with {\"format\":\"clipcut-events\",\"version\":1}"
        case .unsupportedVersion(let version): "events format version \(version) is not supported"
        case .malformedLine(let line, let detail): "line \(line): \(detail)"
        case .outOfOrder(let line): "line \(line): events must be in time order"
        case .tooManyEvents: "events file has more than \(InputEventLog.maxEvents) events"
        }
    }
}

/// The events file: JSON Lines, a header line followed by one event per line in time order.
///
/// The file can be written by ClipCut while recording, or supplied by another tool
/// (for example browser automation that never moves the real pointer).
public enum InputEventLog {
    public static let formatName = "clipcut-events"
    public static let currentVersion = 1
    public static let maxSize = 512 * 1024 * 1024
    public static let maxLineLength = 4096
    public static let maxEvents = 20_000_000

    private struct Header: Codable {
        var format: String
        var version: Int
    }

    public static func decode(_ data: Data) throws(InputEventLogError) -> [InputEvent] {
        guard data.count <= maxSize else { throw .tooLarge(bytes: data.count) }
        let decoder = JSONDecoder()
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).makeIterator()

        guard let first = lines.next(), let header = try? decoder.decode(Header.self, from: first),
            header.format == formatName
        else { throw .missingHeader }
        guard header.version == currentVersion else { throw .unsupportedVersion(header.version) }

        var events: [InputEvent] = []
        var lineNumber = 1
        while let line = lines.next() {
            lineNumber += 1
            if line.isEmpty || line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) { continue }
            guard line.count <= maxLineLength else { throw .malformedLine(lineNumber, "line is too long") }
            guard events.count < maxEvents else { throw .tooManyEvents }
            let event: InputEvent
            do {
                event = try decoder.decode(InputEvent.self, from: line)
            } catch let error as DecodingError {
                throw .malformedLine(lineNumber, error.summary)
            } catch {
                throw .malformedLine(lineNumber, "not valid JSON")
            }
            if let previous = events.last, event.time < previous.time { throw .outOfOrder(line: lineNumber) }
            if !event.hasFiniteValues { throw .malformedLine(lineNumber, "coordinates must be numbers") }
            events.append(event)
        }
        return events
    }

    public static func encode(_ events: [InputEvent]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(Header(format: formatName, version: currentVersion))
        for event in events {
            data.append(0x0A)
            data.append(try encoder.encode(event))
        }
        data.append(0x0A)
        return data
    }
}

extension InputEvent {
    var hasFiniteValues: Bool {
        switch kind {
        case .move(let x, let y), .press(_, let x, let y), .release(_, let x, let y): x.isFinite && y.isFinite
        case .scroll(let dx, let dy): dx.isFinite && dy.isFinite
        case .cursorShape(let shape): !shape.isEmpty && shape.count <= 64
        }
    }
}

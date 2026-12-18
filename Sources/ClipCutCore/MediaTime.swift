/// A point in time, or a length of time, on a recording's clock.
///
/// Stored as whole nanoseconds so that arithmetic is exact and the value can be
/// compared, hashed and written to disk without floating-point drift.
/// In `project.json` it is written as a plain integer.
public struct MediaTime: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public var nanoseconds: Int64

    public init(nanoseconds: Int64) {
        self.nanoseconds = nanoseconds
    }

    /// Rounds to the nearest nanosecond. Returns `nil` for NaN, infinity, or a value
    /// too large to store, so input from users and files can never trap.
    public init?(seconds: Double) {
        guard let nanoseconds = Int64(exactly: (seconds * 1_000_000_000).rounded()) else { return nil }
        self.nanoseconds = nanoseconds
    }

    public static let zero = MediaTime(nanoseconds: 0)

    public static func milliseconds(_ value: Int64) -> MediaTime { MediaTime(nanoseconds: value * 1_000_000) }

    public var seconds: Double { Double(nanoseconds) / 1_000_000_000 }

    public static func < (lhs: MediaTime, rhs: MediaTime) -> Bool { lhs.nanoseconds < rhs.nanoseconds }
    public static func + (lhs: MediaTime, rhs: MediaTime) -> MediaTime {
        MediaTime(nanoseconds: lhs.nanoseconds + rhs.nanoseconds)
    }
    public static func - (lhs: MediaTime, rhs: MediaTime) -> MediaTime {
        MediaTime(nanoseconds: lhs.nanoseconds - rhs.nanoseconds)
    }
    public static func += (lhs: inout MediaTime, rhs: MediaTime) { lhs = lhs + rhs }
    public static func -= (lhs: inout MediaTime, rhs: MediaTime) { lhs = lhs - rhs }

    public init(from decoder: any Decoder) throws {
        nanoseconds = try decoder.singleValueContainer().decode(Int64.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(nanoseconds)
    }

    /// Seconds with millisecond precision, for people to read.
    public var description: String {
        let millis = (Double(nanoseconds) / 1_000_000).rounded()
        let sign = millis < 0 ? "-" : ""
        let whole = Int64(abs(millis))
        return "\(sign)\(whole / 1000).\(String(whole % 1000).leftPadded(to: 3))s"
    }
}

/// A half-open span of time: `start` is included, `end` is not.
public struct TimeRange: Hashable, Sendable, Codable, CustomStringConvertible {
    public var start: MediaTime
    public var end: MediaTime

    public init(start: MediaTime, end: MediaTime) {
        self.start = start
        self.end = end
    }

    public var duration: MediaTime { end - start }
    public var isEmpty: Bool { end <= start }

    public func contains(_ time: MediaTime) -> Bool { time >= start && time < end }

    public func overlaps(_ other: TimeRange) -> Bool { start < other.end && other.start < end }

    /// The part of this range inside `other`, or `nil` if they do not overlap.
    public func clamped(to other: TimeRange) -> TimeRange? {
        let clamped = TimeRange(start: max(start, other.start), end: min(end, other.end))
        return clamped.isEmpty ? nil : clamped
    }

    public var description: String { "\(start)–\(end)" }
}

extension String {
    func leftPadded(to length: Int, with pad: Character = "0") -> String {
        count >= length ? self : String(repeating: pad, count: length - count) + self
    }
}

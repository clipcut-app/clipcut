import Foundation

/// The contents of `project.json`: everything needed to turn a recording into a finished video.
///
/// A project never changes the recorded media. Every edit is stored here and
/// applied when the video is previewed or exported. See `docs/project-format.md`.
public struct Project: Hashable, Sendable, Codable {
    /// The format version this build writes. Older versions are migrated on load.
    public static let currentFormatVersion = 4

    public var formatVersion: Int
    public var id: UUID
    /// Stored to the second, so a project compares equal to itself after a save and load.
    public var createdAt: Date
    public var recording: Recording
    public var timeline: Timeline
    public var style: Style
    public var cursor: CursorSettings
    public var zoom: ZoomSettings

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
        recording: Recording,
        duration: MediaTime,
        style: Style = Style(),
        cursor: CursorSettings = CursorSettings(),
        zoom: ZoomSettings = ZoomSettings()
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.id = id
        self.createdAt = createdAt
        self.recording = recording
        self.timeline = Timeline(sourceDuration: duration)
        self.style = style
        self.cursor = cursor
        self.zoom = zoom
    }
}

/// The recorded media inside the project package. Paths are relative to the package root.
public struct Recording: Hashable, Sendable, Codable {
    public var video: String
    /// Cursor and click events, if they were recorded. See `InputEventLog`.
    public var events: String?
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Recording pixels in one point of the recorded display, from 1 to 4, for
    /// giving the cursor its recorded size. `nil` when it is not known, as in every project of
    /// format version 1 or 2.
    public var pixelsPerPoint: Double?

    public static let pixelsPerPointRange = 1.0...4.0

    /// ``pixelsPerPoint`` for drawing. Where it is not known this is 2, the value of a
    /// Retina display.
    public var assumedPixelsPerPoint: Double { Self.possible(pixelsPerPoint) ?? 2 }

    /// - Parameter pixelsPerPoint: A value no display has is stored as not known. It only
    ///   sizes the cursor, so it must not keep a recording from being saved.
    public init(
        video: String, events: String? = nil, pixelWidth: Int, pixelHeight: Int, pixelsPerPoint: Double? = nil
    ) {
        self.video = video
        self.events = events
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pixelsPerPoint = Self.possible(pixelsPerPoint)
    }

    /// A `pixelsPerPoint` that is out of range or not a number is read as not known, so it
    /// does not keep the project from opening.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            video: try container.decode(String.self, forKey: .video),
            events: try container.decodeIfPresent(String.self, forKey: .events),
            pixelWidth: try container.decode(Int.self, forKey: .pixelWidth),
            pixelHeight: try container.decode(Int.self, forKey: .pixelHeight),
            pixelsPerPoint: try? container.decodeIfPresent(Double.self, forKey: .pixelsPerPoint))
    }

    private static func possible(_ value: Double?) -> Double? {
        guard let value, pixelsPerPointRange.contains(value) else { return nil }
        return value
    }
}

/// How the recording sits in the frame.
///
/// Sizes are fractions of the frame's shorter side, so a project looks the same at
/// any export size. Sizes given in pixels, such as the editor's sliders, refer to a
/// frame whose shorter side is `referenceSize`.
public struct Style: Hashable, Sendable, Codable {
    public var background: Background
    /// Space around the recording, as a fraction of the frame's shorter side.
    /// 0 to 128 px at `referenceSize`. The editor's slider stops at 64.
    public var padding: Double
    /// Corner radius of the recording, as a fraction of the frame's shorter side.
    /// 0 to 32 px at `referenceSize`.
    public var cornerRadius: Double
    /// Shadow strength behind the recording. 0 to 1.
    public var shadow: Double

    /// The frame's shorter side, in pixels, that pixel sizes refer to: the 800 × 450 frame
    /// the editor's design is drawn at. Shadow sizes use the same reference.
    public static let referenceSize = 450.0

    public static let paddingRange = 0.0...(128 / referenceSize)
    public static let cornerRadiusRange = 0.0...(32 / referenceSize)
    public static let shadowRange = 0.0...1.0

    public init(
        background: Background = .solid(RGBAColor(red: 0x4A, green: 0x52, blue: 0x33)),
        padding: Double = 12 / Style.referenceSize,
        cornerRadius: Double = 10 / Style.referenceSize,
        shadow: Double = 0.5
    ) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
    }
}

public enum Background: Hashable, Sendable, Codable {
    case solid(RGBAColor)
    /// A straight gradient. Angle in degrees, 0 runs left to right, 90 runs top to bottom.
    case linearGradient(from: RGBAColor, to: RGBAColor, angle: Double)

    private enum CodingKeys: String, CodingKey { case kind, color, from, to, angle }
    private enum Kind: String, Codable { case solid, linearGradient }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .solid:
            self = .solid(try container.decode(RGBAColor.self, forKey: .color))
        case .linearGradient:
            self = .linearGradient(
                from: try container.decode(RGBAColor.self, forKey: .from),
                to: try container.decode(RGBAColor.self, forKey: .to),
                angle: try container.decode(Double.self, forKey: .angle)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .solid(let color):
            try container.encode(Kind.solid, forKey: .kind)
            try container.encode(color, forKey: .color)
        case .linearGradient(let from, let to, let angle):
            try container.encode(Kind.linearGradient, forKey: .kind)
            try container.encode(from, forKey: .from)
            try container.encode(to, forKey: .to)
            try container.encode(angle, forKey: .angle)
        }
    }
}

/// An sRGB colour, written in JSON as `#RRGGBB` or `#RRGGBBAA`.
public struct RGBAColor: Hashable, Sendable, Codable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 0xFF) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(hex: String) {
        guard hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit),
            let value = UInt32(digits, radix: 16)
        else { return nil }
        let rgba = digits.count == 6 ? value << 8 | 0xFF : value
        self.init(
            red: UInt8(rgba >> 24 & 0xFF),
            green: UInt8(rgba >> 16 & 0xFF),
            blue: UInt8(rgba >> 8 & 0xFF),
            alpha: UInt8(rgba & 0xFF)
        )
    }

    public var hex: String {
        let parts = alpha == 0xFF ? [red, green, blue] : [red, green, blue, alpha]
        return "#" + parts.map { String($0, radix: 16, uppercase: true).leftPadded(to: 2) }.joined()
    }

    public var description: String { hex }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let color = RGBAColor(hex: string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "expected a colour like #1A2B3C or #1A2B3CFF")
        }
        self = color
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

/// The cursor is drawn from recorded events, so all of this can change after recording.
public struct CursorSettings: Hashable, Sendable, Codable {
    /// Size relative to the recorded cursor. 0.5 to 4.
    public var scale: Double
    /// How much the cursor path is smoothed. 0 draws the raw path.
    public var smoothing: Double
    /// Fade the cursor out when it has not moved for a while.
    public var hideWhenIdle: Bool

    public static let scaleRange = 0.5...4.0
    public static let smoothingRange = 0.0...1.0

    public init(scale: Double = 1, smoothing: Double = 0.5, hideWhenIdle: Bool = false) {
        self.scale = scale
        self.smoothing = smoothing
        self.hideWhenIdle = hideWhenIdle
    }
}

/// See ``Project/playingZooms`` for which of the zooms play.
public struct ZoomSettings: Hashable, Sendable, Codable {
    /// Whether the zooms planned from clicks play. They are off unless the user turns them on
    /// for this project. Zooms added by hand always play.
    public var isEnabled: Bool
    /// In the order they were added. Where two are too close to both play, the later one does.
    public var regions: [ZoomRegion]

    public init(isEnabled: Bool = false, regions: [ZoomRegion] = []) {
        self.isEnabled = isEnabled
        self.regions = regions
    }
}

public struct ZoomRegion: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    /// Source time, so a zoom stays on the moment it was made for when cuts change.
    public var range: TimeRange
    /// 1 is no zoom. Up to 4.
    public var scale: Double
    /// Point to zoom on, from (0, 0) at the top left to (1, 1) at the bottom right.
    /// `nil` follows the cursor.
    public var focus: NormalizedPoint?
    /// Whether it was added by hand. Otherwise it was planned from clicks, also once it has
    /// been changed.
    public var isAdded: Bool

    public static let scaleRange = 1.0...4.0

    public init(
        id: String, range: TimeRange, scale: Double, focus: NormalizedPoint? = nil, isAdded: Bool = false
    ) {
        self.id = id
        self.range = range
        self.scale = scale
        self.focus = focus
        self.isAdded = isAdded
    }

    private enum CodingKeys: String, CodingKey { case id, range, scale, focus, isAdded }

    /// Files without `isAdded` have only zooms planned from clicks.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            range: try container.decode(TimeRange.self, forKey: .range),
            scale: try container.decode(Double.self, forKey: .scale),
            focus: try container.decodeIfPresent(NormalizedPoint.self, forKey: .focus),
            isAdded: decoder.reads(version: 4)
                ? try container.decodeIfPresent(Bool.self, forKey: .isAdded) ?? false : false)
    }

    /// Writes `isAdded` only when it is set, which keeps the largest project within its limit.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(range, forKey: .range)
        try container.encode(scale, forKey: .scale)
        try container.encodeIfPresent(focus, forKey: .focus)
        if isAdded { try container.encode(true, forKey: .isAdded) }
    }
}

public struct NormalizedPoint: Hashable, Sendable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

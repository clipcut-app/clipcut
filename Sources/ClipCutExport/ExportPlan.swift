import ClipCutCore

/// The limits an export keeps to. The defaults are what the app saves: a video that fits
/// inside 1920 × 1080 at no more than 60 frames a second.
public struct ExportSettings: Hashable, Sendable {
    /// The video is scaled down to fit inside this size. It is never scaled up.
    public var maxWidth: Int
    public var maxHeight: Int
    /// A recording with a higher rate is exported at this one. Kept within ``frameRateRange``.
    public var maxFramesPerSecond: Int
    /// Whether a video whose cursor can't be drawn, because the system's arrow can't be read,
    /// is saved without one. If not, the export fails. Set this only where the person is told.
    public var savesWithoutArrow = false
    /// Whether a name that is taken gets a number. Without one the export fails with
    /// `ExportError.namesTaken`, also when the name is taken while it runs.
    public var numbersTakenNames = true

    public static let frameRateRange = 1...240

    public init(maxWidth: Int = 1920, maxHeight: Int = 1080, maxFramesPerSecond: Int = 60) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFramesPerSecond = maxFramesPerSecond
    }
}

/// What an export of a project writes, worked out before any frame is drawn: the size of
/// the video, its frame rate, how many frames it has and the moment of the recording each
/// one shows.
///
/// The frame rate is constant. Frame `index` is shown at `index / framesPerSecond` seconds,
/// and the video's last frame ends at or just after the timeline's output duration, less
/// than one frame late.
public struct ExportPlan: Hashable, Sendable {
    /// In pixels. Both are even, as video encoders need, and at least 2.
    public let width: Int
    public let height: Int
    public let framesPerSecond: Int
    public let frameCount: Int
    /// The timeline's output duration.
    public let duration: MediaTime
    /// Bits per second the encoder aims for on average. A still screen takes far less.
    public let bitRate: Int

    private let map: TimelineMap

    /// Bits for each pixel of each frame. Enough for text to stay sharp in H.264.
    static let bitsPerPixelPercent = 7
    /// A small video's share of the file is mostly overhead, so it never aims below this.
    static let lowestBitRate = 200_000

    /// - Parameters:
    ///   - project: Must pass `Project.validate()`.
    ///   - recordingFramesPerSecond: The rate the recording was made at: one over the
    ///     shortest time between two of its frames. A screen recording only has a frame
    ///     when the picture changed, so the average rate of its movie is too low for the
    ///     parts that move. A rate that is not a number, or not above zero, counts as
    ///     unknown, and the export then uses the highest rate the settings allow.
    public init(
        project: Project, recordingFramesPerSecond: Double, settings: ExportSettings = ExportSettings()
    ) throws(ExportError) {
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalidProject(issues) }

        (width, height) = Self.fit(
            width: project.recording.pixelWidth, height: project.recording.pixelHeight,
            maxWidth: settings.maxWidth, maxHeight: settings.maxHeight)

        let range = ExportSettings.frameRateRange
        let highest = min(max(settings.maxFramesPerSecond, range.lowerBound), range.upperBound)
        let recorded = recordingFramesPerSecond
        // The comparison is false for NaN. Infinity is above zero and ends up at the highest rate.
        framesPerSecond = recorded > 0 ? Int(min(max(recorded.rounded(), 1), Double(highest))) : highest

        map = project.timeline.makeMap()
        duration = map.outputDuration
        // Every frame that starts before the end, so a last part shorter than a frame is kept.
        let frames = Self.divide(duration.nanoseconds, times: Int64(framesPerSecond), by: 1_000_000_000)
        frameCount = Int(frames.quotient + (frames.remainder > 0 ? 1 : 0))

        bitRate = max(width * height * framesPerSecond * Self.bitsPerPixelPercent / 100, Self.lowestBitRate)
    }

    /// The spans of source time the export shows, in order.
    public var keptSegments: [TimeRange] { map.keptSegments }

    /// When frame `index` is shown, in output time. `frameCount` gives the end of the last
    /// frame. An index outside `0...frameCount` gives the time of the nearest one inside.
    public func time(ofFrame index: Int) -> MediaTime {
        let index = Int64(min(max(index, 0), frameCount))
        return MediaTime(nanoseconds: Self.divide(index, times: 1_000_000_000, by: Int64(framesPerSecond)).quotient)
    }

    /// The frame that shows at `time` in the video, or the nearest one for a time outside it.
    func frame(showingAt time: MediaTime) -> Int {
        guard time > .zero else { return 0 }
        guard time < duration else { return frameCount - 1 }
        // Frame n starts at n / rate seconds, rounded down to a nanosecond.
        let started = Self.divide(time.nanoseconds + 1, times: Int64(framesPerSecond), by: 1_000_000_000)
        return Int(started.quotient) - (started.remainder == 0 ? 1 : 0)
    }

    /// The moment of the recording frame `index` shows, skipping trimmed and cut spans.
    /// `nil` for an index outside `0..<frameCount`.
    public func sourceTime(ofFrame index: Int) -> MediaTime? {
        guard (0..<frameCount).contains(index) else { return nil }
        return map.sourceTime(atOutput: time(ofFrame: index))
    }

    /// About how many bytes the file takes if every frame needs its full share of the bit
    /// rate, with 1% added for the file's own tables. Most files are smaller, because a
    /// still screen takes little. The bit rate is an average the encoder aims for, not a
    /// limit, so a busy recording can come out somewhat larger: leave a margin when checking
    /// free space against this.
    public var estimatedFileSize: Int {
        let video = Self.divide(Int64(bitRate), times: duration.nanoseconds, by: 8_000_000_000).quotient
        return Int(video + video / 100)
    }

    /// The recording's size, scaled down to fit inside the limits when it is larger, with
    /// each side rounded to an even number of pixels and never rounded up past a limit.
    static func fit(width: Int, height: Int, maxWidth: Int, maxHeight: Int) -> (width: Int, height: Int) {
        func evenDown(_ value: Int) -> Int { max(2, value - value % 2) }
        let limit = (width: evenDown(maxWidth), height: evenDown(maxHeight))
        let (width, height) = (max(1, width), max(1, height))
        if width <= limit.width, height <= limit.height { return (evenDown(width), evenDown(height)) }
        let scale = min(Double(limit.width) / Double(width), Double(limit.height) / Double(height))
        func scaled(_ side: Int, limit: Int) -> Int {
            min(limit, max(2, 2 * Int((Double(side) * scale / 2).rounded())))
        }
        return (scaled(width, limit: limit.width), scaled(height, limit: limit.height))
    }

    /// `value * factor / divisor` without overflow in the product. All three are zero or
    /// more, `divisor` is above zero, and the callers' quotients fit in 64 bits.
    private static func divide(
        _ value: Int64, times factor: Int64, by divisor: Int64
    ) -> (quotient: Int64, remainder: Int64) {
        divisor.dividingFullWidth(value.multipliedFullWidth(by: factor))
    }
}

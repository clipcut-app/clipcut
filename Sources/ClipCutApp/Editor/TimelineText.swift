import ClipCutCore

/// How the timeline writes times and lengths, and how far apart its ruler labels are.
enum TimelineText {
    /// A place in the finished video as minutes, seconds and hundredths: `00:12.40`.
    static func timecode(_ time: MediaTime) -> String {
        let hundredths = count(time, of: 10_000_000)
        return "\(two(hundredths / 6000)):\(two(hundredths / 100 % 60)).\(two(hundredths % 100))"
    }

    /// A length in a sentence: seconds with one decimal under a minute (`4.2 s`), minutes
    /// and seconds from a minute up (`1:05`).
    static func length(_ time: MediaTime) -> String {
        let tenths = count(time, of: 100_000_000)
        guard tenths < 600 else { return minutes(time) }
        return "\(tenths / 10).\(tenths % 10) s"
    }

    /// A length as the header writes it, to the nearest second: `0:31`, `12:05`.
    static func minutes(_ time: MediaTime) -> String {
        let seconds = count(time, of: 1_000_000_000)
        return "\(seconds / 60):\(two(seconds % 60))"
    }

    /// A ruler label: `00:05`, `12:30`.
    static func rulerLabel(_ time: MediaTime) -> String {
        let seconds = max(time.nanoseconds, 0) / 1_000_000_000
        return "\(two(seconds / 60)):\(two(seconds % 60))"
    }

    /// The gap between ruler labels: the smallest step that keeps them 80 pt apart. The
    /// steps past ten minutes are for recordings of several hours fitted to the window.
    /// The ruler's ticks use the same steps at a smaller `spacing`.
    static func rulerStep(pointsPerSecond: Double, spacing: Double = rulerLabelSpacing) -> MediaTime {
        let seconds: [Int64] = [1, 2, 5, 10, 30, 60, 300, 600, 1800, 3600, 7200, 21_600, 43_200]
        let step = seconds.first { Double($0) * pointsPerSecond >= spacing } ?? 86_400
        return MediaTime(nanoseconds: step * 1_000_000_000)
    }

    static let rulerLabelSpacing = 80.0

    /// How many `unit` nanoseconds are in `time`, to the nearest one. Never negative.
    private static func count(_ time: MediaTime, of unit: Int64) -> Int64 {
        let nanoseconds = max(time.nanoseconds, 0)
        return nanoseconds / unit + (nanoseconds % unit >= unit / 2 ? 1 : 0)
    }

    private static func two(_ value: Int64) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

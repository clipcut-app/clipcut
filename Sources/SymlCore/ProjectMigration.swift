import Foundation

/// Steps that turn a project of one format version into the next.
///
/// Each step changes values in the decoded project, so the file is never written again
/// to be read: a large project of an older version opens as quickly as a current one.
/// The project has not been validated yet. A step leaves values its version refused as they
/// are, so validation after the last step reports them in the usual way.
enum ProjectMigration {
    typealias Step = @Sendable (inout Project) -> Void

    /// Keyed by the older version.
    static let steps: [Int: Step] = [
        1: version1To2,
        2: version2To3,
        3: version3To4,
    ]

    /// Version 2 measures `style.cornerRadius` against the frame's shorter side instead of
    /// the recording's, and caps padding at 128 px and corner radius at 32 px at
    /// `Style.referenceSize`.
    ///
    /// Padding is `padding × S` on every side of a frame whose shorter side is `S`. When the
    /// frame has the recording's aspect ratio, the recording is fitted to the shorter axis,
    /// so its shorter side is `S × (1 - 2 × padding)`, using the padding before it is capped.
    /// Values larger than the new caps shrink to them.
    static let version1PaddingRange = 0.0...0.4
    static let version1CornerRadiusRange = 0.0...0.25

    @Sendable static func version1To2(_ project: inout Project) {
        let old = project.style
        guard version1PaddingRange.contains(old.padding), version1CornerRadiusRange.contains(old.cornerRadius)
        else { return }
        project.style.cornerRadius = min(
            old.cornerRadius * (1 - 2 * old.padding), Style.cornerRadiusRange.upperBound)
        project.style.padding = min(old.padding, Style.paddingRange.upperBound)
    }

    /// Version 3 adds `recording.pixelsPerPoint`. Version 2 ignored a key of that name, so
    /// whatever it held is not a measurement.
    @Sendable static func version2To3(_ project: inout Project) {
        project.recording.pixelsPerPoint = nil
    }

    /// Version 4 adds `timeline.splits` and `isAdded` on zooms. Neither is read from an older
    /// file (see `Decoder.reads(version:)`), so there is nothing to change.
    @Sendable static func version3To4(_ project: inout Project) {}
}

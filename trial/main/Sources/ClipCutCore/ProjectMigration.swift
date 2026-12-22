import Foundation

/// Steps that turn a project object of one format version into the next.
///
/// Each step only rewrites the values it knows. Anything malformed is left as it is,
/// so decoding and validation after the last step report it in the usual way.
enum ProjectMigration {
    /// Version 2 measures `style.cornerRadius` against the frame's shorter side instead of
    /// the recording's, and caps padding at 128 px and corner radius at 32 px at
    /// `Style.referenceSize`.
    ///
    /// Padding is `padding × S` on every side of a frame whose shorter side is `S`. When the
    /// frame has the recording's aspect ratio, the recording is fitted to the shorter axis,
    /// so its shorter side is `S × (1 - 2 × padding)`, using the padding before it is capped.
    /// Values larger than the new caps shrink to them.
    /// Values version 1 refused are left as they are, so validation still reports them.
    static let version1PaddingRange = 0.0...0.4
    static let version1CornerRadiusRange = 0.0...0.25

    @Sendable static func version1To2(_ object: [String: Any]) throws -> [String: Any] {
        struct Version1Style: Decodable {
            var padding: Double
            var cornerRadius: Double
        }
        guard var style = object["style"] as? [String: Any],
            JSONSerialization.isValidJSONObject(style),
            let styleData = try? JSONSerialization.data(withJSONObject: style),
            let old = try? JSONDecoder().decode(Version1Style.self, from: styleData),
            version1PaddingRange.contains(old.padding), version1CornerRadiusRange.contains(old.cornerRadius)
        else { return object }

        style["cornerRadius"] = min(old.cornerRadius * (1 - 2 * old.padding), Style.cornerRadiusRange.upperBound)
        style["padding"] = min(old.padding, Style.paddingRange.upperBound)
        var migrated = object
        migrated["style"] = style
        return migrated
    }
}

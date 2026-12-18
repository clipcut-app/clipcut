@testable import ClipCutCore

extension MediaTime {
    /// For constants in tests. Production code uses the failable `init?(seconds:)`.
    static func seconds(_ value: Double) -> MediaTime {
        guard let time = MediaTime(seconds: value) else { fatalError("\(value) seconds is out of range") }
        return time
    }
}

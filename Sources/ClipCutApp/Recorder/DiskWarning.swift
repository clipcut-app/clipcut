import Foundation

/// What the strip says while the disk a recording goes to is nearly full: how much is free
/// and, once the recording has run long enough to tell, about how long is left at the rate
/// it has grown so far.
struct DiskWarning: Equatable, Sendable {
    /// Below this many bytes free, the warning shows.
    static let threshold: Int64 = 2_000_000_000
    /// How often free space is checked while recording.
    static let interval: Duration = .seconds(10)
    /// A rate from less than this much recording says too little to estimate from.
    static let shortestSample: Duration = .seconds(10)

    let freeBytes: Int64
    /// Whole minutes left, rounded down; nil until there is a rate to go by.
    let minutesLeft: Int?

    /// Nil when `freeBytes` is not below the threshold.
    init?(freeBytes: Int64, writtenBytes: Int64, recordedFor: Duration) {
        guard freeBytes < Self.threshold else { return nil }
        self.freeBytes = freeBytes
        let seconds = Double(recordedFor.components.seconds) + Double(recordedFor.components.attoseconds) * 1e-18
        if recordedFor >= Self.shortestSample, writtenBytes > 0 {
            let bytesPerSecond = Double(writtenBytes) / seconds
            minutesLeft = Int(min(Double(Int.max / 2), Double(max(freeBytes, 0)) / bytesPerSecond / 60))
        } else {
            minutesLeft = nil
        }
    }

    var sentence: String {
        let free = "\(Self.size(freeBytes)) free."
        switch minutesLeft {
        case nil: return free
        case 0: return "\(free) Less than a minute left at this size."
        case let minutes?: return "\(free) About \(minutes) min left at this size."
        }
    }

    /// Decimal units, as Finder counts them, rounded down: one decimal in GB ("1.8 GB"),
    /// whole MB under 1 GB ("640 MB").
    static func size(_ bytes: Int64) -> String {
        let bytes = max(bytes, 0)
        guard bytes >= 1_000_000_000 else { return "\(bytes / 1_000_000) MB" }
        let tenths = bytes / 100_000_000
        return "\(tenths / 10).\(tenths % 10) GB"
    }
}

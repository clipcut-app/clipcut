import Synchronization

/// Turns how far an export is into a line for each tenth done, so a log stays short.
final class Tenths: Sendable {
    private let last = Mutex(0)
    private let report: @Sendable (String) -> Void

    init(report: @escaping @Sendable (String) -> Void) {
        self.report = report
    }

    /// `fraction` runs from 0 to 1.
    func reached(_ fraction: Double) {
        // A hair more, so that 0.3 as a sum of tenths still counts as three of them.
        let tenth = min(max(Int(fraction * 10 + 1e-9), 0), 10)
        let isNew = last.withLock { last in
            defer { last = max(last, tenth) }
            return tenth > last
        }
        if isNew { report("\(tenth * 10)%") }
    }
}

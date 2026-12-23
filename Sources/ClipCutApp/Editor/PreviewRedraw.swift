import ClipCutCore
import Foundation

/// When the preview composes a frame. A refresh with no new video frame and no change to
/// the picture draws nothing: a 60 FPS recording on a 120 Hz display draws 60 times a
/// second, and a still screen only when its next frame comes.
struct PreviewRedraw: Equatable, Sendable {
    /// The picture changed (an edit, a new size) since the frame on screen was drawn.
    private(set) var needsDraw = true
    /// Refreshes in a row with nothing new while nothing is playing or loading.
    private(set) var idle = 0
    /// Refreshes with nothing new before the display link pauses.
    static let idleLimit = 30

    /// Something the picture depends on changed: the frame on screen is out of date.
    mutating func invalidate() {
        needsDraw = true
        idle = 0
    }

    /// Something happened that may bring a new frame (play, a seek): count idle afresh,
    /// without drawing the frame on screen again.
    mutating func wake() { idle = 0 }

    /// Whether this refresh composes: only for a new video frame or a changed picture.
    func shouldDraw(isNew: Bool) -> Bool { isNew || needsDraw }

    /// The frame on screen is now up to date.
    mutating func drew() { needsDraw = false }

    /// Counts a refresh. Returns true once the display link can pause: nothing new for
    /// `idleLimit` refreshes while nothing plays or loads.
    mutating func refreshed(isNew: Bool, isBusy: Bool) -> Bool {
        idle = isNew || isBusy ? 0 : idle + 1
        return idle > Self.idleLimit
    }
}

/// How long drawing has failed for. The graphics can fail for a moment, as when memory runs
/// short, and one frame drawn is enough to go on.
struct DrawFailures: Sendable {
    /// The first and the last failure in a row. Drawing stops while the window is hidden or the
    /// Mac sleeps, so failures with more than a second between them are not in a row.
    private var row: (first: ContinuousClock.Instant, last: ContinuousClock.Instant)?

    mutating func drew() { row = nil }

    /// Returns true once every frame has failed for two seconds.
    mutating func failed(at now: ContinuousClock.Instant) -> Bool {
        let first = isRecent(at: now) ? row?.first ?? now : now
        row = (first, now)
        return now - first >= .seconds(2)
    }

    /// Whether the last frame failed, a moment ago.
    func isRecent(at now: ContinuousClock.Instant) -> Bool {
        row.map { now - $0.last <= .seconds(1) } ?? false
    }
}

/// How often a playing movie has stopped at one place without being at its end.
struct PlayStops: Sendable {
    private var place: MediaTime?
    private var count = 0

    /// Returns true when it stops at the same place for the fourth time in a row.
    mutating func stopped(at place: MediaTime) -> Bool {
        count = place == self.place ? count + 1 : 1
        self.place = place
        return count > 3
    }
}

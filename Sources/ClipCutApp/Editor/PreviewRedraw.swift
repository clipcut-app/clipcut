import ClipCutCore
import ClipCutRender
import Foundation

/// What moves over a frame of the recording: the zoom, and where the cursor is drawn.
struct PreviewMotion: Equatable, Sendable {
    let view: CameraView
    let cursor: CursorFrame?
}

/// A refresh of the display: when its picture is shown and how long it stays, in seconds.
struct PreviewRefresh: Equatable, Sendable {
    let time: Double
    let duration: Double
}

/// When the preview composes a frame. A recording has a new frame only when the screen
/// changed, and the pointer is not part of it, so the cursor and the zoom are followed
/// between its frames, at the rate of the saved video. A refresh in which nothing is new
/// and nothing moved draws nothing: a 60 FPS recording on a 120 Hz display draws 60 times
/// a second, and a still screen with the pointer at rest not at all.
struct PreviewRedraw: Equatable, Sendable {
    /// The picture changed (an edit, a new size) since the frame on screen was drawn.
    private(set) var needsDraw = true
    /// What the frame on screen was drawn with, and the time of its refresh.
    private(set) var drawn: PreviewMotion?
    private var drawnAt = -Double.infinity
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

    /// Whether this refresh composes: for a new video frame or a changed picture, and for
    /// a cursor or a zoom that moved. While playing at `framesPerSecond`, those are drawn
    /// that often and no more; paused, with nil, at once.
    func shouldDraw(isNew: Bool, motion: PreviewMotion, at refresh: PreviewRefresh, framesPerSecond: Int?) -> Bool {
        if isNew || needsDraw { return true }
        guard motion != drawn else { return false }
        guard let framesPerSecond else { return true }
        // Half a refresh early, so one that comes a moment too soon is not left out.
        return refresh.time - drawnAt >= 1 / Double(max(framesPerSecond, 1)) - refresh.duration / 2
    }

    /// The frame on screen is now up to date.
    mutating func drew(_ motion: PreviewMotion, at refresh: PreviewRefresh) {
        needsDraw = false
        drawn = motion
        drawnAt = refresh.time
    }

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

import Foundation

/// The steps from Record to the editor: countdown, recording strip, Stop or Discard.
///
/// A value type with no clock of its own. Each change returns the effects the controller
/// carries out: waits, capture calls, announcements. A wait comes back as an event tagged
/// with the step it was started in, and an event from an older step is ignored, so a
/// cancelled countdown can never tick into a new one. Capture results come back with the
/// id of the capture they belong to, so a late result from an earlier recording is ignored.
struct RecordingFlow: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        /// The leader frame showing: 3, 2 or 1.
        case countdown(Int)
        /// Splice red after 1, for one refresh of the display the countdown is on.
        case flash
        /// Capture asked to start, not yet running.
        case starting
        case recording
        /// The strip shows the Discard confirm row. Capture carries on.
        case confirmingDiscard
        /// Stop pressed and the last fragment is being written. `showsSaving` turns on when
        /// that takes longer than 400 ms.
        case stopping(showsSaving: Bool)
        case discarding
        /// Capture stopped by itself: the strip shows why for a few seconds, then goes.
        case stopNotice

        /// Capture runs, also while the Discard question is up.
        var isRecording: Bool { self == .recording || self == .confirmingDiscard }
    }

    enum Event: Equatable, Sendable {
        case countdownTick, flashEnded, confirmTimedOut, savingSlow, stopNoticeEnded
    }

    enum Effect: Equatable, Sendable {
        /// Deliver `event` back after `delay`, tagged with `step`.
        case wait(Duration, Event, step: Int)
        /// Capture calls carry the id of the capture they are for. Its results come back
        /// with the same id, so a late result from an earlier recording is ignored.
        case startCapture(Int), stopCapture(Int), discardCapture(Int)
        /// Fold the toolbar into the strip, once capture runs.
        case fold
        /// Turn the strip back into the toolbar, after a discard or a recording that saved nothing.
        case unfold
        /// Show the start-failed sentence under the toolbar and announce it.
        case startFailed
        /// `wasCutShort` when the last seconds are missing, which the editor then says.
        case openEditor(wasCutShort: Bool)
        /// Show why capture stopped on the strip, without the word RECORDING, and announce it.
        /// `length` is how much was saved.
        case showStopNotice(StopNotice.Reason, length: Duration)
        /// Open the editor on the saved recording while the strip still shows why it stopped.
        case openEditorBehindStrip
        /// The strip fades out after its notice, the editor already open.
        case hideStrip
        /// For VoiceOver.
        case announce(String)
    }

    static let confirmTimeout = Duration.seconds(6)
    static let savingDelay = Duration.milliseconds(400)

    private(set) var phase = Phase.idle
    /// Bumped on every change of phase, so waits from an earlier phase are ignored.
    private(set) var step = 0
    /// The capture running or starting now, from `.startCapture` until it ends.
    private(set) var capture: Int?
    private var lastCapture = 0
    /// Whether that capture has started, so the strip is showing.
    private var captureRuns = false
    /// Set at Record: Reduce Motion replaces the splice flash with a plain cut.
    private var reduceMotion = false
    /// Set at Record: one refresh of the countdown's display, which the flash lasts.
    private var refresh = Duration.zero

    var isRecording: Bool { phase.isRecording }

    // MARK: Presses

    /// Record, or ⇧⌘2 while nothing is running. `countdown` is nil when the countdown is off.
    /// `refresh` is one refresh of the display the countdown shows on, such as 1/120 s on a
    /// 120 Hz display: the flash lasts that long. The controller waits for the display to
    /// show the flash frame rather than for a timer.
    mutating func record(countdown: Int?, reduceMotion: Bool, refresh: Duration) -> [Effect] {
        guard phase == .idle else { return [] }
        self.reduceMotion = reduceMotion
        self.refresh = refresh
        // The toolbar stays where it is, its parts inert, until capture runs and it folds.
        guard let countdown, countdown > 0 else { return [startCapture()] }
        move(to: .countdown(countdown))
        return [.announce("\(countdown)"), .wait(.seconds(1), .countdownTick, step: step)]
    }

    /// Stop, or ⇧⌘2 while recording.
    mutating func stop() -> [Effect] {
        guard isRecording else { return [] }
        guard let capture else { return [] }
        move(to: .stopping(showsSaving: false))
        return [.stopCapture(capture), .wait(Self.savingDelay, .savingSlow, step: step)]
    }

    /// ⇧⌘2 from anywhere: starts when nothing runs, stops while recording.
    mutating func toggle(countdown: Int?, reduceMotion: Bool, refresh: Duration) -> [Effect] {
        switch phase {
        case .idle: record(countdown: countdown, reduceMotion: reduceMotion, refresh: refresh)
        case .recording, .confirmingDiscard: stop()
        default: []
        }
    }

    /// Discard on the strip, or ⌘.: asks first, without pausing capture.
    mutating func askToDiscard() -> [Effect] {
        guard phase == .recording else { return [] }
        move(to: .confirmingDiscard)
        return [.wait(Self.confirmTimeout, .confirmTimedOut, step: step)]
    }

    mutating func keep() -> [Effect] {
        guard phase == .confirmingDiscard else { return [] }
        move(to: .recording)
        return []
    }

    mutating func confirmDiscard() -> [Effect] {
        guard phase == .confirmingDiscard, let capture else { return [] }
        move(to: .discarding)
        return [.discardCapture(capture)]
    }

    /// Esc: during the countdown, back to the toolbar with the same mode and area. While
    /// capture is starting, it is thrown away, so a start that hangs always has a way out.
    mutating func escape() -> [Effect] {
        switch phase {
        case .countdown, .flash:
            move(to: .idle)
            return []
        case .starting:
            guard let capture else { return [] }
            move(to: .discarding)
            return [.discardCapture(capture)]
        case .confirmingDiscard:
            return keep()
        default:
            return []
        }
    }

    // MARK: Events

    mutating func handle(_ event: Event, step eventStep: Int) -> [Effect] {
        guard eventStep == step else { return [] }
        switch (event, phase) {
        case (.countdownTick, .countdown(let shown)) where shown > 1:
            move(to: .countdown(shown - 1))
            return [.announce("\(shown - 1)"), .wait(.seconds(1), .countdownTick, step: step)]
        case (.countdownTick, .countdown):
            // Reduce Motion replaces the splice flash with a plain cut.
            if reduceMotion { return [startCapture()] }
            move(to: .flash)
            return [.wait(refresh, .flashEnded, step: step)]
        case (.flashEnded, .flash):
            return [startCapture()]
        case (.confirmTimedOut, .confirmingDiscard):
            move(to: .recording)
            return []
        case (.savingSlow, .stopping(showsSaving: false)):
            move(to: .stopping(showsSaving: true))
            return [.announce(Self.saving)]
        case (.stopNoticeEnded, .stopNotice):
            return endStopNotice()
        default:
            return []
        }
    }

    // MARK: Capture

    mutating func captureStarted(_ id: Int) -> [Effect] {
        guard id == capture, phase == .starting else { return [] }
        captureRuns = true
        move(to: .recording)
        return [.fold, .announce("Recording")]
    }

    /// Capture `id` ended: it could not start, a stop or discard finished, or it stopped by
    /// itself. `saved` is whether a recording was written. The phase decides what follows:
    /// the editor for a saved recording, the toolbar otherwise.
    mutating func captureEnded(_ id: Int, saved: Bool, wasCutShort: Bool = false) -> [Effect] {
        guard id == capture else { return [] }
        let ended = phase
        let ran = captureRuns
        capture = nil
        captureRuns = false
        move(to: .idle)
        switch ended {
        case .starting:
            return [.startFailed]
        case .recording, .confirmingDiscard, .stopping:
            return saved ? [.openEditor(wasCutShort: wasCutShort)] : [.unfold]
        case .discarding, .idle, .countdown, .flash, .stopNotice:
            // A discard while capture was still starting never showed the strip.
            return ran ? [.unfold] : []
        }
    }

    /// Capture `id` stopped by itself while recording: its source went away or failed,
    /// writing failed, or it reached the longest a project allows. The strip says why, and
    /// the editor opens on what was saved. Without anything to open it ends as a stop does.
    mutating func captureStopped(_ id: Int, _ ending: CaptureEnding) -> [Effect] {
        // A stop or discard already under way ends as those do.
        guard id == capture, isRecording else { return stopFinished(id, ending) }
        capture = nil
        captureRuns = false
        switch ending {
        case .nothingFilmed:
            move(to: .idle)
            return [.unfold, .startFailed]
        case .saved(let reason, let length):
            move(to: .stopNotice)
            return [
                .showStopNotice(reason, length: length), .openEditorBehindStrip,
                .wait(StopNotice.lasts, .stopNoticeEnded, step: step),
            ]
        case .unsaved:
            // The controller says so under the toolbar, with a button that leads to the movie.
            move(to: .idle)
            return [.unfold]
        }
    }

    /// Capture `id` ended after Stop. A saved recording opens in the editor. Otherwise the
    /// strip opens back into the toolbar, which says what went wrong under it: a movie that
    /// could not be finished is the controller's to name; nothing filmed is a failed start.
    mutating func stopFinished(_ id: Int, _ ending: CaptureEnding) -> [Effect] {
        guard id == capture, case .stopping = phase, ending == .nothingFilmed else {
            return captureEnded(id, saved: ending.isSaved, wasCutShort: ending.isCutShort)
        }
        return captureEnded(id, saved: false) + [.startFailed]
    }

    /// ⇧⌘2 while the strip says why capture stopped: the notice ends at once, so a new
    /// recording can start.
    mutating func endStopNotice() -> [Effect] {
        guard phase == .stopNotice else { return [] }
        move(to: .idle)
        return [.hideStrip]
    }

    /// Shown in place of the time while a slow stop writes the last fragment.
    static let saving = "Saving…"
    /// The sentence under the toolbar when capture cannot start.
    static let startFailedSentence = "Could not start filming. Try again, or restart ClipCut if it keeps happening."

    private mutating func startCapture() -> Effect {
        lastCapture += 1
        capture = lastCapture
        move(to: .starting)
        return .startCapture(lastCapture)
    }

    private mutating func move(to phase: Phase) {
        self.phase = phase
        step += 1
    }
}

/// Times as the strip and its messages write them.
enum Timecode {
    /// The strip: hh:mm:ss, hours always shown.
    static func strip(_ elapsed: Duration) -> String {
        let (h, m, s) = parts(elapsed)
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    /// Messages: m:ss under an hour, h:mm:ss from an hour on.
    static func message(_ elapsed: Duration) -> String {
        let (h, m, s) = parts(elapsed)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// VoiceOver on the strip's focus: "Recording, 4 minutes 12 seconds". Units that are
    /// zero are left out ("Recording, 4 minutes"), except at the very start.
    static func spoken(_ elapsed: Duration) -> String {
        let (h, m, s) = parts(elapsed)
        let unit = { (count: Int, name: String) in "\(count) \(name)\(count == 1 ? "" : "s")" }
        var words: [String] = []
        if h > 0 { words.append(unit(h, "hour")) }
        if m > 0 { words.append(unit(m, "minute")) }
        if s > 0 || words.isEmpty { words.append(unit(s, "second")) }
        return "Recording, " + words.joined(separator: " ")
    }

    /// The Discard confirm row's question.
    static func discardQuestion(_ elapsed: Duration) -> String {
        "Discard this recording? \(message(elapsed)) will be lost."
    }

    private static func parts(_ elapsed: Duration) -> (Int, Int, Int) {
        let total = max(0, Int(elapsed.components.seconds))
        return (total / 3600, total / 60 % 60, total % 60)
    }
}

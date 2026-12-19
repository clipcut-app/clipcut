import Foundation

/// The steps from Record to the editor: countdown, recording strip, Stop or Discard.
///
/// A value type with no clock of its own. Each change returns the effects the controller
/// carries out: waits, capture calls, announcements. A wait comes back as an event tagged
/// with the step it was started in, and an event from an older step is ignored, so a
/// cancelled countdown can never tick into a new one.
struct RecordingFlow: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        /// The leader frame showing: 3, 2 or 1.
        case countdown(Int)
        /// One display refresh of splice red after 1.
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
    }

    enum Event: Equatable, Sendable {
        case countdownTick, flashEnded, confirmTimedOut, savingSlow
    }

    enum Effect: Equatable, Sendable {
        /// Deliver `event` back after `delay`, tagged with `step`.
        case wait(Duration, Event, step: Int)
        case startCapture, stopCapture, discardCapture
        /// Hide the toolbar for the countdown, or bring it back after one.
        case showToolbar(Bool)
        case openEditor
        /// For VoiceOver.
        case announce(String)
    }

    static let confirmTimeout = Duration.seconds(6)
    static let savingDelay = Duration.milliseconds(400)
    /// One refresh at 60 Hz; the controller may use the display's own refresh instead.
    static let flashLength = Duration.milliseconds(16)

    private(set) var phase = Phase.idle
    /// Bumped on every change of phase, so waits from an earlier phase are ignored.
    private(set) var step = 0
    /// Set at Record: Reduce Motion replaces the splice flash with a plain cut.
    private var reduceMotion = false

    var isRecording: Bool {
        switch phase {
        case .recording, .confirmingDiscard: true
        default: false
        }
    }

    // MARK: Presses

    /// Record, or ⇧⌘2 while nothing is running. `countdown` is nil when the countdown is off.
    mutating func record(countdown: Int?, reduceMotion: Bool) -> [Effect] {
        guard phase == .idle else { return [] }
        self.reduceMotion = reduceMotion
        guard let countdown, countdown > 0 else {
            move(to: .starting)
            return [.showToolbar(false), .startCapture]
        }
        move(to: .countdown(countdown))
        return [.showToolbar(false), .announce("\(countdown)"), .wait(.seconds(1), .countdownTick, step: step)]
    }

    /// Stop, or ⇧⌘2 while recording.
    mutating func stop() -> [Effect] {
        guard isRecording else { return [] }
        move(to: .stopping(showsSaving: false))
        return [.stopCapture, .wait(Self.savingDelay, .savingSlow, step: step)]
    }

    /// ⇧⌘2 from anywhere: starts when nothing runs, stops while recording.
    mutating func toggle(countdown: Int?, reduceMotion: Bool) -> [Effect] {
        switch phase {
        case .idle: record(countdown: countdown, reduceMotion: reduceMotion)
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
        guard phase == .confirmingDiscard else { return [] }
        move(to: .discarding)
        return [.discardCapture]
    }

    /// Esc: during the countdown, back to the toolbar with the same mode and area.
    mutating func escape() -> [Effect] {
        switch phase {
        case .countdown, .flash:
            move(to: .idle)
            return [.showToolbar(true)]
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
            if reduceMotion {
                move(to: .starting)
                return [.startCapture]
            }
            move(to: .flash)
            return [.wait(Self.flashLength, .flashEnded, step: step)]
        case (.flashEnded, .flash):
            move(to: .starting)
            return [.startCapture]
        case (.confirmTimedOut, .confirmingDiscard):
            move(to: .recording)
            return []
        case (.savingSlow, .stopping(showsSaving: false)):
            move(to: .stopping(showsSaving: true))
            return []
        default:
            return []
        }
    }

    // MARK: Capture

    mutating func captureStarted() -> [Effect] {
        guard phase == .starting else { return [] }
        move(to: .recording)
        return [.announce("Recording")]
    }

    /// Capture could not start, or a stop or discard finished: back to the toolbar.
    mutating func captureEnded(openEditor: Bool) -> [Effect] {
        guard phase != .idle else { return [] }
        move(to: .idle)
        return openEditor ? [.openEditor] : [.showToolbar(true)]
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

    /// VoiceOver on the strip's focus: "Recording, 4 minutes 12 seconds".
    static func spoken(_ elapsed: Duration) -> String {
        let (h, m, s) = parts(elapsed)
        let unit = { (count: Int, name: String) in "\(count) \(name)\(count == 1 ? "" : "s")" }
        var words: [String] = []
        if h > 0 { words.append(unit(h, "hour")) }
        if h > 0 || m > 0 { words.append(unit(m, "minute")) }
        words.append(unit(s, "second"))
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

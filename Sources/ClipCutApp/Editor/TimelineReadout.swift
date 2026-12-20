import ClipCutCore

/// The one line in the timeline's bar that names what is selected and what to do with it.
enum TimelineReadout: Equatable, Sendable {
    /// Nothing is selected.
    case hint
    /// The recording is too short to trim or cut.
    case tooShort
    /// A span is marked: its length, and where it starts and ends in the finished video.
    case marked(length: MediaTime, from: MediaTime, to: MediaTime)
    /// A splice is selected: what was cut there.
    case splice(removed: MediaTime)
    /// A trim handle is being dragged: how much film is outside it.
    case trimmed(TimelineRules.End, length: MediaTime)
    /// For a few seconds after a cut: what was cut and how long the finished video is now.
    case cutDone(length: MediaTime, left: MediaTime)

    var text: String {
        switch self {
        case .hint: "Drag on the film to mark a span. Drag the ends to trim."
        case .tooShort: "Too short to trim or cut."
        case .marked(let length, let from, let to):
            "\(TimelineText.length(length)) marked, \(TimelineText.timecode(from)) to \(TimelineText.timecode(to))"
        case .splice(let removed): "\(TimelineText.length(removed)) cut here"
        case .trimmed(.start, let length): "\(TimelineText.length(length)) trimmed from the start"
        case .trimmed(.end, let length): "\(TimelineText.length(length)) trimmed from the end"
        case .cutDone(let length, let left): "Cut \(TimelineText.length(length)). \(TimelineText.minutes(left)) left."
        }
    }

    /// The hint is drawn quieter than a line about something selected.
    var isHint: Bool { self == .hint || self == .tooShort }

    /// The status line under the preview while a marked span can't be cut.
    static let tooLittleLeft = "At least 0.5 s has to stay."
}

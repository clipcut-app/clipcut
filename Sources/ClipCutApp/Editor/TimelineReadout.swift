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
    /// A piece is selected: its length, and where it starts and ends in the finished video.
    case piece(length: MediaTime, from: MediaTime, to: MediaTime)
    /// A split is selected.
    case split
    /// A zoom is selected: where it starts and ends in the finished video.
    case zoom(from: MediaTime, to: MediaTime)
    /// A trim handle is being dragged: how much film is outside it.
    case trimmed(TimelineRules.End, length: MediaTime)
    /// For a few seconds after a cut: what was cut and how long the finished video is now.
    case cutDone(length: MediaTime, left: MediaTime)
    /// For a few seconds after a cut at the playhead: where it is in the finished video.
    case splitDone(at: MediaTime)
    /// For a few seconds after a zoom is removed: how many still show.
    case zoomRemoved(left: Int)

    var text: String {
        switch self {
        case .hint: "Press C to cut at the playhead, or drag across the film to mark a span."
        case .tooShort: "Too short to trim or cut."
        case .marked(let length, let from, let to):
            "\(TimelineText.length(length)) marked, \(TimelineText.timecode(from)) to \(TimelineText.timecode(to))"
        case .splice(let removed): "\(TimelineText.length(removed)) cut here"
        case .piece(let length, let from, let to):
            "\(TimelineText.length(length)) selected, \(TimelineText.timecode(from)) to \(TimelineText.timecode(to))"
        case .split: "Cut here, nothing removed"
        case .splitDone(let place): "Cut at \(TimelineText.timecode(place)). Nothing removed."
        case .zoom(let from, let to): "Zoom, \(TimelineText.timecode(from)) to \(TimelineText.timecode(to))"
        case .trimmed(.start, let length): "\(TimelineText.length(length)) trimmed from the start"
        case .trimmed(.end, let length): "\(TimelineText.length(length)) trimmed from the end"
        case .cutDone(let length, let left): "Cut \(TimelineText.length(length)). \(TimelineText.minutes(left)) left."
        case .zoomRemoved(let left): "Zoom removed. \(left == 0 ? "None" : "\(left)") left."
        }
    }

    /// The hint is drawn quieter than a line about something selected.
    var isHint: Bool { self == .hint || self == .tooShort }
}

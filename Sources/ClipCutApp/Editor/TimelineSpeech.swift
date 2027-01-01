import ClipCutCore

/// What VoiceOver is told when something on the timeline is marked or changed. Each is
/// said once.
enum TimelineSpeech: Equatable, Sendable {
    /// A span is marked: its length, and where it starts and ends in the finished video.
    case marked(length: MediaTime, from: MediaTime, to: MediaTime, canCut: Bool)
    case cut(length: MediaTime, left: MediaTime)
    /// The film is cut at a place in the finished video, and the piece of that length, if any,
    /// is selected.
    case split(at: MediaTime, selected: MediaTime?, canDelete: Bool)
    case joined(at: MediaTime)
    case putBack(length: MediaTime)
    /// A trim is finished: how much film is outside that handle now.
    case trimmed(TimelineRules.End, length: MediaTime)
    /// A zoom is removed: how many still show.
    case zoomRemoved(left: Int)

    @MainActor var text: String {
        switch self {
        case .marked(let length, let from, let to, let canCut):
            // Under a minute the two places are plain numbers: "from 12.4 to 16.6".
            let places =
                to < .milliseconds(59_950)
                ? "from \(Self.number(from)) to \(Self.number(to))"
                : "from \(PreviewPlayback.spoken(from)) to \(PreviewPlayback.spoken(to))"
            return "Marked \(PreviewPlayback.spoken(length)), \(places)." + (canCut ? " Press C to cut." : "")
        case .cut(let length, let left):
            return "Cut \(PreviewPlayback.spoken(length)). \(PreviewPlayback.spoken(left)) left."
        case .split(let place, let selected, let canDelete):
            let done = "Cut at \(PreviewPlayback.spoken(place)). Nothing removed."
            guard let selected else { return done }
            let piece = " \(PreviewPlayback.spoken(selected)) selected."
            return done + piece + (canDelete ? " Press Delete to remove it." : "")
        case .joined(let place):
            return "Joined at \(PreviewPlayback.spoken(place))."
        case .putBack(let length):
            return "Put back \(PreviewPlayback.spoken(length))."
        case .trimmed(let end, let length):
            let side = end == .start ? "start" : "end"
            guard length >= .milliseconds(50) else { return "Nothing is trimmed from the \(side)." }
            return "Trimmed \(PreviewPlayback.spoken(length)) from the \(side)."
        case .zoomRemoved(let left):
            return TimelineReadout.zoomRemoved(left: left).text
        }
    }

    /// Seconds to one decimal, dropping `.0`: `12.4`, `16`.
    private static func number(_ time: MediaTime) -> String {
        let tenths = Int((max(time.seconds, 0) * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }
}

extension TimelineModel {
    /// VoiceOver's value for the playhead: `12.4 seconds of 31 seconds`.
    var spokenPlayhead: String {
        let playhead = editor.playback?.playhead ?? .zero
        return "\(PreviewPlayback.spoken(playhead)) of \(PreviewPlayback.spoken(film.finished))"
    }

    /// VoiceOver's value for a trim handle: `1.8 seconds removed`.
    func spokenTrim(_ end: TimelineRules.End) -> String {
        let film = film
        return "\(PreviewPlayback.spoken(end == .start ? film.trimmedFromStart : film.trimmedFromEnd)) removed"
    }

    /// VoiceOver's name for a splice, which is a button.
    func spokenSplice(_ splice: TimelineFilm.Splice) -> String {
        let place = PreviewPlayback.spoken(film.outputTime(at: splice.position))
        let removed = PreviewPlayback.spoken(splice.removed.duration)
        return "Splice at \(place), \(removed) removed. Press Delete to put it back."
    }

    /// ← and → on a focused handle: one frame, or one second with Shift.
    func pressArrow(on end: TimelineRules.End, forward: Bool, wholeSecond: Bool, isRepeat: Bool = false) {
        let frames = wholeSecond ? editor.playback?.plan.framesPerSecond ?? 0 : 1
        nudgeTrim(end, frames: forward ? frames : -frames, isRepeat: isRepeat)
    }

    /// VoiceOver's name for a zoom, which is a button.
    func spokenZoom(_ zoom: FilmZoom) -> String {
        let place = PreviewPlayback.spoken(film.outputTime(at: zoom.span.start))
        return "Zoom at \(place), \(PreviewPlayback.spoken(zoom.span.duration)) long. Press Delete to remove it."
    }

    /// ⌫ on a focused zoom removes it, chosen or not.
    func remove(zoom id: String) {
        if selection != .zoom(id) { selectZoom(id) }
        if selection == .zoom(id) { removeZoom() }
    }

    /// ⌫ on a focused splice puts it back, chosen or not.
    func putBack(splice id: String) {
        if selection != .splice(id) { selectSplice(id) }
        if selection == .splice(id) { putBack() }
    }

    /// VoiceOver's step for the playhead, which it reads as a slider.
    func stepPlayhead(seconds: Int) {
        guard editor.canPlay else { return }
        editor.playback?.step(seconds: seconds)
        revealPlayhead()
    }
}

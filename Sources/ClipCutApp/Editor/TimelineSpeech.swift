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
    /// A zoom is added, or one is moved or resized: where it starts and ends in the finished
    /// video.
    case zoomAdded(from: MediaTime, to: MediaTime)
    case zoomChanged(from: MediaTime, to: MediaTime)
    /// A zoom's level was changed on the lane.
    case zoomLevel(Double)
    /// A zoom is removed: how many still show.
    case zoomRemoved(left: Int)

    @MainActor var text: String {
        switch self {
        case .marked(let length, let from, let to, let canCut):
            return "Marked \(PreviewPlayback.spoken(length)), from \(Self.places(from: from, to: to))."
                + (canCut ? " Press C to cut." : "")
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
        case .zoomAdded(let from, let to): return "Zoom added, \(Self.span(from: from, to: to))."
        case .zoomChanged(let from, let to): return "Zoom, \(Self.span(from: from, to: to))."
        case .zoomLevel(let level): return InspectorSlider.level.spoken(level)
        case .zoomRemoved(let left):
            return TimelineReadout.zoomRemoved(left: left).text
        }
    }

    /// Two places in the finished video. Under a minute they are plain numbers: `12.4 to 16.6`.
    @MainActor static func places(from: MediaTime, to: MediaTime) -> String {
        to < .milliseconds(59_950)
            ? "\(number(from)) to \(number(to))" : "\(PreviewPlayback.spoken(from)) to \(PreviewPlayback.spoken(to))"
    }

    /// The same where no length says the unit: `12.4 to 16.6 seconds`.
    @MainActor static func span(from: MediaTime, to: MediaTime) -> String {
        to < .milliseconds(59_950) ? "\(number(from)) to \(PreviewPlayback.spoken(to))" : places(from: from, to: to)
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
        let length = PreviewPlayback.spoken(zoom.span.duration)
        let level = InspectorSlider.level.spoken(zoom.scale)
        return "Zoom at \(place), \(length) long, \(level). Press Delete to remove it."
    }

    /// ⌫ on a focused zoom removes it, chosen or not.
    func remove(zoom id: String) {
        if selection != .zoom(id) { selectZoom(id) }
        if selection == .zoom(id) { removeZoom() }
    }

    /// VoiceOver's step for the playhead, which it reads as a slider.
    func stepPlayhead(seconds: Int) {
        guard editor.canPlay else { return }
        editor.playback?.step(seconds: seconds)
        revealPlayhead()
    }
}

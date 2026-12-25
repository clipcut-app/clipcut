import ClipCutCore
import ClipCutExport
import Foundation
import Observation

/// Where the preview is in the finished video, and whether it is playing.
///
/// Times are in the finished video: trimmed ends and cut spans are already gone, so
/// playing straight through skips them with no pause at a splice. The playhead always sits
/// on a frame of the saved video, from the first frame's time to the last frame's.
@MainActor @Observable
final class PreviewPlayback {
    /// What saving would write: size, rate and the frames' times.
    private(set) var plan: ExportPlan
    private(set) var playhead: MediaTime = .zero
    private(set) var isPlaying = false
    /// Whether the plan uses the recording's own frame rate. Until the movie has been read
    /// it uses the highest rate allowed, and the readout leaves the rate out.
    private(set) var isRateKnown: Bool

    /// When playing: the clock reading and playhead at the moment play started.
    @ObservationIgnored private var anchor: (clock: Double, playhead: MediaTime)?

    init(plan: ExportPlan, isRateKnown: Bool = true) {
        self.plan = plan
        self.isRateKnown = isRateKnown
    }

    /// Takes a new plan after an edit, or once the recording's rate is known. The playhead
    /// keeps its place in the finished video, on the new plan's frame at or before it. If
    /// the video now ends before it, it moves to the last frame and playing stops.
    func update(_ plan: ExportPlan, isRateKnown: Bool = true) {
        self.isRateKnown = isRateKnown
        guard plan != self.plan else { return }
        self.plan = plan
        let wasPastTheEnd = playhead > lastFrameTime
        playhead = Self.frameTime(atOrBefore: playhead, in: plan)
        if wasPastTheEnd { pause() }
    }

    /// The time of the last frame. The playhead stops here at the end.
    var lastFrameTime: MediaTime { plan.time(ofFrame: plan.frameCount - 1) }

    /// The moment of the recording the playhead shows.
    var sourceTime: MediaTime {
        plan.sourceTime(ofFrame: frameIndex) ?? .zero
    }

    /// The saved frame under the playhead.
    var frameIndex: Int { Self.frameIndex(at: playhead, in: plan) }

    /// What the picture shows in place of the playhead: an end of the video, or the frame
    /// at a time in it.
    enum HeldEnd: Equatable, Sendable {
        case firstFrame
        case lastFrame
        case frame(MediaTime)
    }

    /// Set while a trim handle or an edge of the mark is held: the picture shows the frame
    /// under that edge, and the playhead keeps its place for when it is let go.
    private(set) var held: HeldEnd?

    /// The time of the frame the paused picture shows.
    var pictureTime: MediaTime {
        switch held {
        case nil: playhead
        case .firstFrame: .zero
        case .lastFrame: lastFrameTime
        case .frame(let time): Self.frameTime(atOrBefore: min(max(time, .zero), lastFrameTime), in: plan)
        }
    }

    /// The time in the finished video to draw the cursor and the zoom at. While playing that
    /// is where the movie is, given as `time`: between two frames of the recording they go
    /// on moving. Otherwise, and with nil for a movie that hasn't started, it is the
    /// playhead or the held edge, as in the saved video's frame there.
    func drawingTime(movieAt time: MediaTime?) -> MediaTime {
        guard isPlaying, let time else { return pictureTime }
        return min(max(time, playhead), lastFrameTime)
    }

    /// Shows the frame under a held handle or mark edge, or the playhead again with nil.
    func hold(_ end: HeldEnd?) {
        held = end
    }

    /// Plays from the playhead, or from the start when it is on the last frame. Pauses
    /// when playing. `clock` is the current time in seconds on the clock passed to `tick`.
    func togglePlay(clock: Double) {
        if isPlaying {
            pause()
            return
        }
        if playhead >= lastFrameTime { playhead = .zero }
        guard plan.frameCount > 1 else { return }
        held = nil
        isPlaying = true
        anchor = (clock, playhead)
    }

    func pause() {
        isPlaying = false
        anchor = nil
    }

    /// Moves a playing playhead to `clock`, and stops on the last frame at the end.
    func tick(clock: Double) {
        guard isPlaying, let anchor else { return }
        // Never more than the whole video, so the sum below can't overflow.
        let elapsed = min(MediaTime(seconds: max(clock - anchor.clock, 0)) ?? plan.duration, plan.duration)
        let time = anchor.playhead + elapsed
        if time >= lastFrameTime {
            playhead = lastFrameTime
            pause()
        } else {
            playhead = Self.frameTime(atOrBefore: time, in: plan)
        }
    }

    /// Moves a playing playhead to where the movie player is, and stops on the last frame
    /// at the end. Used instead of `tick` when a player keeps the time.
    func follow(_ time: MediaTime) {
        guard isPlaying else { return }
        if time >= lastFrameTime {
            playhead = lastFrameTime
            pause()
        } else {
            playhead = Self.frameTime(atOrBefore: max(time, playhead), in: plan)
        }
    }

    /// Moves the playhead to the frame at or before `time`, kept inside the video. Pauses.
    func seek(to time: MediaTime) {
        pause()
        playhead = Self.frameTime(atOrBefore: max(time, .zero), in: plan)
    }

    /// Moves to the frame nearest `time`: for a place that was a frame of another plan and
    /// may now sit a few nanoseconds either side of one. Pauses.
    func seek(nearest time: MediaTime) {
        seek(to: time + MediaTime(nanoseconds: 500_000_000 / Int64(max(plan.framesPerSecond, 1))))
    }

    /// Moves to the first frame at or after `time`: the frame that plays from there. Pauses.
    func seek(atOrAfter time: MediaTime) {
        seek(to: time)
        // A frame's time is rounded down to a nanosecond, so one short is the same frame.
        if time - playhead > MediaTime(nanoseconds: 1) { step(frames: 1) }
    }

    /// Moves `count` frames forward, or back for a negative count. Pauses.
    func step(frames count: Int) {
        pause()
        let index = min(max(frameIndex + count, 0), plan.frameCount - 1)
        playhead = plan.time(ofFrame: index)
    }

    /// Moves `count` seconds forward or back. Pauses.
    func step(seconds count: Int) {
        step(frames: count * plan.framesPerSecond)
    }

    func toStart() { seek(to: .zero) }
    func toEnd() { seek(to: lastFrameTime) }

    /// What will be saved, under the frame: `1920 × 1080 · 60 FPS`. Just the size until
    /// the recording's rate is known.
    var readout: String {
        let size = "\(plan.width) × \(plan.height)"
        return isRateKnown ? "\(size) · \(plan.framesPerSecond) FPS" : size
    }

    /// VoiceOver's value for the preview, read after its label "Preview":
    /// `paused at 12.4 seconds of 31 seconds`.
    var accessibilityValue: String {
        let state = isPlaying ? "playing" : "paused"
        return "\(state) at \(Self.spoken(playhead)) of \(Self.spoken(plan.duration))"
    }

    /// Seconds with one decimal under a minute, dropping `.0`; minutes and whole seconds
    /// from a minute up.
    static func spoken(_ time: MediaTime) -> String {
        let tenths = Int((max(time.seconds, 0) * 10).rounded())
        guard tenths < 600 else { return EditorModel.spokenLength(time) }
        let text = tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
        return "\(text) \(tenths == 10 ? "second" : "seconds")"
    }

    /// The last frame shown at or before `time`: the largest index whose time is not
    /// after it. Frame times are rounded down to the nanosecond, so this rounds the same way.
    private static func frameIndex(at time: MediaTime, in plan: ExportPlan) -> Int {
        let nanoseconds = min(max(time.nanoseconds, 0), plan.duration.nanoseconds)
        let index = ((nanoseconds + 1) * Int64(plan.framesPerSecond) - 1) / 1_000_000_000
        return Int(min(index, Int64(max(plan.frameCount - 1, 0))))
    }

    private static func frameTime(atOrBefore time: MediaTime, in plan: ExportPlan) -> MediaTime {
        plan.time(ofFrame: frameIndex(at: time, in: plan))
    }
}

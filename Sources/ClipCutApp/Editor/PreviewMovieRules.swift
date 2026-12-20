import ClipCutCore
import Foundation

/// One kept span of the recording, placed in the preview's joined video.
struct PlacedSpan: Equatable, Sendable {
    /// The part of the movie's track to play.
    let source: TimeRange
    /// Where it starts in the finished video.
    let at: MediaTime
}

/// The parts of opening and joining the preview movie that need no AVFoundation.
enum PreviewMovieRules {
    /// Lays the kept spans end to end as the finished video does. A span the movie's track
    /// does not fully cover keeps its whole length: the part with no frames is left empty,
    /// so every later frame stays at the time the plan gives it.
    static func place(_ kept: [TimeRange], track: TimeRange) -> [PlacedSpan] {
        var placed: [PlacedSpan] = []
        var start = MediaTime.zero
        for span in kept {
            let source = TimeRange(start: max(span.start, track.start), end: min(span.end, track.end))
            if source.start < source.end {
                placed.append(PlacedSpan(source: source, at: start + (source.start - span.start)))
            }
            start += span.duration
        }
        return placed
    }

    /// Whether a movie's frames have a size the renderer takes: at least a pixel, and no
    /// side over the project's limit.
    static func isReadable(size: CGSize) -> Bool {
        let sides = 1.0...Double(ProjectLimits.maxPixelDimension)
        return sides.contains(Double(size.width)) && sides.contains(Double(size.height))
    }

    /// The events a plan needs: all of them while a zoom that follows the pointer is on,
    /// otherwise none, as Save MP4 decides. A plan without events builds no pointer track,
    /// so an edit stays cheap however long the recording.
    static func pointerEvents(_ events: [InputEvent], for project: Project) -> [InputEvent] {
        guard project.zoom.isEnabled, project.zoom.regions.contains(where: { $0.focus == nil }) else { return [] }
        return events
    }
}

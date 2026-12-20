import ClipCutCore
import ClipCutDesign
import SwiftUI

/// The ruler, the film, and what sits on the film: the trimmed ends, splices, the mark,
/// the trim handles and the playhead. Everything is placed from the top of the strip.
struct TimelineStrip: View {
    let model: EditorModel
    let timeline: TimelineModel

    var body: some View {
        GeometryReader { geometry in
            let film = timeline.film
            let scale = TimelineScale(fitting: film, in: geometry.size.width)
            ZStack(alignment: .topLeading) {
                TimelineDrawing(
                    film: film, scale: scale, mark: timeline.mark, selectedSplice: timeline.selectedSplice?.id,
                    frameAspect: frameAspect)
                TimelinePlayhead(timeline: timeline, scale: scale)
            }
        }
        .padding(.horizontal, Spacing.s5)
    }

    /// Width over height of the recording, for the frames between the perforations.
    private var frameAspect: Double {
        let recording = model.project.recording
        guard recording.pixelWidth > 0, recording.pixelHeight > 0 else { return 16.0 / 9 }
        return min(max(Double(recording.pixelWidth) / Double(recording.pixelHeight), 0.25), 4)
    }
}

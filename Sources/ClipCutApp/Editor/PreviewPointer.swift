import ClipCutCore
import ClipCutExport
import ClipCutRender
import Foundation
import OSLog

/// What the preview keeps of a recording's pointer. It is read once when the recording
/// opens and used for every plan after that, so an edit never reads the events again.
struct PreviewPointer: Sendable {
    /// The events file is missing or unreadable, or the pointer was never over what was
    /// recorded, so no cursor is drawn.
    let isEmpty: Bool
    /// There are clicks that Zoom in on clicks can zoom in on.
    let hasClicks: Bool
    /// Where zooms that follow the pointer look.
    let track: PointerTrack
    /// Where the cursor is drawn.
    let path: CursorPath
    /// The arrow drawn there. None for a recording without pointer events, or when the
    /// arrow could not be made.
    let picture: CursorPicture?

    private static let log = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "preview")

    /// Reads the recording's pointer events as Save MP4 reads them, so the preview and the
    /// saved video have the same cursor and their zooms follow the same pointer.
    ///
    /// This reads and checks a file of up to 64 MiB and waits for the GPU, so never call
    /// it on the main actor.
    ///
    /// - Parameters:
    ///   - arrow: The system's arrow, which is read on the main actor.
    ///   - device: The device of the compositor that will draw the picture.
    static func load(project: Project, package: URL, arrow: CursorBitmap?, device: RenderDevice) -> PreviewPointer {
        let events = Exporter.loadPointerEvents(of: project, in: package)
        var picture: CursorPicture?
        if let arrow, !events.isEmpty {
            do {
                picture = try CursorPicture(arrow, device: device)
            } catch {
                log.error("No cursor is drawn in the preview: \(String(describing: error), privacy: .public)")
            }
        }
        return PreviewPointer(
            isEmpty: !project.recording.showsPointer(in: events),
            hasClicks: !ZoomPlanner.regions(for: events, in: project).isEmpty,
            track: PointerTrack(events: events, recording: project.recording),
            path: CursorPath(events: events, recording: project.recording), picture: picture)
    }

    /// The plan for the project as it is now. Nothing here grows with the number of events.
    func plan(for project: Project) -> CompositionPlan {
        CompositionPlan(project: project, pointer: track, cursor: path)
    }
}

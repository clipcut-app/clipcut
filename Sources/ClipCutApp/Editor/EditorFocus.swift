import Observation

/// The editor the keyboard goes to, for menu commands such as Undo.
@MainActor @Observable
final class EditorFocus {
    var model: EditorModel?
    /// That editor's timeline, for the Edit menu's cuts, zoom and trims.
    var timeline: TimelineModel?
    /// That editor's inspector. While a value is typed there, Undo and Redo are the
    /// field's own.
    var inspector: InspectorModel?
    /// That editor's closer look at the preview, for the View menu.
    var previewZoom: PreviewZoomModel?
    /// Its preview over the whole display. While that is in front only this and the zoom are set.
    var fullScreen: FullScreenPreview?
    /// That editor's name field, in the header.
    var rename: RenameModel?
    /// Sends Undo, or Redo when true, to the field being typed in.
    @ObservationIgnored var undoTyping: (_ redo: Bool) -> Void = { _ in }

    private var isTyping: Bool { inspector?.typing != nil || rename?.isTyping == true }

    /// Off when no editor is in front: nothing else in ClipCut has edits to undo.
    var canUndo: Bool { isTyping || model?.canUndo ?? false }
    var canRedo: Bool { isTyping || model?.canRedo ?? false }

    var canSave: Bool { model?.canSave ?? false }

    func undo() {
        if isTyping { undoTyping(false) } else { model?.undo() }
    }

    func redo() {
        if isTyping { undoTyping(true) } else { model?.redo() }
    }

    func save() { model?.saveMP4() }

    var canRename: Bool { rename?.canStart ?? false }
    func startRename() { rename?.start() }

    var canShowMP4: Bool { model?.saver.lastSaved != nil }
    func showMP4() { model?.saver.showLastSaved() }

    var canCut: Bool { timeline?.canCut ?? false }
    var canPutBack: Bool { timeline?.canPutBack ?? false }
    var canAddZoom: Bool { timeline?.canAddZoom ?? false }
    var canRemoveZoom: Bool { timeline?.canRemoveZoom ?? false }
    var canTrim: Bool { timeline?.takesEdits ?? false }

    /// What Cut does now: a marked span goes, and otherwise the film is cut at the playhead.
    var cutTitle: String { timeline?.mark == nil ? "Cut at Playhead" : "Cut Marked Span" }
    var canDeletePiece: Bool { timeline?.canDeletePiece ?? false }
    var canJoin: Bool { timeline?.canJoin ?? false }

    func cut() { edited?.cut() }
    func deletePiece() { edited?.deletePiece() }
    func join() { edited?.join() }
    func putBack() { edited?.putBack() }
    func addZoom() { edited?.addZoom() }
    func removeZoom() { edited?.removeZoom() }
    func trimToPlayhead(_ end: TimelineRules.End) { edited?.trimToPlayhead(end) }

    /// The timeline, for a command that changes it. Unlike a click, the menu leaves the keyboard
    /// in a field, and the value typed there comes first.
    private var edited: TimelineModel? {
        inspector?.endTyping(movingPlayhead: false)
        return timeline
    }

    var canZoomIn: Bool { timeline?.canZoomIn ?? false }
    var canZoomOut: Bool { timeline?.canZoomOut ?? false }

    func zoomIn() { timeline?.zoomIn() }
    func zoomOut() { timeline?.zoomOut() }
    func fitTimeline() { timeline?.fitTimeline() }

    var canZoomPreview: Bool { previewZoom?.canZoom ?? false }
    var isPreviewZoomed: Bool { previewZoom?.isZoomed ?? false }
    func zoomPreview() { previewZoom?.toggle() }

    var canShowFullScreen: Bool { fullScreen?.canGoIn ?? false }
    func showFullScreen() { fullScreen?.toggle() }

    /// The editor whose window takes the keyboard, or the one whose preview covers the display.
    func set(_ controller: EditorWindowController, isFullScreen: Bool) {
        model = isFullScreen ? nil : controller.model
        timeline = isFullScreen ? nil : controller.timeline
        inspector = isFullScreen ? nil : controller.inspector
        rename = isFullScreen ? nil : controller.rename
        previewZoom = controller.previewZoom
        fullScreen = controller.fullScreen
    }

    func clear() {
        model = nil
        timeline = nil
        inspector = nil
        rename = nil
        previewZoom = nil
        fullScreen = nil
    }
}

import Observation

/// The editor the keyboard goes to, for menu commands such as Undo.
@MainActor @Observable
final class EditorFocus {
    var model: EditorModel?
    /// That editor's timeline, for the Edit menu's cut, put back and trims.
    var timeline: TimelineModel?

    /// Off when no editor is in front: nothing else in ClipCut has edits to undo.
    var canUndo: Bool { model?.canUndo ?? false }
    var canRedo: Bool { model?.canRedo ?? false }

    var canSave: Bool { model?.canSave ?? false }

    func undo() { model?.undo() }
    func redo() { model?.redo() }
    func save() { model?.saveMP4() }

    var canShowMP4: Bool { model?.saver.lastSaved != nil }
    func showMP4() { model?.saver.showLastSaved() }

    var canCut: Bool { timeline?.canCut ?? false }
    var canPutBack: Bool { timeline?.canPutBack ?? false }
    var canTrim: Bool { timeline?.takesEdits ?? false }

    func cut() { timeline?.cut() }
    func putBack() { timeline?.putBack() }
    func trimToPlayhead(_ end: TimelineRules.End) { timeline?.trimToPlayhead(end) }

    var canZoomIn: Bool { timeline?.canZoomIn ?? false }
    var canZoomOut: Bool { timeline?.canZoomOut ?? false }

    func zoomIn() { timeline?.zoomIn() }
    func zoomOut() { timeline?.zoomOut() }
    func fitTimeline() { timeline?.fitTimeline() }
}

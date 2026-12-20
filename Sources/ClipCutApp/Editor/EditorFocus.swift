import Observation

/// The editor the keyboard goes to, for menu commands such as Undo.
@MainActor @Observable
final class EditorFocus {
    var model: EditorModel?

    /// Off when no editor is in front: nothing else in ClipCut has edits to undo.
    var canUndo: Bool { model?.canUndo ?? false }
    var canRedo: Bool { model?.canRedo ?? false }

    var canSave: Bool { model?.canSave ?? false }

    func undo() { model?.undo() }
    func redo() { model?.redo() }
    func save() { model?.saveMP4() }
}

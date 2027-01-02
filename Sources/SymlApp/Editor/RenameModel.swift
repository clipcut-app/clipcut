import Observation

/// The name in the header while it is being typed.
@MainActor @Observable
final class RenameModel {
    let editor: EditorModel
    private(set) var isTyping = false
    /// The text in the field.
    var typed = ""
    /// The text the field opened with. Left as it is, it renames nothing, also when the
    /// recording was given another name in Finder meanwhile.
    @ObservationIgnored private var typedFrom = ""
    /// Counts each time a key closed the field, which gives the keyboard back to the name.
    private(set) var keyEndings = 0

    init(editor: EditorModel) {
        self.editor = editor
        editor.applyName = { [weak self] in self?.end() }
    }

    var canStart: Bool { editor.canRename && !isTyping }

    /// The "Saved." line has a Rename button.
    var isOffered: Bool { canStart && RecordingName.isDated(editor.name) }

    func start() {
        guard canStart else { return }
        typedFrom = RecordingName.typed(editor.name)
        typed = typedFrom
        isTyping = true
    }

    /// Return, or leaving the field any other way but Esc, renames the recording.
    func end(byKey: Bool = false) {
        guard isTyping else { return }
        isTyping = false
        if byKey { keyEndings += 1 }
        if typed != typedFrom { editor.rename(to: typed) }
    }

    /// Esc keeps the name as it was.
    func cancel() {
        guard isTyping else { return }
        isTyping = false
        keyEndings += 1
    }
}

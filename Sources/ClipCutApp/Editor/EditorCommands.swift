import SwiftUI

/// The editor's items in the app's menus. Undo and Redo act on the editor in front.
struct EditorCommands: Commands {
    let focus: EditorFocus

    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            Button("Save MP4") { focus.save() }
                .keyboardShortcut("s")
                .disabled(!focus.canSave)
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { focus.undo() }
                .keyboardShortcut("z")
                .disabled(!focus.canUndo)

            Button("Redo") { focus.redo() }
                .keyboardShortcut("z", modifiers: [.shift, .command])
                .disabled(!focus.canRedo)
        }

        // No keys on these: a menu key without ⌘ would also fire while a value is typed.
        // C, ⌫, [ and ] reach the timeline from the editor window instead.
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Cut Marked Span") { focus.cut() }
                .disabled(!focus.canCut)
            Button("Put Back") { focus.putBack() }
                .disabled(!focus.canPutBack)
            Divider()
            Button("Trim Start to Playhead") { focus.trimToPlayhead(.start) }
                .disabled(!focus.canTrim)
            Button("Trim End to Playhead") { focus.trimToPlayhead(.end) }
                .disabled(!focus.canTrim)
        }
    }
}

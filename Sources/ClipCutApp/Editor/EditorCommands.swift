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
    }
}

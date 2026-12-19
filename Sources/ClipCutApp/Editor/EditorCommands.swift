import AppKit
import SwiftUI

/// The editor's items in the app's menus. Undo and Redo act on the editor in front.
struct EditorCommands: Commands {
    let focus: EditorFocus

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if let model = focus.model {
                    model.undo()
                } else {
                    // Not an editor: whatever has the keyboard undoes its own way.
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                }
            }
            .keyboardShortcut("z")
            .disabled(focus.model.map { !$0.canUndo } ?? false)

            Button("Redo") {
                if let model = focus.model {
                    model.redo()
                } else {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                }
            }
            .keyboardShortcut("z", modifiers: [.shift, .command])
            .disabled(focus.model.map { !$0.canRedo } ?? false)
        }
    }
}

import SwiftUI

/// The editor's items in the app's menus. Undo and Redo act on the editor in front.
struct EditorCommands: Commands {
    let focus: EditorFocus

    var body: some Commands {
        // After, not instead: that group holds SwiftUI's own Close (⌘W) and Close All.
        CommandGroup(after: .saveItem) {
            Button("Rename…") { focus.startRename() }
                .disabled(!focus.canRename)
            Button("Save MP4") { focus.save() }
                .keyboardShortcut("s")
                .disabled(!focus.canSave)
            Button("Show MP4 in Finder") { focus.showMP4() }
                .keyboardShortcut("r", modifiers: [.shift, .command])
                .disabled(!focus.canShowMP4)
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
        // C, A, ⌫, [ and ] reach the timeline from the editor window instead.
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(focus.cutTitle) { focus.cut() }
                .disabled(!focus.canCut)
            Button("Delete Piece") { focus.deletePiece() }
                .disabled(!focus.canDeletePiece)
            Button("Join") { focus.join() }
                .disabled(!focus.canJoin)
            Button("Put Back") { focus.putBack() }
                .disabled(!focus.canPutBack)
            Button("Add Zoom") { focus.addZoom() }
                .disabled(!focus.canAddZoom)
            Button("Remove Zoom") { focus.removeZoom() }
                .disabled(!focus.canRemoveZoom)
            Divider()
            Button("Trim Start to Playhead") { focus.trimToPlayhead(.start) }
                .disabled(!focus.canTrim)
            Button("Trim End to Playhead") { focus.trimToPlayhead(.end) }
                .disabled(!focus.canTrim)
        }

        // The View menu zooms the timeline of the editor in front, and the preview. Z and F
        // have no ⌘, so the menu doesn't show them, as in the Edit menu.
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { focus.zoomIn() }
                .keyboardShortcut("=")
                .disabled(!focus.canZoomIn)
            Button("Zoom Out") { focus.zoomOut() }
                .keyboardShortcut("-")
                .disabled(!focus.canZoomOut)
            Button("Fit Timeline") { focus.fitTimeline() }
                .keyboardShortcut("0")
                .disabled(!focus.canZoomOut)
            Divider()
            Button(focus.isPreviewZoomed ? "Fit Preview" : "Zoom Preview") { focus.zoomPreview() }
                .disabled(!focus.canZoomPreview)
            Button("Full-Screen Preview") { focus.showFullScreen() }
                .disabled(!focus.canShowFullScreen)
            Divider()
        }
    }
}

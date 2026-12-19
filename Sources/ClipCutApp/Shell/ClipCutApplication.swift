import SwiftUI

/// The app's entry point. For now it opens one empty window; the recorder toolbar
/// and the editor are built on top of this.
@main
struct ClipCutApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("ClipCut", id: "main") {
            Color.clear
                .frame(minWidth: 640, minHeight: 400)
        }
        .commands { EditorCommands(focus: appDelegate.editors.focus) }
        MenuBarExtra {
            RecorderMenu(model: appDelegate.toolbarModel, showToolbar: { appDelegate.showToolbar() })
        } label: {
            Image(nsImage: MenuBarMark.image)
        }
    }
}

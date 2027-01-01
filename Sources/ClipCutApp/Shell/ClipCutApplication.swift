import SwiftUI

/// The app's entry point. ClipCut opens with the recording toolbar only: no window until a
/// recording is open in the editor, which `AppDelegate` shows.
@main
struct ClipCutApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar item is the only scene. The editor's commands hang on it, since
        // commands reach the menu bar from any scene.
        MenuBarExtra {
            RecorderMenu(
                model: appDelegate.toolbarModel, loginItem: appDelegate.loginItem,
                showToolbar: { appDelegate.showToolbar() }, toggleStrip: { appDelegate.toggleToolbar() },
                stopRecording: { appDelegate.toolbar?.stopRecording() }, showSettings: { appDelegate.showSettings() })
        } label: {
            MenuBarLabel(model: appDelegate.toolbarModel)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                SettingsButton(model: appDelegate.toolbarModel) { appDelegate.showSettings() }
            }
            EditorCommands(focus: appDelegate.editors.focus)
        }
    }
}

import SwiftUI

/// The app's entry point. Syml opens with the recording toolbar only: no window until a
/// recording is open in the editor, which `AppDelegate` shows.
@main
struct SymlApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar item is the only scene. The editor's commands hang on it, since
        // commands reach the menu bar from any scene.
        MenuBarExtra {
            RecorderMenu(
                model: appDelegate.toolbarModel, showToolbar: { appDelegate.showToolbar() },
                toggleStrip: { appDelegate.toggleToolbar() },
                stopRecording: { appDelegate.toolbar?.stopRecording() }, showSettings: { appDelegate.showSettings() },
                showReport: { appDelegate.showReport() })
        } label: {
            MenuBarLabel(model: appDelegate.toolbarModel)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                SettingsButton(model: appDelegate.toolbarModel) { appDelegate.showSettings() }
            }
            CommandGroup(replacing: .help) {
                ReportButton(model: appDelegate.toolbarModel) { appDelegate.showReport() }
            }
            EditorCommands(focus: appDelegate.editors.focus)
        }
    }
}

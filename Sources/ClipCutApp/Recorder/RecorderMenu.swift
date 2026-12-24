import AppKit
import SwiftUI

/// The menu bar menu: settings people change now and then, kept off the bar itself.
struct RecorderMenu: View {
    @Bindable var model: RecorderToolbarModel
    let loginItem: LoginItem
    let showToolbar: () -> Void
    let showSettings: () -> Void

    var body: some View {
        // Shown in the menu's shortcut column. The global hot key does the work: it takes the
        // keys before the menu sees them.
        Button("Show Recording Toolbar", action: showToolbar)
            .keyboardShortcut("1", modifiers: [.shift, .command])
        Divider()
        Picker("Countdown", selection: $model.countdownOn) {
            Text("Off").tag(false)
            Text("3 s").tag(true)
        }
        // A recording that runs keeps to the setting it started with.
        Toggle("Hide Desktop Icons", isOn: $model.hidesDesktopIcons)
            .disabled(model.showsStrip)
        Toggle(
            "Open at Login",
            isOn: Binding(get: { loginItem.state == .on }, set: { loginItem.set($0) }))
        if loginItem.state == .needsApproval {
            Button("Allow in System Settings…") { loginItem.set(true) }
        }
        Divider()
        SettingsButton(model: model, show: showSettings)
        Button("Quit ClipCut") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Settings… in both menus, off while recording.
struct SettingsButton: View {
    let model: RecorderToolbarModel
    let show: () -> Void

    var body: some View {
        Button("Settings…", action: show)
            .keyboardShortcut(",")
            .disabled(model.phase != .idle)
    }
}

/// The menu bar mark: the film strip cut on the diagonal, one colour, tinted by macOS.
enum MenuBarMark {
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            // The design's 64-unit template, two polygons.
            let polygons: [[(Double, Double)]] = [
                [(4, 15), (36, 15), (22, 49), (4, 49)],
                [(42, 12), (60, 12), (60, 46), (28, 46)],
            ]
            let scale = rect.width / 64
            let path = NSBezierPath()
            for polygon in polygons {
                for (index, point) in polygon.enumerated() {
                    let p = NSPoint(x: point.0 * scale, y: point.1 * scale)
                    if index == 0 { path.move(to: p) } else { path.line(to: p) }
                }
                path.close()
            }
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ClipCut"
        return image
    }()
}

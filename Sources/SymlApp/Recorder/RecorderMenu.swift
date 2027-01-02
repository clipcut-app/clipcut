import AppKit
import SwiftUI
import SymlDesign

/// The menu bar menu. Everything people can set is in Settings.
struct RecorderMenu: View {
    let model: RecorderToolbarModel
    let showToolbar: () -> Void
    /// Shows or hides the strip.
    let toggleStrip: () -> Void
    let stopRecording: () -> Void
    let showSettings: () -> Void
    let showReport: () -> Void

    var body: some View {
        // Shown in the menu's shortcut column. The global hot keys do the work: they take the
        // keys before the menu sees them.
        if model.phase.isRecording {
            Button("Stop Recording", action: stopRecording)
                .keyboardShortcut("2", modifiers: [.shift, .command])
            Button(model.stripIsHidden ? "Show Recording Strip" : "Hide Recording Strip", action: toggleStrip)
                .keyboardShortcut("1", modifiers: [.shift, .command])
        } else {
            Button("Show Recording Toolbar", action: showToolbar)
                .keyboardShortcut("1", modifiers: [.shift, .command])
        }
        Divider()
        SettingsButton(model: model, show: showSettings)
        ReportButton(model: model, show: showReport)
        Button("Quit Syml") { NSApp.terminate(nil) }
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

/// Report a Problem… in Syml's menu and the Help menu, off while recording.
struct ReportButton: View {
    let model: RecorderToolbarModel
    let show: () -> Void

    var body: some View {
        Button("Report a Problem…", action: show)
            .disabled(model.phase != .idle)
    }
}

/// The Help menu: there is no help book, so a report takes the place of macOS's own item.
struct HelpCommands: Commands {
    let model: RecorderToolbarModel
    let showReport: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .help) { ReportButton(model: model, show: showReport) }
    }
}

/// Syml in the menu bar. Red while recording, so there is a sign of it when the strip is
/// put away. No time: its width would change and move the icons beside it.
struct MenuBarLabel: View {
    let model: RecorderToolbarModel

    var body: some View {
        Image(nsImage: model.phase.isRecording ? MenuBarMark.recording : MenuBarMark.image)
    }
}

/// The menu bar mark: the film strip cut on the diagonal.
enum MenuBarMark {
    /// One colour, tinted by macOS.
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
            fillMark(in: rect, with: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Syml"
        return image
    }()

    /// On a splice tile, in its own colours on a light and a dark menu bar.
    @MainActor static let recording: NSImage = {
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: true) { rect in
            NSColor(Palette.splice).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            fillMark(in: NSRect(x: 5, y: 2, width: 14, height: 14), with: NSColor(Palette.spliceInk))
            return true
        }
        image.accessibilityDescription = "Syml, recording"
        return image
    }()

    private static func fillMark(in rect: NSRect, with color: NSColor) {
        // The design's 64-unit template, two polygons.
        let polygons: [[(Double, Double)]] = [
            [(4, 15), (36, 15), (22, 49), (4, 49)],
            [(42, 12), (60, 12), (60, 46), (28, 46)],
        ]
        let scale = rect.width / 64
        let path = NSBezierPath()
        for polygon in polygons {
            for (index, point) in polygon.enumerated() {
                let p = NSPoint(x: rect.minX + point.0 * scale, y: rect.minY + point.1 * scale)
                if index == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.close()
        }
        color.setFill()
        path.fill()
    }
}

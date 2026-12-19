import AppKit
import ClipCutDesign
import SwiftUI

/// One editor window for one recording. The title bar is hidden, and the window's own
/// buttons sit in their usual place at the left of the header.
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 1440, height: 900)
    static let minimumSize = NSSize(width: 1120, height: 760)

    let model: EditorModel
    let window: NSWindow
    /// Called when the window closes. The owner saves anything not yet written.
    var onClose: (() -> Void)?

    init(model: EditorModel) {
        self.model = model
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // The title still names the window in the Window menu and Mission Control.
        window.title = model.name
        window.setAccessibilityTitle("ClipCut editor, \(model.name)")
        window.contentMinSize = Self.minimumSize
        window.backgroundColor = NSColor(Color(Palette.bench100))
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self

        let package = model.package
        let view = EditorView(
            model: model, leadingInset: Self.leadingInset(of: window),
            onShowInFinder: { NSWorkspace.shared.activateFileViewerSelecting([package.currentURL]) })
        window.contentView = NSHostingView(rootView: view)
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    /// The header starts one gap past the zoom button.
    private static func leadingInset(of window: NSWindow) -> Double {
        let buttonsEnd = window.standardWindowButton(.zoomButton)?.frame.maxX ?? 68
        return buttonsEnd + Spacing.s4
    }
}

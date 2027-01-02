import AppKit
import SwiftUI

/// The Report a problem window. It is made the first time it opens, and kept.
@MainActor
final class ReportWindowController: NSObject, NSWindowDelegate {
    let model: ReportModel
    private(set) var window: SmallWindow?

    init(model: ReportModel) {
        self.model = model
    }

    /// Opens in the middle of the display the pointer is on, or beside the toolbar where that
    /// would be under it. One that is open stays where it is and comes to the front.
    func show(clearOf toolbar: CGRect?) {
        model.refresh()
        let window = window ?? makeWindow()
        guard !window.isVisible else { return window.makeKeyAndOrderFront(nil) }
        // There can be a display more than last time.
        window.fit(content().fittingSize.height)
        window.place(clearOf: toolbar)
        window.makeKeyAndOrderFront(nil)
        // AppKit gives the keyboard to the first text it finds, which would select the address.
        window.makeFirstResponder(nil)
    }

    func close() { window?.close() }

    func makeWindow() -> SmallWindow {
        let window = SmallWindow(title: "Report a problem")
        window.delegate = self
        self.window = window
        window.fill(with: content())
        return window
    }

    private func content() -> NSHostingView<ReportView> {
        NSHostingView(rootView: ReportView(model: model, onHeight: { [weak self] in self?.window?.fit($0) }))
    }

    func windowWillClose(_ notification: Notification) { model.closed() }
}

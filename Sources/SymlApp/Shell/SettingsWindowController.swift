import AppKit
import SwiftUI

/// The Settings window. It is made the first time it opens, and kept.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private let recorder: RecorderToolbarModel
    private let loginItem: LoginItem
    private(set) var window: SmallWindow?
    private var picker: NSOpenPanel?
    /// A folder macOS would not keep, until the window has said so.
    private(set) var refused: URL?
    var onError: @MainActor (ReportedError) -> Void = { _ in }
    private var disks: [any NSObjectProtocol] = []

    init(model: SettingsModel, recorder: RecorderToolbarModel, loginItem: LoginItem) {
        self.model = model
        self.recorder = recorder
        self.loginItem = loginItem
    }

    /// Opens in the middle of the display the pointer is on, or beside the toolbar where that
    /// would be under it. One that is open stays where it is and comes to the front.
    func show(clearOf toolbar: CGRect?) {
        let window = window ?? makeWindow()
        if !window.isVisible {
            readLoginItem()
            window.place(clearOf: toolbar)
        }
        window.makeKeyAndOrderFront(nil)
        showRefusal()
    }

    func close() {
        // The folder picker is a sheet on it, and would hold it open.
        picker?.cancel(nil)
        picker = nil
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet) }
        window?.close()
    }

    func makeWindow() -> SmallWindow {
        let window = SmallWindow(title: "Settings")
        window.delegate = self
        self.window = window
        window.fill(with: content())
        return window
    }

    private func content() -> NSHostingView<SettingsView> {
        NSHostingView(
            rootView: SettingsView(
                model: model, recorder: recorder, loginItem: loginItem,
                showInFinder: { [weak self] in self?.showInFinder() },
                choose: { [weak self] in self?.choose() },
                onHeight: { [weak self] in self?.window?.fit($0) }))
    }

    /// Open at login takes more room while macOS holds it back. The window has its height
    /// before it is placed, or it would grow under the toolbar.
    func readLoginItem() {
        loginItem.refresh()
        window?.fit(content().fittingSize.height)
    }

    // MARK: The folder

    private func showInFinder() {
        let folder = model.folderInUse
        let isStandard = folder == model.standard
        // Away from the main thread: ~/Movies/Syml can be a link to a server that is gone.
        DispatchQueue.global(qos: .userInitiated).async {
            // There is none before the first recording.
            if isStandard {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            // Reveals the folder; `open` would launch an app put in its place.
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }

    private func choose() {
        guard let window, picker == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "Choose"
        picker.directoryURL = model.folderInUse
        self.picker = picker
        picker.beginSheetModal(for: window) { [weak self, weak picker] response in
            // Called on the main thread.
            MainActor.assumeIsolated {
                let folder = response == .OK ? picker?.url : nil
                if let picker, picker === self?.picker { self?.picker = nil }
                if let folder { self?.keep(folder) }
            }
        }
    }

    func keep(_ folder: URL) {
        refused = nil
        Task { [weak self] in
            do {
                try await self?.model.choose(folder)
            } catch {
                self?.refused = folder
                self?.showRefusal()
            }
        }
    }

    /// Waits for the window to open again when it was closed meanwhile.
    private func showRefusal() {
        guard let folder = refused, let window, window.isVisible else { return }
        refused = nil
        onError(.folderNotKept)
        refusal(of: folder).beginSheetModal(for: window)
    }

    func refusal(of folder: URL) -> NSAlert {
        let (message, detail) = model.refusal(of: folder)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        return alert
    }

    // MARK: NSWindowDelegate

    /// Back from Finder, where the folder may have been moved, deleted or put back, or from
    /// System Settings, where Open at login may have been allowed or turned off.
    func windowDidBecomeKey(_ notification: Notification) {
        loginItem.refresh()
        followDisks()
        Task { await model.refresh() }
    }

    func windowWillClose(_ notification: Notification) {
        for disk in disks { NSWorkspace.shared.notificationCenter.removeObserver(disk) }
        disks = []
    }

    /// The folder's disk can come and go while the window is open.
    private func followDisks() {
        guard disks.isEmpty else { return }
        disks = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in await self?.model.refresh() }
            }
        }
    }
}

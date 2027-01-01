import AppKit
import ClipCutCapture
import ClipCutDesign
import SwiftUI

/// The Settings window. It is made the first time it opens, and kept.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private let recorder: RecorderToolbarModel
    private let loginItem: LoginItem
    private(set) var window: NSWindow?
    private var picker: NSOpenPanel?
    /// A folder macOS would not keep, until the window has said so.
    private(set) var refused: URL?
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
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
            if let screen {
                window.setFrameOrigin(
                    Self.origin(of: window.frame.size, in: screen.visibleFrame, clearOf: toolbar))
            }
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

    /// Between the window and the toolbar.
    private static let toolbarGap: CGFloat = 16
    /// The window grows down by this much when macOS holds back Open at login while it is open.
    private static let roomToGrow: CGFloat = 44

    /// In the middle of `area`. Where the toolbar would be over the window, above it, or below
    /// it, or on the side with more room when it fits in neither.
    static func origin(of size: CGSize, in area: CGRect, clearOf toolbar: CGRect?) -> CGPoint {
        var origin = CGPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded())
        let grown = CGRect(x: origin.x, y: origin.y - roomToGrow, width: size.width, height: size.height + roomToGrow)
        guard let toolbar, toolbar.intersects(grown) else { return origin }
        let (above, below) = (toolbar.maxY + toolbarGap, toolbar.minY - toolbarGap - size.height)
        if above + size.height <= area.maxY {
            origin.y = min(above + roomToGrow, area.maxY - size.height)
        } else if below >= area.minY {
            origin.y = below
        } else {
            origin.y = area.maxY - toolbar.maxY > toolbar.minY - area.minY ? area.maxY - size.height : area.minY
        }
        return origin
    }

    func makeWindow() -> NSWindow {
        let window = SettingsWindow(
            contentRect: CGRect(x: 0, y: 0, width: SettingsView.width, height: 160),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "Settings"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Palette.bench100)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.animationBehavior = .none
        window.delegate = self
        self.window = window
        let host = content()
        let height = host.fittingSize.height
        // From here `fit` sizes the window.
        host.sizingOptions = []
        window.contentView = host
        fit(height)
        // Left out of recordings from before it appears.
        NotificationCenter.default.post(name: OwnWindowSharing.windowWasMade, object: window)
        return window
    }

    private func content() -> NSHostingView<SettingsView> {
        NSHostingView(
            rootView: SettingsView(
                model: model, recorder: recorder, loginItem: loginItem,
                showInFinder: { [weak self] in self?.showInFinder() },
                choose: { [weak self] in self?.choose() },
                onHeight: { [weak self] in self?.fit($0) }))
    }

    /// Open at login takes more room while macOS holds it back. The window has its height
    /// before it is placed, or it would grow under the toolbar.
    func readLoginItem() {
        loginItem.refresh()
        fit(content().fittingSize.height)
    }

    /// As tall as its content, with the title bar kept in place. The line under the folder
    /// can wrap when the folder is missing.
    private func fit(_ height: Double) {
        guard let window, height > 0 else { return }
        let old = window.frame
        var frame = window.frameRect(
            forContentRect: CGRect(x: 0, y: 0, width: SettingsView.width, height: height.rounded(.up)))
        guard frame.size != old.size else { return }
        frame.origin = CGPoint(x: old.minX, y: old.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    // MARK: The folder

    private func showInFinder() {
        let folder = model.folderInUse
        let isStandard = folder == model.standard
        // Away from the main thread: ~/Movies/ClipCut can be a link to a server that is gone.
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

/// Esc closes it. ⌘W is in the File menu.
final class SettingsWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { performClose(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

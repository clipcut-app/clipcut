import AppKit
import ClipCutDesign

/// Opens the area picker over one display and keeps the last confirmed area on each display.
@MainActor
final class AreaPickerController {
    /// Called when the picker closes: true when an area was confirmed, false on Esc.
    var onClose: (Bool) -> Void = { _ in }
    /// Called as an area is confirmed, with the picker still up.
    var onConfirm: () -> Void = {}
    /// Called as the area is drawn, with its size as the toolbar shows it.
    var onAreaChange: (AreaSize?) -> Void = { _ in }

    private let memory: AreaMemory
    private var panel: AreaPickerPanel?
    private var view: AreaPickerView?
    private var displayID: String?
    private var screenObserver: NSObjectProtocol?
    private var screenFrame: CGRect?

    init(defaults: UserDefaults = .standard) {
        memory = AreaMemory(defaults: defaults)
    }

    var isOpen: Bool { panel != nil }

    /// The last confirmed area on a display, if it still fits there, as the toolbar shows it.
    func savedArea(on screen: NSScreen, displayID: String) -> AreaSize? {
        savedFrame(on: screen, displayID: displayID).map {
            AreaSelection.shownSize($0.size, scale: screen.backingScaleFactor)
        }
    }

    /// The last confirmed area on a display, if it still fits there, in points from the
    /// display's bottom-left corner, as AppKit draws.
    func savedFrame(on screen: NSScreen, displayID: String) -> CGRect? {
        AreaSelection(displaySize: screen.frame.size, area: memory.area(forDisplay: displayID), windows: []).area
    }

    /// Covers the display with the picker, showing its last confirmed area. The picker takes
    /// keys without activating ClipCut.
    func open(on screen: NSScreen, displayID: String?) {
        if let panel {
            if panel.screen == screen {
                panel.makeKeyAndOrderFront(nil)
                return
            }
            cancel()
        }
        let saved = displayID.flatMap(memory.area(forDisplay:))
        let selection = AreaSelection(
            displaySize: screen.frame.size, area: saved, windows: Self.windowFrames(on: screen))
        let view = AreaPickerView(selection: selection, scale: screen.backingScaleFactor)
        view.onConfirm = { [weak self] in self?.confirm() }
        view.onCancel = { [weak self] in self?.cancel() }
        let scale = screen.backingScaleFactor
        view.onAreaChange = { [weak self] area in
            self?.onAreaChange(area.map { AreaSelection.shownSize($0.size, scale: scale) })
        }
        let panel = AreaPickerPanel(screen: screen)
        panel.contentView = view
        self.panel = panel
        self.view = view
        self.displayID = displayID

        self.screenFrame = screen.frame

        // Only the dim fades in; the brackets, tag and hint are at full strength from the
        // first frame.
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.dimLevel = animate ? 0 : 1
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            view.animator().dimLevel = 1
        }
        // A display that changes size or goes away under the picker ends it. Other changes,
        // such as the Dock moving, leave it open.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.displayIsUnchanged else { return }
                self.cancel()
            }
        }
    }

    /// Return or Record: keeps the area for its display and closes. Does nothing while no
    /// area is drawn.
    func confirm() {
        guard let area = view?.selection.area else { return }
        if let displayID { memory.save(area, forDisplay: displayID) }
        onConfirm()
        close()
        onClose(true)
    }

    /// Esc: closes and leaves the last confirmed area as it was.
    func cancel() {
        guard isOpen else { return }
        close()
        onClose(false)
    }

    private var displayIsUnchanged: Bool {
        NSScreen.screens.contains { screen in
            screen.frame == screenFrame && (displayID == nil || screen.displayIdentifier == displayID)
        }
    }

    private func close() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }

    /// Frames of other apps' ordinary windows on the display, in points relative to it, for
    /// snapping. Only the bounds are read: no titles or app names.
    private static func windowFrames(on screen: NSScreen) -> [CGRect] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
            let primaryHeight = NSScreen.screens.first?.frame.height
        else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let display = CGRect(origin: .zero, size: screen.frame.size)
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            let local = AreaSelection.localFrame(
                windowBounds: frame, display: screen.frame, mainDisplayHeight: primaryHeight)
            return local.intersects(display) ? local : nil
        }
    }
}

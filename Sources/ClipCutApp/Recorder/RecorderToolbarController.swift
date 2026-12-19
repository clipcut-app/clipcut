import AppKit
import ClipCutDesign
import SwiftUI

/// A borderless panel that floats over every app, full-screen ones included, without
/// taking focus from the app in front.
final class RecorderToolbarPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// Returns true when the toolbar handled the key.
    var onKey: ((NSEvent) -> Bool)?
    var onMouseDown: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(origin: .zero, size: ToolbarPlacement.barSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        // A click makes the panel key, so 1, 2, 3 and Esc reach it. It is non-activating,
        // so the app in front stays active.
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        // The window server's shadow follows the bar's own outline, so the transparent area
        // around it never catches clicks meant for the window below.
        hasShadow = true
        // Screenshots and screen sharing leave the bar out. Capture excludes all of ClipCut's
        // windows with its content filter as well.
        sharingType = .none
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 53 {  // Esc
            onEscape?()
        } else if modifiers.isEmpty, onKey?(event) == true {
            return
        } else {
            super.keyDown(with: event)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?() }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Shows, hides and places the recording toolbar, and keeps its spot on each display.
@MainActor
final class RecorderToolbarController: NSObject, NSWindowDelegate {
    let model: RecorderToolbarModel
    private let positions: ToolbarPositions
    private let panel = RecorderToolbarPanel()
    private let picker: AreaPickerController
    private var wantsVisible = false

    init(model: RecorderToolbarModel, defaults: UserDefaults = .standard) {
        self.model = model
        positions = ToolbarPositions(defaults: defaults)
        picker = AreaPickerController(defaults: defaults)
        super.init()
        model.onPickArea = { [weak self] in self?.openPicker() }
        // Leaving Area mode closes the picker, so Record never confirms an area for another mode.
        model.onModeChanged = { [weak self] in
            guard let self, model.mode != .area else { return }
            picker.cancel()
        }
        // The readout and Record follow the area as it is drawn.
        picker.onAreaChange = { [weak model] area in model?.area = area }
        picker.onClose = { [weak self] confirmed in self?.pickerClosed(confirmed: confirmed) }
        let view = RecordingToolbarView(
            model: model, onClose: { [weak self] in self?.hide() }, onRecord: { [weak self] in self?.onRecord() },
            onMoved: { [weak self] in self?.saveSpot() })
        panel.contentView = FirstClickHostingView(rootView: view)
        panel.delegate = self
        // Esc steps back one: from the picker to the bar, from the bar to hidden.
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if picker.isOpen { picker.cancel() } else { hide() }
        }
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        // A click hides the focus box, as on any Mac control.
        panel.onMouseDown = { [weak model] in model?.keyFocus = nil }
    }

    var isVisible: Bool { wantsVisible }

    /// Gives the bar keyboard focus where it is, for when it is already showing. Focus
    /// starts on the chosen mode, so Space or Return straight after never hides the bar.
    func focus() {
        // The picker belongs to the bar's display; bringing the bar back ends it.
        picker.cancel()
        model.keyFocus = .modes
        panel.makeKeyAndOrderFront(nil)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let result = model.handleKey(
            code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
            shift: event.modifierFlags.contains(.shift), isRepeat: event.isARepeat)
        switch result {
        case .ignored: return false
        case .handled: return true
        case .press(.close): hide()
        case .press(.record): onRecord()
        case .press(.modes): break
        // The strip's parts show only while recording, which is wired in a later change.
        case .press(.stop), .press(.discard), .press(.keep), .press(.confirmDiscard): break
        }
        return true
    }

    /// While the picker is open, Record confirms the area. Starting the countdown and
    /// capture is wired in a later change.
    private func onRecord() {
        if picker.isOpen, model.mode == .area { picker.confirm() }
    }

    /// Area mode hands the display the bar is on to the picker. The bar stays where it is,
    /// above the picker and dimmed to 40%, so Record can still confirm.
    private func openPicker() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        picker.open(on: screen, displayID: screen.displayIdentifier)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.clamp
            context.timingFunction = .clamp
            panel.animator().alphaValue = Self.dimmedAlpha
        }
    }

    private func pickerClosed(confirmed: Bool) {
        panel.level = .floating
        if wantsVisible { panel.alphaValue = 1 }
        updateArea()
    }

    /// Area mode reads the last area confirmed on the bar's display, so Record is ready
    /// after a relaunch. On a display with no saved area, or one it no longer fits, there is none.
    private func updateArea() {
        guard let screen = panel.screen, let id = screen.displayIdentifier else {
            model.area = nil
            return
        }
        model.area = picker.savedArea(on: screen, displayID: id)
    }

    private static let dimmedAlpha: CGFloat = 0.4

    func windowDidResignKey(_ notification: Notification) {
        model.keyFocus = nil
    }

    /// Shows the bar on the display under the pointer, at its saved spot there. It takes
    /// keyboard focus only when asked, so opening it never pulls focus from the app in front.
    func show(takingFocus: Bool) {
        let pointer = NSEvent.mouseLocation
        // NSMouseInRect counts a display's top and right edges, where the pointer can rest.
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main else {
            return
        }
        picker.cancel()
        wantsVisible = true
        model.displayName = screen.localizedName
        let offset = screen.displayIdentifier.flatMap(positions.offset(forDisplay:))
        let target = ToolbarPlacement.frame(display: screen.frame, visible: screen.visibleFrame, savedOffset: offset)

        // Fades in and drops 4 pt into place; with Reduce Motion it appears in place.
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(animate ? target.offsetBy(dx: 0, dy: 4) : target, display: false)
        updateArea()
        panel.alphaValue = animate ? 0 : 1
        if takingFocus {
            focus()
        } else {
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    /// Fades the bar out. Nothing is recorded while it is hidden.
    func hide() {
        wantsVisible = false
        picker.cancel()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.hide : 0
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.wantsVisible else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    /// Keeps the spot the person dragged the bar to. Moves made by the app or by macOS, such
    /// as when a display is unplugged, are not saved.
    private func saveSpot() {
        guard let screen = panel.screen, let id = screen.displayIdentifier else { return }
        positions.save(ToolbarPlacement.offset(of: panel.frame, on: screen.frame), forDisplay: id)
    }

    /// Display mode films the display the bar is on.
    func windowDidChangeScreen(_ notification: Notification) {
        // The picker covers the display the bar was on; a bar dragged to another display ends it.
        picker.cancel()
        if let screen = panel.screen { model.displayName = screen.localizedName }
        updateArea()
    }

}

extension NSScreen {
    /// The display's UUID, which stays the same across restarts and rearrangement. A display
    /// without one, such as some virtual displays, is keyed by its display number, which
    /// macOS may later give another display; saved spots and areas are checked against the
    /// display before use, so a stale one is dropped.
    var displayIdentifier: String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = deviceDescription[key] as? NSNumber else { return nil }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
            let string = CFUUIDCreateString(nil, uuid)
        else { return "display-\(number.uint32Value)" }
        return string as String
    }
}

/// The bar usually is not the key window when the person clicks it, so the first click
/// goes straight to the control under it instead of only making the panel key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

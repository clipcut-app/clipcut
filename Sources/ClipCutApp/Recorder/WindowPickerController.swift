import AppKit
import ClipCutDesign

/// Window mode's picker: covers every display, outlines the window under the pointer and
/// dims the rest, and a click chooses it. Reads window bounds, app names and titles from
/// the window server; nothing is kept but the choice.
@MainActor
final class WindowPickerController {
    /// Called with the window clicked; the picker has closed.
    var onChoose: (WindowChoice) -> Void = { _ in }
    /// Called when the picker closes without a choice: Esc, or the bar asked it to.
    var onCancel: () -> Void = {}

    private var panels: [(panel: AreaPickerPanel, view: WindowPickerView, frame: CGRect)] = []
    private var windows: [ScreenWindow] = []
    private var listedAt = Date.distantPast
    private var hovered: ScreenWindow?
    private var screenObserver: NSObjectProtocol?

    var isOpen: Bool { !panels.isEmpty }

    /// Covers every display. The picker takes keys without activating ClipCut.
    func open() {
        guard !isOpen else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for screen in NSScreen.screens {
            let view = WindowPickerView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onMove = { [weak self] in self?.pointerMoved() }
            view.onChoose = { [weak self] in self?.choose() }
            view.onCancel = { [weak self] in self?.cancel() }
            view.dimLevel = animate ? 0 : 1
            let panel = AreaPickerPanel(screen: screen)
            panel.contentView = view
            panels.append((panel, view, screen.frame))
        }
        listWindows()
        // The display under the pointer takes keys.
        let pointer = NSEvent.mouseLocation
        for (panel, view, frame) in panels {
            if NSMouseInRect(pointer, frame, false) {
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(view)
            } else {
                panel.orderFrontRegardless()
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            for entry in panels { entry.view.animator().dimLevel = 1 }
        }
        pointerMoved()
        // Displays coming or going change what the panels cover: the picker closes.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    /// Esc, or the bar leaving Window mode: closes with no change to the choice.
    func cancel() {
        guard isOpen else { return }
        close()
        onCancel()
    }

    /// The window under the click, read again now: one may have come to the front, or
    /// moved, since the pointer last moved.
    private func choose() {
        listWindows()
        hovered = windowUnderPointer()
        guard let hovered else {
            // Nothing can be chosen here: the outline goes until the pointer finds a window.
            outline(nil)
            return
        }
        close()
        onChoose(WindowPick.choice(for: hovered))
    }

    private func close() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for entry in panels { entry.panel.orderOut(nil) }
        panels = []
        windows = []
        hovered = nil
    }

    private func pointerMoved() {
        // Windows can open, close or move behind the picker: the list is read again at
        // most twice a second.
        if Date.now.timeIntervalSince(listedAt) > 0.5 { listWindows() }
        let window = windowUnderPointer()
        guard window != hovered else { return }
        hovered = window
        outline(window)
    }

    private func outline(_ window: ScreenWindow?) {
        for (_, view, frame) in panels {
            view.windowFrame = window.map {
                AreaSelection.localFrame(windowBounds: $0.bounds, display: frame, mainDisplayHeight: mainDisplayHeight)
            }
        }
    }

    private func windowUnderPointer() -> ScreenWindow? {
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: mainDisplayHeight - mouse.y)
        return WindowPick.window(at: point, in: windows, ownProcess: ProcessInfo.processInfo.processIdentifier)
    }

    /// Whether the chosen window still exists, so a choice whose window has closed is
    /// dropped. One that is minimised or on another Space still counts; one whose number
    /// another process's window has now does not.
    static func exists(_ choice: WindowChoice) -> Bool {
        guard
            let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(choice.id))
                as? [[String: Any]]
        else { return false }
        return list.contains {
            ($0[kCGWindowNumber as String] as? UInt32) == choice.id
                && ($0[kCGWindowOwnerPID as String] as? Int32) == choice.processID
        }
    }

    private var mainDisplayHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// On-screen windows, front to back. ClipCut's own windows stay in the list, so its bar
    /// over a window does not pick the window below; the picker's own panels are left out.
    private func listWindows() {
        listedAt = .now
        windows = Self.screenWindows(excluding: Set(panels.map { UInt32($0.panel.windowNumber) }))
    }

    /// On-screen windows in this Space, front to back, as the window server lists them,
    /// leaving out the window numbers given. The window list reads the same windows, so it
    /// and the picker never disagree.
    static func screenWindows(excluding own: Set<UInt32> = []) -> [ScreenWindow] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        return windows(list, excluding: own)
    }

    /// What the window server's `list` says of each window. `named` also takes the app's name
    /// and the title, which only choosing a window needs.
    static func windows(_ list: [[String: Any]], excluding own: Set<UInt32> = [], named: Bool = true) -> [ScreenWindow]
    {
        list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? UInt32, !own.contains(id),
                let pid = info[kCGWindowOwnerPID as String] as? Int32,
                let layer = info[kCGWindowLayer as String] as? Int,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                // A window nobody can see neither blocks the pointer nor is filmed.
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            // Titles are there only with Screen Recording access; without, the app names it.
            return ScreenWindow(
                id: id, processID: pid, layer: layer, bounds: frame,
                app: named ? info[kCGWindowOwnerName as String] as? String ?? "" : "",
                title: named ? info[kCGWindowName as String] as? String ?? "" : "")
        }
    }
}

/// One display's part of the window picker: the rest of the display dimmed, and the
/// window under the pointer outlined just outside its edge.
class WindowPickerView: NSView {
    var onMove: () -> Void = {}
    var onChoose: () -> Void = {}
    var onCancel: () -> Void = {}

    /// The outlined window, in points from this display's bottom-left corner; it may reach
    /// past the display.
    var windowFrame: CGRect? {
        didSet { if windowFrame != oldValue { needsDisplay = true } }
    }

    /// How far the dim has faded in, from 0 to 1. Animatable through `animator()`.
    @objc dynamic var dimLevel: CGFloat = 1 {
        didSet { needsDisplay = true }
    }

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "dimLevel" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove() }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        onChoose()
        if !window.isVisible { ClickShield.cover(point) }
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onChoose()  // Return, Enter
        case 53: onCancel()  // Esc
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    /// 1 pt marker-ink keyline, 3 pt marker, another keyline: it holds over white and over
    /// yellow.
    static let outline: (keyline: CGFloat, marker: CGFloat) = (1, 3)

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor(Palette.bench100, alpha: (increaseContrast ? 0.7 : 0.5) * dimLevel).setFill()
        let dim = NSBezierPath(rect: bounds)
        if let windowFrame {
            dim.appendRect(windowFrame)
            dim.windingRule = .evenOdd
        }
        dim.fill()
        guard let windowFrame else { return }
        let (keyline, marker) = Self.outline
        ring(around: windowFrame, from: 0, width: keyline, Palette.markerInk)
        ring(around: windowFrame, from: keyline, width: marker, Palette.marker)
        ring(around: windowFrame, from: keyline + marker, width: keyline, Palette.markerInk)
    }

    /// A band `width` wide, starting `offset` outside `rect`.
    private func ring(around rect: CGRect, from offset: CGFloat, width: CGFloat, _ color: DesignColor) {
        let outer = rect.insetBy(dx: -(offset + width), dy: -(offset + width))
        let path = NSBezierPath(rect: outer)
        path.appendRect(rect.insetBy(dx: -offset, dy: -offset))
        path.windingRule = .evenOdd
        NSColor(color).setFill()
        path.fill()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        "Window picker. Point at a window, then click or press Return to choose it. Esc goes back."
    }
}

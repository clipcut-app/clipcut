import AppKit
import ClipCutCapture
import ClipCutDesign
import Observation
import QuartzCore
import SwiftUI

/// The preview over the whole display, for looking only. It is a window over everything else
/// there, so it comes at once and in the Space the editor is in. The picture is the editor's
/// own, moved there and back, so it plays on.
@MainActor @Observable
final class FullScreenPreview {
    /// Where the picture is on the display, from its top left, and the part of the display it is
    /// seen through.
    struct Place: Equatable {
        var frame = CGRect.zero
        var stage = CGRect.zero
    }

    /// What went back to the editor's button, which had it when it was pressed. After F, or a click,
    /// the keyboard is where it was in the editor.
    struct Return: Equatable {
        var count = 0
        var keyboard = false
        var voiceOver = false
    }

    /// The editor's button for it, in the row under the picture.
    static let buttonWidth = 30.0

    let zoom: PreviewZoomModel
    let strip: PreviewStripModel
    private(set) var isOn = false
    /// The picture fills the display. Before and after, it is on its way from and to the editor.
    private(set) var isGrown = false
    /// The picture's place in the editor.
    private(set) var home = Place()
    private(set) var display = CGSize.zero
    /// How far the display's camera reaches down into it.
    private(set) var housing = 0.0
    /// Tab was pressed here, so the keyboard's place is shown.
    private(set) var showsFocus = false
    private(set) var returned = Return()
    /// The button had the keyboard, or VoiceOver was on it.
    @ObservationIgnored private var buttonHad = (keyboard: false, voiceOver: false)

    @ObservationIgnored private weak var editorWindow: EditorWindow?
    /// The editor's place for the picture.
    @ObservationIgnored weak var pane: PreviewPane?
    @ObservationIgnored private(set) var window: FullScreenPreviewWindow?
    @ObservationIgnored private var screenNumber: NSNumber?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var screenWatcher: (any NSObjectProtocol)?

    /// Makes what the window shows.
    @ObservationIgnored var makeView: () -> NSView = { NSView() }
    /// The keys that play and look, as in the editor.
    @ObservationIgnored var onKey: (NSEvent) -> Bool = { _ in false }
    @ObservationIgnored var onKeyChange: (Bool) -> Void = { _ in }
    /// Tests keep the window off screen, and choose whether it moves.
    @ObservationIgnored var showsWindow = true
    @ObservationIgnored var isStill: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(zoom: PreviewZoomModel, editorWindow: EditorWindow, strip: PreviewStripModel = PreviewStripModel()) {
        self.zoom = zoom
        self.editorWindow = editorWindow
        self.strip = strip
    }

    /// Off while there is no picture to look at.
    var canGoIn: Bool { zoom.canZoom }

    func toggle() {
        if isOn { goBack() } else { goIn() }
    }

    func goIn(keyboard: Bool = false, voiceOver: Bool = false) {
        guard !isOn, canGoIn, let editorWindow, pane != nil,
            let screen = editorWindow.screen ?? NSScreen.main
        else { return }
        screenNumber = screen.number
        measure(screen)
        home = editorPlace(on: screen)
        isGrown = isStill()
        showsFocus = false
        buttonHad = (keyboard, voiceOver)
        isOn = true

        let window = FullScreenPreviewWindow(frame: screen.frame)
        window.setAccessibilityTitle("Full-screen preview")
        window.onUnhandledKey = { [weak self] in self?.pressed($0) ?? false }
        window.onClose = { [weak self] key in self?.goBack(by: key) }
        window.onStir = { [weak self] event in
            guard let self, leaving == nil else { return }
            if event.type == .keyDown, event.keyCode == 48 { showsFocus = true }
            strip.stirred()
        }
        window.onKeyChange = { [weak self] in self?.keyChanged($0) }
        strip.onHide = { [weak window] in
            if window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
        self.window = window
        window.contentView = makeView()
        // Opened while recording, it must not be in the recording even as it appears.
        NotificationCenter.default.post(name: OwnWindowSharing.windowWasMade, object: window)
        screenWatcher = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        if showsWindow { window.makeKeyAndOrderFront(nil) }
        strip.stirred()
    }

    /// The view is there, with the picture where it was in the editor.
    func appeared() {
        guard isOn, leaving == nil, !isGrown else { return }
        withAnimation(.clamp(duration: Motion.fold)) { isGrown = true }
    }

    /// Back to the editor. `atOnce` where something else is about to take its place.
    func goBack(atOnce: Bool = false) {
        guard isOn else { return }
        if atOnce || isStill() {
            finish()
            return
        }
        guard leaving == nil else { return }
        strip.end()
        if let screen { home = editorPlace(on: screen) }
        withAnimation(.clamp(duration: Motion.fold)) { isGrown = false }
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.fold))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// Back by a key, which does nothing in the editor for as long as it is held: there Esc stops a
    /// save, and ⌘W closes the window.
    private func goBack(by key: NSEvent?) {
        if let key { editorWindow?.heldKey = key.keyCode }
        goBack()
    }

    private func finish() {
        leaving?.cancel()
        leaving = nil
        guard let window else { return }
        self.window = nil
        if let screenWatcher { NotificationCenter.default.removeObserver(screenWatcher) }
        screenWatcher = nil
        strip.end()
        let hadKeyboard = window.isKeyWindow
        pane?.take()
        // The editor has its picture on screen before the one over it goes.
        CATransaction.flush()
        if hadKeyboard {
            onKeyChange(false)
            editorWindow?.makeKeyAndOrderFront(nil)
        }
        window.orderOut(nil)
        window.contentView = nil
        isOn = false
        isGrown = false
        returned = Return(
            count: returned.count + 1, keyboard: buttonHad.keyboard, voiceOver: buttonHad.voiceOver)
    }

    private func pressed(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.isEmpty {
            if event.keyCode == 53 {  // Esc
                goBack(by: event)
                return true
            }
            if FullScreenPreviewKey.isPressed(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers) {
                if !event.isARepeat { goBack(by: event) }
                return true
            }
        }
        return onKey(event)
    }

    private func keyChanged(_ isKey: Bool) {
        guard let window else { return }
        if isKey {
            window.level = FullScreenPreviewWindow.front
        } else if let editorWindow {
            // Another window is in front, of this app or another: it can cover the picture, and
            // the editor stays behind it.
            window.level = .normal
            if showsWindow { window.order(.above, relativeTo: editorWindow.windowNumber) }
        }
        onKeyChange(isKey)
    }

    private var screen: NSScreen? { NSScreen.screens.first { $0.number == screenNumber } }

    /// A display was unplugged, or has another size.
    private func screensChanged() {
        guard let window else { return }
        guard let screen else {
            goBack(atOnce: true)
            return
        }
        measure(screen)
        window.setFrame(screen.frame, display: true)
    }

    private func measure(_ screen: NSScreen) {
        display = screen.frame.size
        housing = screen.safeAreaInsets.top
    }

    private func editorPlace(on screen: NSScreen) -> Place {
        guard let pane, let fit = pane.fit, let editorWindow = pane.window else { return Place() }
        let stage = editorWindow.convertToScreen(pane.convert(pane.bounds, to: nil))
        // AppKit counts from the bottom of the first display.
        let corner = CGPoint(x: stage.minX - screen.frame.minX, y: screen.frame.maxY - stage.maxY)
        return Place(
            frame: zoom.zoom.frame(in: fit).offsetBy(dx: corner.x, dy: corner.y),
            stage: CGRect(origin: corner, size: stage.size))
    }
}

extension NSScreen {
    /// The display's number, the same for as long as it is plugged in.
    fileprivate var number: NSNumber? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }
}

/// The window over the display. It has no title bar, and a key nothing in it took goes to
/// `onUnhandledKey`, as in the editor's.
final class FullScreenPreviewWindow: EditorWindow {
    /// Over the menu bar and the Dock.
    static let front = NSWindow.Level(NSWindow.Level.mainMenu.rawValue + 1)

    /// With the key that asked, if it was one.
    var onClose: (NSEvent?) -> Void = { _ in }
    /// The pointer moved or a key was pressed.
    var onStir: (NSEvent) -> Void = { _ in }
    var onKeyChange: (Bool) -> Void = { _ in }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = Self.front
        // In the editor's Space, also where that is a full screen of its own.
        collectionBehavior = [.fullScreenAuxiliary, .managed, .ignoresCycle]
        // The editor shows through until the picture has grown.
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        acceptsMouseMovedEvents = true
    }

    // A window without a title bar takes no keyboard by itself.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// All of the display, under the menu bar and the camera too.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .mouseMoved, .leftMouseDown, .leftMouseDragged: onStir(event)
        default: break
        }
        super.sendEvent(event)
    }

    /// ⌘W, before the menus: theirs is for a window with a close button.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // On layouts without Latin letters only what it types with ⌘ is a W.
        let isW = [event.charactersIgnoringModifiers, event.characters].contains { $0?.lowercased() == "w" }
        if event.type == .keyDown, modifiers == .command, isW {
            onClose(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func performClose(_ sender: Any?) { onClose(nil) }

    /// ⌘. does what Esc does.
    override func cancelOperation(_ sender: Any?) {
        onClose(NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil })
    }

    override func becomeKey() {
        super.becomeKey()
        onKeyChange(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyChange(false)
    }
}

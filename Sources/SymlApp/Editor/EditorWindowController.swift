import AppKit
import Observation
import QuartzCore
import SwiftUI
import SymlCapture
import SymlDesign

/// Window state the header lays itself out around.
@MainActor @Observable
final class EditorChrome {
    /// Room left at the header's start for the window's close, minimise and zoom buttons.
    var leadingInset: Double

    init(leadingInset: Double) {
        self.leadingInset = leadingInset
    }
}

/// One editor window for one recording. The title bar is hidden, and the window's own
/// buttons sit in their usual place at the left of the header.
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 1440, height: 900)
    static let minimumSize = NSSize(width: 1120, height: 760)

    let model: EditorModel
    /// What is selected on the timeline.
    let timeline: TimelineModel
    let inspector: InspectorModel
    /// The recording's name while it is typed.
    let rename: RenameModel
    /// How closely the preview is looked at. It lasts as long as the window.
    let previewZoom: PreviewZoomModel
    let fullScreen: FullScreenPreview
    let window: EditorWindow
    let chrome: EditorChrome
    /// The header's inset beside the window buttons, outside full screen.
    private let windowedInset: Double
    /// Called when the window closes. The owner saves anything not yet written.
    var onClose: (() -> Void)?
    /// Called when the window becomes, or stops being, the one the keyboard goes to.
    var onKeyChange: ((Bool) -> Void)?
    /// Report… was pressed beside an error, and whether it can be: not while something is recorded.
    var onReport: (ReportedError) -> Void = { _ in }
    var canReport: () -> Bool = { true }

    init(model: EditorModel) {
        self.model = model
        timeline = TimelineModel(editor: model)
        inspector = InspectorModel(editor: model, timeline: timeline)
        rename = RenameModel(editor: model)
        previewZoom = PreviewZoomModel(editor: model, timeline: timeline)
        let window = EditorWindow(
            contentRect: CGRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        self.window = window
        fullScreen = FullScreenPreview(zoom: previewZoom, editorWindow: window)
        windowedInset = Self.leadingInset(of: window)
        chrome = EditorChrome(leadingInset: windowedInset)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        nameWindow()
        model.onNameChange = { [weak self] in self?.nameWindow() }
        window.contentMinSize = Self.minimumSize
        window.backgroundColor = NSColor(Color(Palette.bench100))
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.onUnhandledKey = { [weak self] event in
            guard let self else { return false }
            // For the name's field, which has not got the keyboard yet.
            if rename.isTyping { return true }
            return zoomKey(event) || fullScreenKey(event) || previewKey(event) || timelineKey(event)
        }
        fullScreen.onKey = { [weak self] event in
            guard let self else { return false }
            return zoomKey(event, isFullScreen: true) || previewKey(event) || stopKey(event)
        }
        fullScreen.makeView = { [weak self] in self?.makeFullScreenView() ?? NSView() }
        window.onLeavingField = { [weak self] in self?.leftField() }
        model.saver.onClose = { [weak self] in self?.saveEndedForClose() }
        model.saver.onShowInFinder = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

        let package = model.package
        let view = EditorView(
            model: model, timeline: timeline, inspector: inspector, rename: rename, previewZoom: previewZoom,
            fullScreen: fullScreen, chrome: chrome,
            onShowInFinder: { NSWorkspace.shared.activateFileViewerSelecting([package.currentURL]) },
            onShowFolder: { [weak model] in
                guard let folder = model?.saver.folder else { return }
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            },
            onReport: { [weak self] in self?.onReport($0) }, canReport: { [weak self] in self?.canReport() ?? false })
        window.contentView = NSHostingView(rootView: view)
        window.center()
        // Opened while recording, it must not be in the recording even as it appears.
        NotificationCenter.default.post(name: OwnWindowSharing.windowWasMade, object: window)
    }

    /// The title is hidden. It still names the window in the Window menu and Mission Control.
    private func nameWindow() {
        window.title = model.name
        window.setAccessibilityTitle("Syml editor, \(model.name)")
    }

    /// Z, and ⌥ with an arrow, for a closer look at the preview. They come first because they
    /// work while an MP4 saves too.
    private func zoomKey(_ event: NSEvent, isFullScreen: Bool = false) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isSubset(of: [.option, .shift]),
            let key = PreviewZoomKey(
                keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                option: modifiers.contains(.option), shift: modifiers.contains(.shift))
        else { return false }
        return previewZoom.press(key, isRepeat: event.isARepeat, isFullScreen: isFullScreen)
    }

    /// F, for the preview over the whole display. It works while an MP4 saves too.
    private func fullScreenKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            FullScreenPreviewKey.isPressed(
                keyCode: event.keyCode, characters: event.charactersIgnoringModifiers),
            fullScreen.canGoIn
        else { return false }
        if !event.isARepeat { fullScreen.toggle() }
        return true
    }

    private func makeFullScreenView() -> NSView? {
        guard let playback = model.playback else { return nil }
        let view = NSHostingView(
            rootView: FullScreenPreviewView(
                model: model, playback: playback, timeline: timeline, fullScreen: fullScreen))
        // The display is filled under its camera and the menu bar too.
        view.safeAreaRegions = []
        view.sizingOptions = []
        return view
    }

    /// Space, the arrows, Home and End for the preview, once nothing focused has taken them.
    private func previewKey(_ event: NSEvent) -> Bool {
        // While an MP4 saves only Esc, which presses Stop, does anything. Without the movie
        // the preview's keys do nothing either.
        guard model.canPlay else { return PreviewKey(keyCode: event.keyCode) != nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isSubset(of: .shift), let key = PreviewKey(keyCode: event.keyCode),
            let playback = model.playback
        else { return false }
        // A held Space would play and pause on every repeat: only the first press counts.
        if key == .space, event.isARepeat { return true }
        let taken = playback.press(key, shift: modifiers.contains(.shift), clock: CACurrentMediaTime())
        // A step or a jump brings the playhead into view on a zoomed timeline. Play does
        // too, from the timeline itself; Pause leaves the film where it was scrolled to.
        if taken, key != .space { timeline.revealPlayhead() }
        return taken
    }

    /// Only ↑ and ↓ of the timeline's keys, which go to the splice before or after: the rest edit.
    private func stopKey(_ event: NSEvent) -> Bool {
        let key = TimelineKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
        return (key == .up || key == .down) && timelineKey(event)
    }

    /// ↑, ↓, I, O, C, A, ⌫, the brackets and Esc for the timeline, with no modifier held.
    private func timelineKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            let key = TimelineKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
        else { return false }
        // A held C would cut a playing film at every repeat, and A is for one zoom.
        if key == .cut || key == .addZoom, event.isARepeat { return true }
        return timeline.press(key)
    }

    /// Asks in the header whether to close while an MP4 saves. `then` runs after the window
    /// closes, for quitting.
    func askToClose(then: (@MainActor () -> Void)? = nil) -> Bool {
        guard model.saver.askToClose(quitting: then != nil) else { return false }
        afterClose = then
        return true
    }

    private var afterClose: (@MainActor () -> Void)?

    private func saveEndedForClose() {
        let then = afterClose
        afterClose = nil
        window.close()
        then?()
    }

    /// The close button or ⌘W while an MP4 saves asks first. Closing without asking would
    /// leave the save running with no window to stop it.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !askToClose()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    /// The typed value is applied, and the slider's thumb clamps to its new place. A typed name
    /// is given to the recording.
    private func leftField() {
        rename.end()
        let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(isStill ? nil : .clamp()) { inspector.endTyping() }
    }

    /// Undo, or Redo, in the field being typed in. AppKit does not tell the field that its
    /// text changed, so this does, and the field tells the inspector as it does for a key.
    /// Without it Return would apply the text from before. Setting the inspector's text here
    /// would do that too, but SwiftUI then writes the field again, which ends its Redo.
    func undoTyping(redo: Bool) {
        guard let text = window.fieldEditorInUse else { return }
        text.tryToPerform(Selector((redo ? "redo:" : "undo:")), with: nil)
        text.didChangeText()
    }

    func windowWillClose(_ notification: Notification) {
        fullScreen.goBack(atOnce: true)
        // Before its field goes with the views.
        inspector.endTyping()
        rename.end()
        // A closed window keeps its views; take them down so the preview's display link,
        // player and GPU objects stop with the window.
        window.contentView = nil
        onClose?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onKeyChange?(true)
        // The editor was asked for from elsewhere, and the picture belongs in it.
        fullScreen.goBack(atOnce: true)
        // The saved MP4 may have been moved or deleted while another window was in front.
        Task { [saver = model.saver] in await saver.checkLastSaved() }
        // The recording may have been renamed in Finder.
        Task { [model] in await model.checkName() }
    }

    func windowDidResignKey(_ notification: Notification) {
        onKeyChange?(false)
    }

    // Full screen hides the window buttons, so the header starts at its own margin.
    func windowWillEnterFullScreen(_ notification: Notification) {
        chrome.leadingInset = Spacing.s5
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        chrome.leadingInset = windowedInset
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        chrome.leadingInset = windowedInset
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        chrome.leadingInset = Spacing.s5
    }

    /// The header starts one gap past the zoom button.
    private static func leadingInset(of window: NSWindow) -> Double {
        let buttonsEnd = window.standardWindowButton(.zoomButton)?.frame.maxX ?? 68
        return buttonsEnd + Spacing.s4
    }
}

extension NSWindow {
    /// The text of the field being typed in.
    fileprivate var fieldEditorInUse: NSTextView? {
        guard let text = firstResponder as? NSTextView, text.isFieldEditor else { return nil }
        return text
    }
}

/// The editor's window. A key that nothing in the window took goes to `onUnhandledKey`
/// before the usual beep.
class EditorWindow: NSWindow {
    var onUnhandledKey: ((NSEvent) -> Bool)?
    /// A press anywhere but in the field being typed in, or Tab in it, before either does
    /// its own work.
    var onLeavingField: (() -> Void)?
    /// A key that has done its work in another window. Until it is pressed again it does nothing.
    var heldKey: UInt16?

    private func isStillHeld(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let heldKey else { return false }
        if event.isARepeat, event.keyCode == heldKey { return true }
        self.heldKey = nil
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        isStillHeld(event) || super.performKeyEquivalent(with: event)
    }

    /// Most of the editor takes no keyboard focus when it is clicked, so a field would go
    /// on taking the keys after a click on the film or a swatch. Tab has nowhere to go from
    /// it without Keyboard navigation.
    override func sendEvent(_ event: NSEvent) {
        if isStillHeld(event) { return }
        if let text = fieldEditorInUse {
            let field = (text.delegate as? NSView) ?? text
            switch event.type {
            case .leftMouseDown where !field.convert(field.bounds, to: nil).contains(event.locationInWindow):
                onLeavingField?()
                makeFirstResponder(nil)
            case .keyDown where event.keyCode == 48:  // Tab, also with Shift
                onLeavingField?()
            default: break
            }
        } else if event.type == .keyDown, Self.isLook(event) {
            keyDown(with: event)
            return
        }
        super.sendEvent(event)
    }

    /// ⌥ with an arrow, also with Shift, is for the picture, wherever the keyboard is. A slider,
    /// a trim handle or a zoom would take any arrow.
    private static func isLook(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return modifiers.contains(.option) && modifiers.isSubset(of: [.option, .shift])
            && PreviewZoomKey(keyCode: event.keyCode, characters: nil, option: true) != nil
    }

    override func keyDown(with event: NSEvent) {
        if onUnhandledKey?(event) != true { super.keyDown(with: event) }
    }
}

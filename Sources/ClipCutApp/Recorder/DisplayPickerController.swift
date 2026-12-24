import AppKit
import ClipCutDesign

/// Display mode's picker, with two or more displays: covers them all, outlines one and dims
/// the rest. Each says its name and that a click chooses it. The pointer or the arrow keys
/// move the outline, a click or Return chooses.
@MainActor
final class DisplayPickerController {
    /// Called once the picker has closed, with the display chosen, or nil without a choice.
    /// `fromPicker` is false when the toolbar asked it to close.
    var onClose: (_ choosing: BarDisplay?, _ fromPicker: Bool) -> Void = { _, _ in }
    /// Reads a display's name out as the outline moves to it.
    var announce: (String) -> Void = { _ in }

    struct Cover {
        let display: BarDisplay
        let panel: AreaPickerPanel
        let view: DisplayPickerView
    }

    private(set) var covers: [Cover] = []
    private(set) var outlined: String?
    /// Where the toolbar is, with the slip under it, in screen points. The plates keep clear of it.
    var toolbar: CGRect? {
        didSet { if toolbar != oldValue { placePlates() } }
    }
    private var screenObserver: NSObjectProtocol?

    var isOpen: Bool { !covers.isEmpty }

    /// Covers `displays`, with the outline on the toolbar's own. The picker takes keys
    /// without activating ClipCut.
    func open(_ displays: [BarDisplay], toolbarOn current: String?) {
        guard !isOpen else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for display in displays {
            let view = DisplayPickerView(display: display, isCurrent: display.id == current)
            view.onMove = { [weak self] in self?.outline(display.id) }
            view.onChoose = { [weak self] in self?.close(choosing: display) }
            view.onStep = { [weak self] offset in self?.step(by: offset) }
            view.onReturn = { [weak self] in self?.chooseOutlined() }
            view.onCancel = { [weak self] in self?.close(choosing: nil) }
            view.dimLevel = animate ? 0 : 1
            let panel = AreaPickerPanel(frame: display.frame)
            panel.contentView = view
            covers.append(Cover(display: display, panel: panel, view: view))
        }
        placePlates()
        let start = displays.first { $0.id == current } ?? displays.first
        draw(outline: start?.id)
        for cover in covers {
            if cover.display.id == start?.id {
                cover.panel.makeKeyAndOrderFront(nil)
                cover.panel.makeFirstResponder(cover.view)
            } else {
                cover.panel.orderFrontRegardless()
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? Motion.clamp : 0
            context.timingFunction = .clamp
            for cover in covers { cover.view.animator().dimLevel = 1 }
        }
        // Displays coming or going change what the picker covers: it closes.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    /// Closes with no change to the choice.
    func cancel() { close(choosing: nil, fromPicker: false) }

    private func close(choosing display: BarDisplay?, fromPicker: Bool = true) {
        guard isOpen else { return }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for cover in covers { cover.panel.orderOut(nil) }
        covers = []
        outlined = nil
        onClose(display, fromPicker)
    }

    private func step(by offset: Int) {
        guard let next = DisplayPick.step(from: outlined, by: offset, in: covers.map(\.display)),
            let cover = covers.first(where: { $0.display.id == next.id })
        else { return }
        outline(next.id)
        // The focus goes with the outline, so VoiceOver's press chooses what Return does.
        cover.panel.makeKey()
        cover.panel.makeFirstResponder(cover.view)
    }

    private func chooseOutlined() {
        guard let cover = covers.first(where: { $0.display.id == outlined }) else { return }
        close(choosing: cover.display)
    }

    private func outline(_ id: String) {
        guard id != outlined, let cover = covers.first(where: { $0.display.id == id }) else { return }
        draw(outline: id)
        announce(cover.display.name)
    }

    private func placePlates() {
        for cover in covers {
            let origin = cover.display.frame.origin
            cover.view.toolbar = toolbar?.offsetBy(dx: -origin.x, dy: -origin.y)
        }
    }

    private func draw(outline id: String?) {
        outlined = id
        for cover in covers {
            cover.view.windowFrame = cover.display.id == id ? cover.view.insideEdge : nil
        }
    }
}

/// One display's part of the display picker: dimmed, or clear with the outline just inside
/// the display's edge, and a plate with its name.
final class DisplayPickerView: WindowPickerView {
    /// An arrow key: 1 for the next display, -1 for the one before.
    var onStep: (Int) -> Void = { _ in }
    var onReturn: () -> Void = {}
    private let name: String
    private let isCurrent: Bool
    private let words: [NSAttributedString]
    /// The toolbar's frame in this view.
    var toolbar: CGRect? {
        didSet { if toolbar != oldValue { needsDisplay = true } }
    }

    init(display: BarDisplay, isCurrent: Bool) {
        name = display.name
        self.isCurrent = isCurrent
        words = [
            PickerPlate.line(display.name, Typography.bodyStrong),
            PickerPlate.line(DisplayPick.hint, Typography.label),
        ]
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
    }

    required init?(coder: NSCoder) { nil }

    /// The outline is drawn around this, so that its outer edge is the display's.
    var insideEdge: CGRect {
        let width = Self.outline.keyline * 2 + Self.outline.marker
        return bounds.insetBy(dx: width, dy: width)
    }

    var plate: CGRect { DisplayPick.plate(PickerPlate.size(for: words), on: bounds, clearOf: toolbar) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        PickerPlate.draw(words, in: plate)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124, 125: onStep(1)  // Right, down
        case 123, 126: onStep(-1)  // Left, up
        case 36, 76:  // Return, Enter
            // The Return that opened the picker, still held, chooses nothing.
            if !event.isARepeat { onReturn() }
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { name }
    override func accessibilityHelp() -> String? { DisplayPick.hint }
    override func isAccessibilitySelected() -> Bool { isCurrent }
    override func accessibilityPerformPress() -> Bool {
        onChoose()
        return true
    }
}

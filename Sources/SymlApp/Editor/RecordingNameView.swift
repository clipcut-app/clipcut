import AppKit
import SwiftUI
import SymlDesign

/// The recording's name in the header: a press opens a field in its place, and a drag moves
/// the window as it does beside it.
struct RecordingNameView: View {
    let rename: RenameModel
    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    var body: some View {
        let name = rename.editor.name
        let canPress = rename.editor.canRename
        // The name stays under the field, so it is there to take the keyboard back.
        ZStack(alignment: .leading) {
            Button(action: rename.start) {
                WidthLimit(least: 120, most: 360) {
                    Text(name)
                        .textStyle(Typography.title)
                        .foregroundStyle(Color(Palette.text))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .buttonStyle(NameStyle(isHovered: isHovered && canPress))
            .focused($isFocused)
            .disabled(!rename.canStart)
            // The button keeps the keys and VoiceOver. The pointer goes to the view on top,
            // which can tell a click from the start of a drag.
            .overlay {
                NamePressArea(press: rename.start, tip: rename.canStart ? "Rename" : nil)
                    .padding(.vertical, -Spacing.s2)
                    .accessibilityHidden(true)
            }
            .onHover { isHovered = $0 }
            .pointerStyle(canPress ? .horizontalText : nil)
            .accessibilityLabel("\(name), rename")
            .opacity(rename.isTyping ? 0 : 1)
            .allowsHitTesting(rename.canStart)
            .accessibilityHidden(rename.isTyping)
            if rename.isTyping {
                // The box is 360 pt wide, or down to 220. It starts left of the name, so that the
                // letters stay where they are, and its right edge counts in the header.
                NameField(rename: rename)
                    .padding(.horizontal, -NameFieldView.inset)
                    .frame(
                        minWidth: 220 - 2 * Spacing.s2, idealWidth: 360 - 2 * Spacing.s2,
                        maxWidth: 360 - 2 * Spacing.s2
                    )
                    .frame(height: Typography.title.lineHeight)
                    .background {
                        Rectangle()
                            .fill(Color(Palette.bench200))
                            .overlay { EdgeBox() }
                            .padding(.horizontal, -Spacing.s2)
                            .padding(.vertical, -(32 - Typography.title.lineHeight) / 2)
                            .allowsHitTesting(false)
                    }
                    .padding(.trailing, Spacing.s2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: rename.keyEndings) {
            // Once the button takes the keyboard again.
            Task { isFocused = true }
        }
    }
}

/// A line to write on, 4 pt under the name. It is brighter with the pointer over the name.
private struct NameStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        Name(configuration: configuration, isHovered: isHovered)
    }

    private struct Name: View {
        let configuration: Configuration
        let isHovered: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            configuration.label
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color(isHovered ? Palette.acetate800 : contrast.edge(Palette.border)))
                        .frame(height: contrast.hairline)
                        .offset(y: Spacing.s1 + contrast.hairline)
                }
                .overlay {
                    if isFocused {
                        Rectangle()
                            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                            .padding(-(Strokes.focus + Strokes.focusOffset))
                            .padding(.bottom, -(Spacing.s1 + contrast.hairline))
                    }
                }
        }
    }
}

/// Takes the pointer over the name.
private struct NamePressArea: NSViewRepresentable {
    let press: () -> Void
    let tip: String?

    func makeNSView(context: Context) -> NamePressView { NamePressView() }

    func updateNSView(_ view: NamePressView, context: Context) {
        view.onPress = press
        view.toolTip = tip
    }
}

/// Opens the field when the pointer goes up without having moved, or moves the window.
final class NamePressView: NSView {
    var onPress: (() -> Void)?
    /// Hands a drag to macOS. Tests replace it.
    var drag: (NSWindow, NSEvent) -> Void = { $0.performDrag(with: $1) }
    private var pressed: NSEvent?
    /// The number of a press that came while another window had the keyboard. It only brings
    /// this one forward.
    private var firstPress: Int?
    private var isFirstPress = false

    /// How far the pointer moves before a press is a drag.
    static let slop = 4.0

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if window?.isKeyWindow != true { firstPress = event?.eventNumber }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        pressed = event
        isFirstPress = event.eventNumber == firstPress
        firstPress = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let start = pressed else { return }
        let moved = hypot(
            event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y)
        guard moved >= Self.slop else { return }
        pressed = nil
        drag(window, start)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed != nil else { return }
        pressed = nil
        if !isFirstPress, bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
}

private struct NameField: NSViewRepresentable {
    let rename: RenameModel

    func makeNSView(context: Context) -> NameFieldView {
        let view = NameFieldView(text: rename.typed)
        view.onText = { rename.typed = $0 }
        view.onEnd = { rename.end(byKey: $0) }
        view.onCancel = { rename.cancel() }
        return view
    }

    func updateNSView(_ view: NameFieldView, context: Context) {}

    /// As wide as it is given, and not as its text. As high as its line, which then stands
    /// where the name's own line does.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NameFieldView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 360, height: nsView.fittingSize.height)
    }
}

extension NSTextContentType {
    /// What every text field of Syml holds. macOS 26 offers codes from messages in a field that
    /// doesn't say what it holds, and ended a test run as its window for that came after the field's
    /// window had gone. The app's Info.plist turns that off too, but tests run without one.
    static let syml = NSTextContentType(rawValue: "io.github.syml-app.text")
}

/// The field a name is typed in. What a name can't have is changed or left out on its way in,
/// so that the field's own undo knows only what is in it.
final class NameFieldView: NSTextField, NSTextFieldDelegate {
    var onText: ((String) -> Void)?
    /// With true after Return, which gives the keyboard back to the name.
    var onEnd: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    /// What AppKit leaves free on each side of a field's text.
    static let inset = 2.0
    private let openedAt = ProcessInfo.processInfo.systemUptime
    private var usualSelection: [NSAttributedString.Key: Any]?

    init(text: String) {
        super.init(frame: .zero)
        stringValue = text
        font = DesignFonts.appKitFont(for: Typography.title)
        textColor = NSColor(Palette.text)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        contentType = .syml
        setAccessibilityLabel("Recording name")
        delegate = self
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Its frame is placed as it is, and `inset` is taken off around it.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // Once it has its size. This comes before the next key or click.
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    /// The whole name is selected as the field opens, in the marker's colours.
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if let editor = currentEditor() as? NSTextView {
            if usualSelection == nil { usualSelection = editor.selectedTextAttributes }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.marker), .foregroundColor: NSColor(Palette.markerInk),
            ]
            editor.insertionPointColor = NSColor(Palette.text)
            editor.allowsUndo = true
            editor.selectAll(nil)
        }
        return true
    }

    /// The window has one editor for all its fields.
    override func textDidEndEditing(_ notification: Notification) {
        if let editor = notification.object as? NSTextView, let usualSelection {
            editor.selectedTextAttributes = usualSelection
        }
        usualSelection = nil
        super.textDidEndEditing(notification)
    }

    func controlTextDidChange(_ notification: Notification) {
        onText?(stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        onEnd?(false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): onEnd?(true)
        case #selector(cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    /// The editor asks its field this about each change.
    @objc(textView:shouldChangeTextInRange:replacementString:)
    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        // Letters being composed are looked at once the name is used.
        guard let text, !text.isEmpty, !view.hasMarkedText() else { return true }
        let kept = (view.string as NSString).replacingCharacters(in: range, with: "")
        let fitting = RecordingName.typed(text, longest: RecordingName.longest - kept.utf8.count)
        guard fitting != text else { return true }
        if !fitting.isEmpty { view.insertText(fitting, replacementRange: range) }
        return false
    }

    /// The second click of a double click on the name lands in the field that the first one
    /// opened, and would select one word of it.
    private func isOpening(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown, event.clickCount > 1 else { return false }
        return event.timestamp - openedAt < NSEvent.doubleClickInterval
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && isOpening(window?.currentEvent) ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        if !isOpening(event) { super.mouseDown(with: event) }
    }
}

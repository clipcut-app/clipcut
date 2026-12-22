import AppKit
import ClipCutDesign
import SwiftUI

/// The last saved MP4, in the header: drag it into another app, click it to see it in
/// Finder, or press ⌘C with it focused to copy the file.
struct FileChipView: View {
    /// The most room a file name gets. A longer one keeps its start and its `.mp4`.
    static let nameWidth = 300.0

    let chip: FileChip
    let show: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHeld = false
    @State private var hasSettled = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 10) {
                Self.perforations
                WidthLimit(most: Self.nameWidth) {
                    Text(chip.name)
                        .textStyle(Self.name)
                        .foregroundStyle(Color(Palette.text))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(chip.detail)
                    .textStyle(Self.detail)
                    .foregroundStyle(Color(Palette.textMuted))
                    .fixedSize()
            }
            .padding(.leading, Spacing.s2)
            .padding(.trailing, Spacing.s3)
        }
        .buttonStyle(ChipStyle(isHeld: isHeld))
        // The button keeps the keys and VoiceOver. The pointer goes to the view on top,
        // which can tell a click from the start of a drag.
        .overlay {
            FileDragArea(file: chip.file.url, click: show, hold: { isHeld = $0 })
                .accessibilityHidden(true)
        }
        .pointerStyle(.grabIdle)
        // Not onCopyCommand: SwiftUI may put a copy of the file on the clipboard instead.
        .onCommand(#selector(NSText.copy(_:))) { Self.copy(chip.file.url, to: .general) }
        .accessibilityLabel(chip.spoken)
        // ⌘C needs the keyboard on the chip, which only Keyboard navigation allows. VoiceOver
        // can copy without it.
        .accessibilityAction(named: "Copy file") { Self.copy(chip.file.url, to: .general) }
        // Fades in and settles 4 pt from the right.
        .opacity(hasSettled ? 1 : 0)
        .offset(x: hasSettled || reduceMotion ? 0 : 4)
        .onAppear { withAnimation(.clamp()) { hasSettled = true } }
    }

    /// Puts the file on a pasteboard, so it pastes as a file.
    static func copy(_ file: URL, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
    }

    /// Two columns of film perforations, the chip's grip.
    private static var perforations: some View {
        Canvas { context, _ in
            for x in [0.0, 5] {
                for y in [0.0, 6.5, 13] {
                    context.fill(Path(CGRect(x: x, y: y, width: 3, height: 3)), with: .color(Color(Palette.border)))
                }
            }
        }
        .frame(width: 8, height: 16)
        .accessibilityHidden(true)
    }

    private static let name = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
    private static let detail = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 400)
}

/// A dashed edge on bench-300, with the same press and focus looks as the other buttons.
private struct ChipStyle: ButtonStyle {
    let isHeld: Bool

    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration, isPressed: isHeld || configuration.isPressed)
    }

    private struct Chip: View {
        let configuration: Configuration
        let isPressed: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .frame(height: 36)
                // Kept to the chip: by default a colour fills on into the title bar above it.
                .background(Color(Palette.bench300), ignoresSafeAreaEdges: [])
                .overlay {
                    Rectangle().strokeBorder(
                        Color(Palette.border), style: StrokeStyle(lineWidth: Strokes.hair, dash: [3, 3]))
                }
                .brightness(isPressed ? -0.08 : 0)
                .animation(.linear(duration: Motion.fade), value: isPressed)
                .overlay {
                    if isFocused {
                        Rectangle()
                            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                            .padding(-(Strokes.focus + Strokes.focusOffset))
                    }
                }
        }
    }
}

/// Holds a name between two widths, and is never wider than the name needs. A frame with a
/// `maxWidth` would take the whole width for a short name, and leave a gap after it.
struct WidthLimit: Layout {
    /// What a longer name keeps in a narrow window.
    var least = 0.0
    let most: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let name = subviews.first else { return .zero }
        let floor = min(least, name.sizeThatFits(.unspecified).width)
        let width = max(min(proposal.width ?? most, most), floor)
        return name.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Takes the pointer over the chip.
private struct FileDragArea: NSViewRepresentable {
    let file: URL
    let click: () -> Void
    let hold: (Bool) -> Void

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.file = file
        view.onClick = click
        view.onHold = hold
        view.toolTip = FileChip.tooltip
    }
}

/// Starts a drag of a real file, as Finder does, or reports a click when the pointer goes
/// up without having moved.
final class FileDragView: NSView, NSDraggingSource {
    var file: URL?
    var onClick: (() -> Void)?
    /// Called with true as the button goes down, and false as it goes up or a drag starts.
    var onHold: ((Bool) -> Void)?
    /// Takes the place of the drag session, which a test can't end.
    var onDrag: ((NSDraggingItem) -> Void)?
    private var pressedAt: NSPoint?
    /// The number of a press that came while another window had the keyboard.
    private var firstPress: Int?
    private var isFirstPress = false

    /// How far the pointer moves before a press is a drag.
    static let slop = 4.0

    override var mouseDownCanMoveWindow: Bool { false }

    /// The chip can be dragged from a window at the back, as a file can in Finder, and the
    /// app it is meant for stays in front. A click there only brings the window forward, as
    /// on the buttons beside it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if window?.isKeyWindow != true { firstPress = event?.eventNumber }
        return true
    }

    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
        isFirstPress = event.eventNumber == firstPress
        firstPress = nil
        onHold?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt, let file else { return }
        let now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) >= Self.slop else { return }
        letGo()
        let item = draggingItem(for: file, at: convert(start, from: nil))
        if let onDrag { onDrag(item) } else { beginDraggingSession(with: [item], event: event, source: self) }
    }

    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return }
        letGo()
        if !isFirstPress, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func letGo() {
        pressedAt = nil
        onHold?(false)
    }

    /// The file under its Finder icon, centred on the pointer.
    func draggingItem(for file: URL, at point: NSPoint) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        let side = 48.0
        item.setDraggingFrame(
            NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
            contents: NSWorkspace.shared.icon(forFile: file.path))
        return item
    }

    /// Always a copy: the saved file stays in its folder, also when dropped in Finder.
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

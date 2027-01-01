import AppKit
import ClipCutDesign
import SwiftUI

/// The last saved MP4, in the header: drag it into another app, click it to see it in
/// Finder, or press ⌘C with it focused to copy the file.
struct FileChipView: View {
    /// The most room a file name gets. A longer one keeps its start and its `.mp4`.
    static let nameWidth = 300.0

    let chip: FileChip
    /// What its name keeps when the header is short of room.
    var leastName = 0.0
    let show: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHeld = false
    @State private var hasSettled = false
    /// The Finder icon of a saved file, for a drag.
    private let icon = FinderIcon.shared

    var body: some View {
        Button(action: show) {
            HStack(spacing: 10) {
                Self.perforations
                WidthLimit(least: leastName, most: Self.nameWidth) {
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
            FileDragArea(file: chip.file.url, icon: icon.image, click: show, hold: { isHeld = $0 })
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
        .task(id: chip.file.url) { await icon.read(from: chip.file.url) }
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
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            configuration.label
                .frame(height: 36)
                // Kept to the chip: by default a colour fills on into the title bar above it.
                .background(Color(Palette.bench300), ignoresSafeAreaEdges: [])
                .overlay {
                    Rectangle().strokeBorder(
                        Color(contrast.edge(Palette.border)),
                        style: StrokeStyle(lineWidth: contrast.hairline, dash: [3, 3]))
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

/// The icon Finder shows for an MP4. One saved file's icon does for all of them, so it is
/// read once.
@MainActor @Observable final class FinderIcon {
    static let shared = FinderIcon()

    private(set) var image: CGImage?
    @ObservationIgnored private var isReading = false

    /// macOS gets icons from a service that can take minutes to answer, so this waits off the
    /// main thread, and one thread at a time waits.
    func read(from file: URL) async {
        guard image == nil, !isReading else { return }
        isReading = true
        image = await Task.detached { Self.icon(of: file) }.value
        isReading = false
    }

    /// Drawn once, at twice the size it is shown at for a Retina display. Nil if the file is
    /// gone.
    private nonisolated static func icon(of file: URL) -> CGImage? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var place = CGRect(x: 0, y: 0, width: FileDragView.iconSide * 2, height: FileDragView.iconSide * 2)
        return NSWorkspace.shared.icon(forFile: file.path).cgImage(forProposedRect: &place, context: nil, hints: nil)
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
    let icon: CGImage?
    let click: () -> Void
    let hold: (Bool) -> Void

    func makeNSView(context: Context) -> FileDragView { FileDragView() }

    func updateNSView(_ view: FileDragView, context: Context) {
        view.file = file
        view.icon = icon
        view.onClick = click
        view.onHold = hold
        view.toolTip = FileChip.tooltip
    }
}

/// Starts a drag of a real file, as Finder does, or reports a click when the pointer goes
/// up without having moved.
final class FileDragView: NSView, NSDraggingSource {
    var file: URL?
    /// What the pointer carries. `standIn` takes its place until it has been read.
    var icon: CGImage?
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
    nonisolated static let iconSide = 48.0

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
        if let onDrag { return onDrag(item) }
        // Without this the window would come forward at the drop, over the app the file is for.
        NSApp.preventWindowOrdering()
        beginDraggingSession(with: [item], event: event, source: self)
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
        let side = Self.iconSide
        item.setDraggingFrame(
            NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
            contents: icon.map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) } ?? Self.standIn)
        return item
    }

    /// A film in the header's own colours.
    private static var standIn: NSImage {
        let look = NSImage.SymbolConfiguration(pointSize: iconSide / 2, weight: .regular)
            .applying(.init(paletteColors: [NSColor(Color(Palette.acetate800))]))
        let film = NSImage(systemSymbolName: "film", accessibilityDescription: nil)?.withSymbolConfiguration(look)
        return NSImage(size: NSSize(width: iconSide, height: iconSide), flipped: false) { square in
            NSColor(Color(Palette.bench300)).setFill()
            square.fill()
            guard let film else { return true }
            let size = film.size
            film.draw(
                in: NSRect(
                    x: square.midX - size.width / 2, y: square.midY - size.height / 2, width: size.width,
                    height: size.height))
            return true
        }
    }

    /// Always a copy: the saved file stays in its folder, also when dropped in Finder.
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

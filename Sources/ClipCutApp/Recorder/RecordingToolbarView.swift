import AppKit
import ClipCutDesign
import SwiftUI

/// The floating bar: grip, close, the three modes, the source readout and Record.
struct RecordingToolbarView: View {
    let model: RecorderToolbarModel
    let onClose: () -> Void
    let onRecord: () -> Void
    /// Called when the person finishes dragging the bar by its grip.
    let onMoved: () -> Void
    /// Stop, Discard and the confirm row's buttons, while the bar is the recording strip.
    var stripActions = StripActions()
    /// Where the SOURCE readout sits in the bar, top-left origin, so its list opens under it.
    var onSourceFrame: (CGRect) -> Void = { _ in }

    var body: some View {
        Group {
            if model.showsStrip {
                RecordingStripView(model: model, actions: stripActions, onMoved: onMoved)
            } else {
                toolbarParts
                    .padding(.trailing, 14)
                    .frame(width: ToolbarPlacement.barSize.width)
                    // Through the countdown and the start the toolbar stays, but its parts
                    // take no clicks; Esc still cancels.
                    .allowsHitTesting(model.phase == .idle)
            }
        }
        .frame(height: ToolbarPlacement.barSize.height)
        // While the bar folds into the strip, the panel narrows from the right over the parts.
        // With no minimum the parts are held at the left edge, also when they are wider than
        // the panel; without it they would be centred in it and slide as it changes width.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) { Perforations().padding(.top, 5) }
        .background(alignment: .bottom) { Perforations().padding(.bottom, 5) }
        .background(Color(Palette.bench300))
        .overlay(alignment: .top) { FloatTopEdge() }
        .clipShape(RoundedRectangle(cornerRadius: Corners.hairline))
        .focusEffectDisabled()  // ToolbarButtonStyle draws the design's focus box instead.
    }

    private var toolbarParts: some View {
        HStack(spacing: 0) {
            ZStack {
                GripHandle(onMoved: onMoved)
                ToolbarIcon(glyph: .grip).allowsHitTesting(false)
            }
            .frame(width: 34, height: 60)
            .help("Move toolbar")

            Button(action: onClose) {
                ToolbarIcon(glyph: .close, size: 16).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .toolbarButton(focused: model.keyFocus == .close)
            .help("Close")
            .accessibilityLabel("Close")

            rule(margin: 10)
            ModeSwitch(model: model)
            rule(margin: 18)

            // Read in every mode: choosing Window from the keyboard opens the list at once.
            source
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    onSourceFrame($0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)

            Button(action: onRecord) { RecordLabel() }
                .toolbarButton(focused: model.keyFocus == .record)
                .disabled(!model.canRecord)
                .help("Record")
                .accessibilityLabel(model.recordAccessibilityLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ClipCut recording toolbar")
    }

    /// The SOURCE readout. With other windows or displays to choose, the whole readout is a
    /// button with a chevron that opens their list.
    @ViewBuilder private var source: some View {
        if model.sourceIsMenu {
            Button {
                model.keyFocus = nil
                model.onListSource()
            } label: {
                readout(chevron: true).contentShape(Rectangle())
            }
            .toolbarButton(focused: model.keyFocus == .source)
            .help(model.sourceReadout)
            .accessibilityLabel("Source")
            .accessibilityValue(model.sourceReadout)
            .accessibilityHint(model.mode == .display ? "Opens the list of displays" : "Opens the list of windows")
            .accessibilityAddTraits(.isButton)
        } else {
            readout(chevron: false)
                .help(model.sourceReadout)
                .accessibilityElement(children: .combine)
        }
    }

    private func readout(chevron: Bool) -> some View {
        SourceReadout(
            source: model.sourceReadout,
            // The end of a window's title gives way, so the app's name stays. A display's name
            // can end in the number that tells it from another.
            truncation: model.mode == .display ? .middle : .tail, chevron: chevron)
    }

    private func rule(margin: CGFloat) -> some View {
        GroupRule(height: 44).padding(.horizontal, margin)
    }
}

/// What Record will film, under its label: on two lines before anything is cut.
struct SourceReadout: View {
    let source: String
    let truncation: Text.TruncationMode
    let chevron: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Source").textStyle(Typography.edge).foregroundStyle(Color(Palette.textMuted))
            HStack(spacing: 4) {
                Text(source)
                    .textStyle(Self.style)
                    .foregroundStyle(Color(Palette.text))
                    .lineLimit(2)
                    .truncationMode(truncation)
                    .fixedSize(horizontal: false, vertical: true)
                if chevron { ToolbarIcon(glyph: .chevron, size: 16) }
            }
        }
    }

    // Size from the RecordingToolbar component; face and colour from the tokens.
    static let style = TypeStyle(family: .mono, size: 13, lineHeight: 16, weight: 600)
}

/// Record: splice fill with splice-ink label, diamond and shortcut at full strength. Off, it
/// drops to bench-700 words, no fill and a divider edge, as every disabled button does.
private struct RecordLabel: View {
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            ToolbarIcon(glyph: .recordDiamond, size: 16)
            Text("Record").textStyle(Self.label)
            Text("⇧⌘2").textStyle(Self.shortcut)
        }
        .foregroundStyle(Color(isEnabled ? Palette.spliceInk : Palette.bench700))
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .frame(height: 56)
        .background(isEnabled ? Color(Palette.splice) : .clear)
        .overlay {
            if !isEnabled { EdgeBox() }
        }
    }

    static let label = TypeStyle(family: .sans, size: 15, lineHeight: 20, weight: 700)
    static let shortcut = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
}

/// Display, Window and Area, with the marker box around the chosen one.
struct ModeSwitch: View {
    @Bindable var model: RecorderToolbarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mode whose label is bold. It follows the marker box, so it changes when the box
    /// arrives, or at once with Reduce Motion.
    @State private var settledMode: RecordingMode?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RecordingMode.allCases, id: \.self) { mode in
                let chosen = mode == (settledMode ?? model.mode)
                Button {
                    model.choose(mode)
                } label: {
                    VStack(spacing: 6) {
                        ToolbarIcon(glyph: mode.glyph)
                        Text(mode.title)
                            .textStyle(chosen ? Self.chosenLabel : Typography.toolbar)
                            .foregroundStyle(Color(chosen ? Palette.acetate800 : Palette.acetate600))
                    }
                    .frame(width: 96, height: 60)
                    .contentShape(Rectangle())
                }
                .toolbarButton(focused: false)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // The focus box for the modes sits inside the marker box and travels with it, since
            // the marker already reaches the perforations below.
            Rectangle()
                .strokeBorder(Color(Palette.marker), lineWidth: Strokes.mark)
                .overlay {
                    if model.keyFocus == .modes {
                        Rectangle()
                            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                            .padding(Strokes.mark + Strokes.focusOffset)
                    }
                }
                .frame(width: 96, height: 66)
                .offset(x: 96 * CGFloat(RecordingMode.allCases.firstIndex(of: model.mode) ?? 0), y: 6)
                .animation(reduceMotion ? nil : .clamp(), value: model.mode)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: model.mode) {
            let target = model.mode
            if !reduceMotion {
                // A newer choice cancels this one, so only the box that arrives turns its label bold.
                do { try await Task.sleep(for: .seconds(Motion.clamp)) } catch { return }
            }
            settledMode = target
        }
        .accessibilityRepresentation {
            Picker("Mode", selection: $model.mode) {
                ForEach(RecordingMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
        }
    }

    /// The chosen mode's label is bold, so the choice never rests on colour alone.
    static let chosenLabel = TypeStyle(family: .sans, size: 12, lineHeight: 16, weight: 700)
}

extension RecordingMode {
    var glyph: ToolbarIcon.Glyph {
        switch self {
        case .display: .display
        case .window: .window
        case .area: .area
        }
    }
}

extension View {
    /// Keyboard focus on the bar is the model's `keyFocus`, moved by the panel's own Tab
    /// handling, so it works the same whether or not Keyboard navigation is on in System
    /// Settings. SwiftUI's focus is turned off so the parts never get a second set of stops.
    func toolbarButton(focused: Bool) -> some View {
        buttonStyle(ToolbarButtonStyle(focused: focused)).focusable(false)
    }
}

/// Plain toolbar buttons: a press steps the colour one notch darker, and keyboard focus
/// draws the box shape in off-white, 2 pt, 2 pt outside the part.
struct ToolbarButtonStyle: ButtonStyle {
    var focused = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, isFocused: focused)
    }

    private struct Styled: View {
        let configuration: Configuration
        let isFocused: Bool

        var body: some View {
            configuration.label
                .brightness(configuration.isPressed ? -0.08 : 0)
                .animation(.linear(duration: Motion.fade), value: configuration.isPressed)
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

/// Dragging the grip moves the toolbar. The drag is tracked here rather than by the window
/// server, so only a move the person makes is reported.
struct GripHandle: NSViewRepresentable {
    let onMoved: () -> Void

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) { view.onMoved = onMoved }

    final class GripView: NSView {
        var onMoved: () -> Void = {}
        private var start: (pointer: NSPoint, origin: NSPoint)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.handle)
            setAccessibilityLabel("Move toolbar")
        }

        required init?(coder: NSCoder) { nil }

        // The bar is rarely key when the person reaches for it; the first click drags.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame.origin)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let pointer = NSEvent.mouseLocation
            window.setFrameOrigin(
                NSPoint(
                    x: start.origin.x + pointer.x - start.pointer.x, y: start.origin.y + pointer.y - start.pointer.y))
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            if let start, let window, window.frame.origin != start.origin { onMoved() }
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
}

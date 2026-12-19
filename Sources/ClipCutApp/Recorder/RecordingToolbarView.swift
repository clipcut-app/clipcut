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

    var body: some View {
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
            .toolbarButton(onClose)
            .help("Close")
            .accessibilityLabel("Close")

            rule(margin: 10)
            ModeSwitch(model: model)
            rule(margin: 18)

            VStack(alignment: .leading, spacing: 5) {
                Text("Source").textStyle(Typography.edge).foregroundStyle(Color(Palette.textMuted))
                Text(model.sourceReadout)
                    .textStyle(Self.readout)
                    .foregroundStyle(Color(Palette.text))
                    .lineLimit(1)
                    .truncationMode(.tail)  // A long window title gives way; the app name stays.
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(model.sourceReadout)
            .accessibilityElement(children: .combine)

            Button(action: onRecord) { RecordLabel() }
                .toolbarButton(onRecord)
                .disabled(!model.canRecord)
                .help("Record")
                .accessibilityLabel(model.recordAccessibilityLabel)
        }
        .padding(.trailing, 14)
        .frame(width: ToolbarPlacement.barSize.width, height: ToolbarPlacement.barSize.height)
        .background(alignment: .top) { Perforations().padding(.top, 5) }
        .background(alignment: .bottom) { Perforations().padding(.bottom, 5) }
        .background(Color(Palette.bench300))
        .overlay(alignment: .top) { Color(Elevation.floatTopEdge).frame(height: Strokes.hair) }
        .clipShape(RoundedRectangle(cornerRadius: Corners.hairline))
        .focusEffectDisabled()  // ToolbarButtonStyle draws the design's focus box instead.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ClipCut recording toolbar")
    }

    private func rule(margin: CGFloat) -> some View {
        Color(Palette.divider).frame(width: Strokes.hair, height: 44).padding(.horizontal, margin)
    }

    // Size from the RecordingToolbar component; face and colour from the tokens.
    static let readout = TypeStyle(family: .mono, size: 13, lineHeight: 16, weight: 600)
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
            if !isEnabled { Rectangle().strokeBorder(Color(Palette.divider), lineWidth: Strokes.hair) }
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
    /// Arrow keys move keyboard focus with the choice, as in any radio group.
    @FocusState private var focusedMode: RecordingMode?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(RecordingMode.allCases, id: \.self) { mode in
                let chosen = mode == (settledMode ?? model.mode)
                Button {
                    model.mode = mode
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
                .toolbarButton { model.mode = mode }
                .focused($focusedMode, equals: mode)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Rectangle()
                .strokeBorder(Color(Palette.marker), lineWidth: Strokes.mark)
                .frame(width: 96, height: 66)
                .offset(x: 96 * CGFloat(RecordingMode.allCases.firstIndex(of: model.mode) ?? 0), y: 6)
                .animation(reduceMotion ? nil : .clamp(), value: model.mode)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: model.mode) {
            if !reduceMotion {
                // A newer choice cancels this one, so only the box that arrives turns its label bold.
                do { try await Task.sleep(for: .seconds(Motion.clamp)) } catch { return }
            }
            settledMode = model.mode
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            model.stepMode(by: press.key == .leftArrow ? -1 : 1)
            focusedMode = model.mode
            return .handled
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
    /// Toolbar parts take Tab focus whether or not Keyboard navigation is on in System
    /// Settings. Space presses the focused part, and so does Return, which macOS would
    /// otherwise send to a default button.
    func toolbarButton(_ action: @escaping () -> Void) -> some View {
        buttonStyle(ToolbarButtonStyle())
            .focusable(interactions: .activate)
            .onKeyPress(.return) {
                action()
                return .handled
            }
    }
}

/// Plain toolbar buttons: a press steps the colour one notch darker, and keyboard focus
/// draws the box shape in off-white, 2 pt, 2 pt outside the part.
struct ToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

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
private struct GripHandle: NSViewRepresentable {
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

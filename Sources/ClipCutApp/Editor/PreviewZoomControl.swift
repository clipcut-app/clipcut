import ClipCutDesign
import SwiftUI

/// Minus, the amount and plus, joined in one row under the preview. One stop for Tab and one
/// part for VoiceOver: the arrows step it, and Space does what the amount does.
struct PreviewZoomControl: View {
    static let height = 30.0
    private static let side = 30.0
    private static let middle = 54.0
    static let width = 2 * side + middle

    let model: PreviewZoomModel
    /// Told when it gets and loses the keyboard.
    var onFocus: (Bool) -> Void = { _ in }
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool

    var body: some View {
        let zoom = model.zoom
        HStack(spacing: 0) {
            part(ZoomSign(isPlus: false), width: Self.side) { model.step(closer: false) }
                .disabled(!model.canZoomOut)
                .help("Zoom out")
            part(Text(zoom.text).textStyle(Self.amount), width: Self.middle) { model.toggle() }
                .disabled(!model.canZoom)
                .overlay(alignment: .leading) { rule }
                .overlay(alignment: .trailing) { rule }
                .help("\(zoom.isZoomed ? "Fit" : "Zoom in on") the preview (Z). The saved video stays the same.")
            part(ZoomSign(isPlus: true), width: Self.side) { model.step(closer: true) }
                .disabled(!model.canZoomIn)
                .help("Zoom in")
        }
        .overlay { EdgeBox().allowsHitTesting(false) }
        .overlay {
            if isFocused { TimelineFocusBox().allowsHitTesting(false) }
        }
        .focusable(interactions: .activate)
        .focused($isFocused)
        .onChange(of: isFocused) { _, isFocused in onFocus(isFocused) }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space]) { press in
            switch press.key {
            case .space: if press.phase == .down { model.toggle() }
            case .rightArrow, .upArrow: model.step(closer: true)
            default: model.step(closer: false)
            }
            return .handled
        }
        .disabled(!model.canZoom)
        .accessibilityElement()
        .accessibilityLabel("Preview zoom")
        .accessibilityValue(zoom.spoken)
        .accessibilityAction(.default) { model.toggle() }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.step(closer: true)
            case .decrement: model.step(closer: false)
            @unknown default: break
            }
        }
    }

    private var rule: some View {
        Color(contrast.edge(Palette.divider))
            .frame(width: contrast.hairline, height: Self.height - 2 * contrast.hairline)
            .allowsHitTesting(false)
    }

    private func part(_ label: some View, width: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) { label.frame(width: width, height: Self.height) }
            .buttonStyle(ZoomPartStyle())
            .focusable(false)
    }

    private static let amount = TypeStyle(family: .mono, size: 12, lineHeight: 16, weight: 600)
}

/// A part of the control: no edge of its own, and 8% darker while it is pressed.
private struct ZoomPartStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(isEnabled ? Palette.text : Palette.bench700))
            .contentShape(Rectangle())
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(.linear(duration: Motion.fade), value: configuration.isPressed)
    }
}

/// A minus or a plus, 10 pt across.
private struct ZoomSign: View {
    let isPlus: Bool

    var body: some View {
        Path {
            $0.move(to: CGPoint(x: 1, y: 6))
            $0.addLine(to: CGPoint(x: 11, y: 6))
            if isPlus {
                $0.move(to: CGPoint(x: 6, y: 1))
                $0.addLine(to: CGPoint(x: 6, y: 11))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: Strokes.icon))
        .frame(width: 12, height: 12)
    }
}

import ClipCutDesign
import SwiftUI

/// Off and On side by side, the chosen one filled. One stop for Tab: the arrows move and
/// choose in one press.
struct OffOnToggle: View {
    let label: String
    let isOn: Bool
    let set: @MainActor (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            side("OFF", isOn: false)
            side("ON", isOn: true)
        }
        .padding(Strokes.hair)
        .overlay {
            EdgeBox()
        }
        .overlay {
            if isFocused { FocusBox() }
        }
        .animation(.linear(duration: Motion.fade), value: isOn)
        .focusable(interactions: .activate)
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            // Once for each press: a held key could open System Settings again and again.
            if press.phase == .down { set(press.key == .rightArrow || press.key == .downArrow) }
            return .handled
        }
        .accessibilityRepresentation {
            Picker(label, selection: Binding(get: { isOn }, set: { set($0) })) {
                Text("Off").tag(false)
                Text("On").tag(true)
            }
            .pickerStyle(.radioGroup)
        }
    }

    private func side(_ text: String, isOn side: Bool) -> some View {
        let isChosen = isEnabled && side == isOn
        return Text(text)
            .textStyle(Self.style)
            .foregroundStyle(
                Color(isChosen ? Palette.bench100 : isEnabled ? Palette.textMuted : Palette.bench700)
            )
            .frame(width: 44, height: 30)
            .background(Color(Palette.acetate800, opacity: isChosen ? 1 : 0))
            .contentShape(Rectangle())
            .onTapGesture { set(side) }
    }

    private static let style = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
}

/// The keyboard's box, 2 pt outside a part, or outside the marker box round it.
struct FocusBox: View {
    var outset = 0.0

    var body: some View {
        Rectangle()
            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
            .padding(-(outset + Strokes.focusOffset + Strokes.focus))
    }
}

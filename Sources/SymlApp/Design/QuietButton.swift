import SwiftUI
import SymlDesign

/// A button with a solid edge and no fill, as the Settings and Report a problem windows have.
struct QuietButton: View {
    let title: String
    var color = Palette.acetate800
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(Typography.bodyStrong)
                .foregroundStyle(Color(color))
                .padding(.horizontal, Spacing.s4)
        }
        .buttonStyle(QuietButtonStyle())
        .fixedSize()
    }
}

/// 36 pt tall with a solid edge. Pressed, it fills.
struct QuietButtonStyle: ButtonStyle {
    var fill: DesignColor?

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, fill: fill)
    }

    private struct Styled: View {
        let configuration: Configuration
        let fill: DesignColor?
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let fill = configuration.isPressed ? Palette.bench400 : fill
            configuration.label
                .frame(height: 36)
                .background(fill.map { Color($0) } ?? Color.clear)
                .overlay { EdgeBox(color: Palette.border) }
                .contentShape(Rectangle())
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

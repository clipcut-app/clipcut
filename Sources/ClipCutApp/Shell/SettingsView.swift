import AppKit
import ClipCutDesign
import SwiftUI

/// The Settings window's content: one row, for the folder.
struct SettingsView: View {
    static let width = 560.0

    let model: SettingsModel
    let showInFinder: @MainActor () -> Void
    let choose: @MainActor () -> Void
    let onHeight: (Double) -> Void

    var body: some View {
        let path = Self.path(of: model)
        let note = FittedSentence(model.note.sentence(naming:), in: Self.noteRoom, style: Typography.label)
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Save recordings to")
                .textStyle(Typography.body)
                .foregroundStyle(Color(Palette.text))
                // The folder's button says it.
                .accessibilityHidden(true)
            HStack(spacing: Spacing.s2) {
                Button(action: showInFinder) {
                    Text(path.text)
                        .textStyle(Typography.mono)
                        .foregroundStyle(Color(Palette.text))
                        .lineLimit(1)
                        .padding(.horizontal, Spacing.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsButtonStyle(fill: Palette.bench300))
                .help(model.folder.full)
                .accessibilityLabel("Save recordings to, \(model.folder.full)")
                .accessibilityHint("Shows the folder in Finder")
                if model.isChosen {
                    button("Reset", in: Palette.acetate600, action: model.reset)
                }
                button("Choose…", in: Palette.acetate800, action: choose)
            }
            Text(note.text)
                .textStyle(Typography.label)
                .foregroundStyle(Color(Palette.textMuted))
                .fixedSize(horizontal: false, vertical: true)
                .help(note.tooltip ?? "")
                .accessibilityLabel(model.note.sentence(naming: \.full))
        }
        .padding(Spacing.s6)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()  // SettingsButtonStyle draws the design's focus box instead.
        .background(Color(Palette.bench100))
        .onGeometryChange(for: Double.self) {
            $0.size.height
        } action: {
            onHeight($0)
        }
        .onChange(of: model.note) { _, note in
            var text = AttributedString(note.sentence(naming: \.full))
            text.accessibilitySpeechAnnouncementPriority = .low
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private func button(_ title: String, in color: DesignColor, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .textStyle(Typography.bodyStrong)
                .foregroundStyle(Color(color))
                .padding(.horizontal, Spacing.s4)
        }
        .buttonStyle(SettingsButtonStyle(fill: nil))
        .fixedSize()
    }

    /// Two lines, less what the first can lose where it wraps.
    private static let noteRoom = 900.0

    /// The folder in what the buttons leave of its row.
    static func path(of model: SettingsModel) -> FittedSentence {
        var room = width - 2 * Spacing.s6 - 2 * Spacing.s3
        for title in model.isChosen ? ["Reset", "Choose…"] : ["Choose…"] {
            room -= Spacing.s2 + 2 * Spacing.s4 + FittedSentence.width(of: title, style: Typography.bodyStrong)
        }
        let folder = model.folder
        return FittedSentence({ name in name(folder) }, in: room, style: Typography.mono)
    }
}

/// 36 pt tall with a solid edge. Pressed, it fills.
private struct SettingsButtonStyle: ButtonStyle {
    let fill: DesignColor?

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
                .overlay { Rectangle().strokeBorder(Color(Palette.border), lineWidth: Strokes.hair) }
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

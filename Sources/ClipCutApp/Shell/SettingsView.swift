import AppKit
import ClipCutDesign
import SwiftUI

/// The Settings window's content: the folder, and a row each for what is on or off.
struct SettingsView: View {
    static let width = 560.0

    let model: SettingsModel
    @Bindable var recorder: RecorderToolbarModel
    let loginItem: LoginItem
    let showInFinder: @MainActor () -> Void
    let choose: @MainActor () -> Void
    let onHeight: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            folder.padding(.vertical, Spacing.s6)
            row("Countdown", "3 seconds before a recording starts.", isOn: $recorder.countdownOn)
            row(
                "Hide desktop icons", "Left out of the recording. They stay on your desktop.",
                isOn: $recorder.hidesDesktopIcons)
            let isHeldBack = loginItem.state == .needsApproval
            row(
                "Open at login",
                isHeldBack ? "macOS has not allowed this yet." : "ClipCut waits in the menu bar until you need it.",
                isOn: Binding(get: { loginItem.state == .on }, set: { loginItem.set($0) })
            ) {
                if isHeldBack {
                    button("Allow in System Settings…", in: Palette.acetate800) { loginItem.set(true) }
                        .padding(.top, Spacing.s2)
                }
            }
        }
        .padding(.horizontal, Spacing.s6)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()  // SettingsButtonStyle and OffOnToggle draw the design's focus box instead.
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

    /// What it is, what it does, and its switch at the right.
    private func row<Under: View>(
        _ title: String, _ note: String, isOn: Binding<Bool>, @ViewBuilder under: () -> Under = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowRule()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Spacing.s4) {
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text(title)
                            .textStyle(Typography.body)
                            .foregroundStyle(Color(Palette.text))
                            // The switch says it.
                            .accessibilityHidden(true)
                        Text(note)
                            .textStyle(Typography.label)
                            .foregroundStyle(Color(Palette.textMuted))
                    }
                    Spacer(minLength: 0)
                    OffOnToggle(label: title, isOn: isOn.wrappedValue) { isOn.wrappedValue = $0 }
                        .onKeyPress(.space, phases: [.down, .repeat]) { press in
                            // Held down, it switches once.
                            if press.phase == .down { isOn.wrappedValue.toggle() }
                            return .handled
                        }
                        // Read before what is said of it.
                        .accessibilitySortPriority(1)
                }
                // Under both, so the switch stays where it is.
                under()
            }
            .padding(.vertical, 18)
            .accessibilityElement(children: .contain)
        }
    }

    private var folder: some View {
        let path = Self.path(of: model)
        let note = FittedSentence(model.note.sentence(naming:), in: Self.noteRoom, style: Typography.label)
        return VStack(alignment: .leading, spacing: Spacing.s3) {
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

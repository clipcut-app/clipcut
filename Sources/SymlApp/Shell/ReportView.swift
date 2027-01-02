import AppKit
import SwiftUI
import SymlDesign

/// The Report a problem window's content: the details, then the two ways to send them.
struct ReportView: View {
    let model: ReportModel
    let onHeight: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            details.padding(.vertical, Spacing.s6)
            way(
                "Post on GitHub",
                "Gives GitHub these details and opens a form in your browser. Anyone can read it. Needs an account.",
                failure: .browser, button: "Open GitHub", press: model.openGitHub)
            way(
                "Send an email",
                "Your mail app opens a draft with the details in it. Not public, no account needed.",
                failure: .mail, address: ReportRoute.address, button: "Write email", press: model.writeEmail)
        }
        .padding(.horizontal, Spacing.s6)
        .frame(width: SmallWindow.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()  // QuietButtonStyle draws the design's focus box instead.
        .background(Color(Palette.bench100))
        .onGeometryChange(for: Double.self) {
            $0.size.height
        } action: {
            onHeight($0)
        }
        .onChange(of: model.isCopied) { _, isCopied in
            if isCopied { AccessibilityNotification.Announcement("Copied").post() }
        }
        .onChange(of: model.failure) { _, failure in
            if let failure { AccessibilityNotification.Announcement(failure.sentence).post() }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(spacing: Spacing.s4) {
                Text("Syml adds these details")
                    .textStyle(Typography.body)
                    .foregroundStyle(Color(Palette.text))
                Spacer(minLength: 0)
                QuietButton(title: model.isCopied ? "Copied" : "Copy", color: Palette.acetate600, action: model.copy)
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(model.details.rows) { row in
                    HStack(alignment: .top, spacing: Spacing.s4) {
                        Text(row.name)
                            .textStyle(Typography.label)
                            .foregroundStyle(Color(Palette.textMuted))
                            .frame(width: 84, height: Self.line, alignment: .leading)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(row.lines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .textStyle(Typography.mono)
                                    .foregroundStyle(Color(Palette.text))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(minHeight: Self.line, alignment: .leading)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.spoken)
                }
            }
            Text("No recordings, file names, folders or window titles.")
                .textStyle(Typography.label)
                .foregroundStyle(Color(Palette.textMuted))
        }
    }

    private static let line = 18.0

    /// What it does, and its button at the right.
    private func way(
        _ title: String, _ note: String, failure: ReportModel.Failure, address: String? = nil, button: String,
        press: @escaping @MainActor () async -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowRule()
            HStack(spacing: Spacing.s6) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(title)
                        .textStyle(Typography.body)
                        .foregroundStyle(Color(Palette.text))
                    Text(note)
                        .textStyle(Typography.label)
                        .foregroundStyle(Color(Palette.textMuted))
                        .fixedSize(horizontal: false, vertical: true)
                    if model.failure == failure {
                        Text(failure.sentence)
                            .textStyle(Typography.label)
                            .foregroundStyle(Color(Palette.text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let address {
                        AddressText(address: address).frame(minHeight: Self.line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                QuietButton(title: button) { Task { await press() } }
            }
            .padding(.vertical, 18)
            .accessibilityElement(children: .contain)
        }
    }
}

/// The address, which can be selected and copied. An AppKit field, so Tab reaches it after Open
/// GitHub and selects all of it, whatever Keyboard navigation is set to.
private struct AddressText: NSViewRepresentable {
    let address: String

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(labelWithString: address)
        field.isSelectable = true
        field.font = DesignFonts.appKitFont(for: Typography.mono)
        field.textColor = NSColor(Palette.text)
        field.focusRingType = .none
        field.setAccessibilityLabel("Email address")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        nsView.fittingSize
    }
}

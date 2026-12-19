import ClipCutDesign
import SwiftUI

/// The editor window's layout: header across the top, preview in the middle, inspector on
/// the right and the timeline along the bottom. Only the preview grows with the window.
struct EditorView: View {
    static let headerHeight = 56.0
    static let inspectorWidth = 320.0
    static let timelineHeight = 250.0

    let model: EditorModel
    let chrome: EditorChrome
    let onShowInFinder: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(model: model, leadingInset: chrome.leadingInset)
                .frame(height: Self.headerHeight)
                .overlay(alignment: .bottom) { rule(.horizontal) }
            HStack(spacing: 0) {
                PreviewStage(model: model, onShowInFinder: onShowInFinder)
                EditorRegion(label: "Inspector", ground: Palette.bench100)
                    .frame(width: Self.inspectorWidth)
                    .overlay(alignment: .leading) { rule(.vertical) }
            }
            EditorRegion(label: "Timeline", ground: Palette.bench200)
                .frame(height: Self.timelineHeight)
                .overlay(alignment: .top) { rule(.horizontal) }
        }
        .background(Color(Palette.bench100))
        .ignoresSafeArea()
        .focusEffectDisabled()  // EditorButtonStyle draws the design's focus box instead.
    }

    private func rule(_ axis: Axis) -> some View {
        Rectangle()
            .fill(Color(Palette.bench500))
            .frame(width: axis == .vertical ? Strokes.hair : nil, height: axis == .horizontal ? Strokes.hair : nil)
    }
}

/// Mark, name, length, then Undo and Save MP4 at the far end.
private struct EditorHeader: View {
    let model: EditorModel
    let leadingInset: Double

    var body: some View {
        HStack(spacing: Spacing.s4) {
            EditorMark()
            Text(model.name)
                .textStyle(Typography.title)
                .foregroundStyle(Color(Palette.text))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.lengthReadout)
                .textStyle(Typography.mono)
                .foregroundStyle(Color(Palette.textMuted))
                .accessibilityLabel(model.lengthAccessibilityLabel)
            Spacer(minLength: Spacing.s4)

            // Wired to the edit history once it exists (#22).
            Button {
            } label: {
                HStack(spacing: Spacing.s2) {
                    EditorIcon(glyph: .undo)
                    Text("Undo").textStyle(Typography.label)
                }
                .padding(.horizontal, 14)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet))
            .disabled(!model.canUndo)
            .help("Undo (⌘Z)")

            // Saving the MP4 arrives with export (#88).
            Button {
            } label: {
                HStack(spacing: 10) {
                    EditorIcon(glyph: .save)
                    Text("Save MP4").textStyle(Typography.bodyStrong)
                    Text("⌘S").textStyle(Self.shortcut)
                }
                .padding(.horizontal, Spacing.s4)
            }
            .buttonStyle(EditorButtonStyle(kind: .primary))
            .disabled(true)
            .help("Save MP4 (⌘S)")
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, Spacing.s5)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    /// Shortcuts after a button's label: mono, 11 pt.
    static let shortcut = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
}

/// The stage the finished frame sits on, with one line of readout under it. The frame
/// itself is drawn by the preview (#20).
private struct PreviewStage: View {
    let model: EditorModel
    let onShowInFinder: () -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color(Palette.bench000)
            if model.isMediaMissing {
                VStack(spacing: Spacing.s4) {
                    Text("The recording file is missing from this project.")
                        .textStyle(Typography.body)
                        .foregroundStyle(Color(Palette.text))
                    Button(action: onShowInFinder) {
                        Text("Show in Finder").textStyle(Typography.label).padding(.horizontal, 14)
                    }
                    .buttonStyle(EditorButtonStyle(kind: .quiet))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let status = model.status {
                HStack(spacing: Spacing.s3) {
                    Text(status.text)
                        .textStyle(Typography.label)
                        .foregroundStyle(Color(Palette.text))
                    if case .editsNotKept = status {
                        Button {
                            Task { await model.retrySaving() }
                        } label: {
                            Text("Try again").textStyle(Typography.label).padding(.horizontal, Spacing.s3)
                        }
                        .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
                    }
                }
                .accessibilityElement(children: .contain)
                .padding(.trailing, Spacing.s6)
                .padding(.bottom, Spacing.s4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Status messages are read when they appear.
        .onChange(of: model.statusNews) {
            if let status = model.status { AccessibilityNotification.Announcement(status.text).post() }
        }
    }
}

/// A region whose parts arrive in later changes: the inspector (#23) and the timeline (#21).
private struct EditorRegion: View {
    let label: String
    let ground: DesignColor

    var body: some View {
        Color(ground)
            .accessibilityElement()
            .accessibilityLabel(label)
    }
}

/// Square-cornered editor buttons. Quiet: 1 pt edge, acetate-600 text. Primary: acetate-800
/// fill, bench-100 text, one per window. Disabled drops to bench-700 text on a divider edge
/// with no fill. A press steps the colour one notch darker; keyboard focus draws the box
/// 2 pt outside the part.
struct EditorButtonStyle: ButtonStyle {
    enum Kind { case quiet, primary }

    let kind: Kind
    var height = 36.0

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, kind: kind, height: height)
    }

    private struct Styled: View {
        let configuration: Configuration
        let kind: Kind
        let height: Double
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(Color(text))
                .frame(height: height)
                .background(fill.map { Color($0) } ?? Color.clear)
                .overlay {
                    if let edge {
                        Rectangle().strokeBorder(Color(edge), lineWidth: Strokes.hair)
                    }
                }
                .contentShape(Rectangle())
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

        private var text: DesignColor {
            guard isEnabled else { return Palette.bench700 }
            return kind == .primary ? Palette.bench100 : Palette.acetate600
        }

        private var fill: DesignColor? {
            isEnabled && kind == .primary ? Palette.acetate800 : nil
        }

        private var edge: DesignColor? {
            guard isEnabled else { return Palette.divider }
            return kind == .quiet ? Palette.border : nil
        }
    }
}

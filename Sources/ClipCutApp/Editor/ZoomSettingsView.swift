import ClipCutDesign
import SwiftUI

/// The selected zoom's settings, in the inspector's place: how close it goes, what it shows,
/// and the same for all of the video. Removing it is in the timeline's bar.
struct ZoomSettingsView: View {
    let inspector: InspectorModel
    let timeline: TimelineModel
    let previewZoom: PreviewZoomModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s6) {
            HStack {
                Text("Zoom")
                    .textStyle(Typography.edge)
                    .foregroundStyle(Color(Palette.textMuted))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: timeline.clearSelection) {
                    HStack(spacing: Spacing.s2) {
                        Text("Done").textStyle(Typography.label)
                        ShortcutHint(key: "esc")
                    }
                    .padding(.horizontal, Spacing.s3)
                }
                .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
                .help("Done (Esc)")
            }
            RulerSlider(inspector: inspector, slider: .level, label: "Level", marks: 6)
            following
            VStack(alignment: .leading, spacing: Spacing.s2) {
                button("Whole video", action: timeline.zoomWholeVideo)
                    .disabled(!timeline.canZoomWholeVideo)
                if let level = timeline.levelForEveryZoom {
                    button("Use \(InspectorSlider.number(level))× for every zoom", action: timeline.levelEveryZoom)
                }
            }
        }
        .padding([.horizontal, .top], Spacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(Palette.bench100))
        .onChange(of: timeline.takesEdits) { _, takesEdits in
            if !takesEdits { inspector.cancelTyping() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
    }

    /// Follow the pointer, Off or On, and under it how to choose what a zoom shows that is held
    /// still. Its room is kept, so nothing moves.
    private var following: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s3) {
                Text("Follow the pointer")
                    .textStyle(Typography.label)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                OffOnToggle(
                    label: "Follow the pointer", isOn: timeline.followsPointer, set: timeline.setFollowsPointer)
            }
            .foregroundStyle(Color(timeline.canSetFollowing ? Palette.text : Palette.bench700))
            .disabled(!timeline.canSetFollowing)
            Text(hint ?? "")
                .textStyle(Self.line)
                .foregroundStyle(Color(Palette.textMuted))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: Double(Self.hintLines) * Self.line.lineHeight, alignment: .top)
                .accessibilityHidden(hint == nil)
        }
    }

    private var hint: String? {
        guard !timeline.followsPointer else { return nil }
        return previewZoom.isZoomed ? Self.hints.zoomed : Self.hints.fit
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).textStyle(Typography.label).padding(.horizontal, Spacing.s3)
        }
        .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
    }

    static let hints = (
        fit: "Drag the picture to choose what shows.", zoomed: "Fit the preview (Z) to drag the picture."
    )
    /// Each of them takes two lines.
    static let hintLines = 2
    static let line = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 400)
}

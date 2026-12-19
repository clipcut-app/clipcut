import ClipCutDesign
import SwiftUI

/// What the toolbar becomes while recording: grip, lamp, time, Stop and Discard, or the
/// Discard confirm row. It has the toolbar's body and height; its width fits its parts.
struct RecordingStripView: View {
    let model: RecorderToolbarModel
    let actions: StripActions
    let onMoved: () -> Void

    var body: some View {
        HStack(spacing: Self.groupGap) {
            ZStack {
                GripHandle(onMoved: onMoved)
                ToolbarIcon(glyph: .grip).allowsHitTesting(false)
            }
            .frame(width: 34, height: 60)
            .padding(.trailing, -Self.groupGap)
            .help("Move strip")

            ZStack(alignment: .leading) {
                if model.phase == .confirmingDiscard {
                    confirmRow.transition(.opacity)
                } else {
                    stripParts.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .linear(duration: Motion.clamp), value: model.phase == .confirmingDiscard)
        }
        .padding(.trailing, Self.groupGap)
        .frame(height: ToolbarPlacement.barSize.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ClipCut recording strip")
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stripParts: some View {
        HStack(spacing: Self.groupGap) {
            Lamp(lit: model.lampLit)
            time
            Color(Palette.divider).frame(width: Strokes.hair, height: 44)
            Button(action: actions.stop) {
                HStack(spacing: 10) {
                    ToolbarIcon(glyph: .stop, size: 16)
                    Text("Stop").textStyle(QuietLabel.style)
                    Text(RecordingShortcut.label).textStyle(Typography.tag).foregroundStyle(Color(Palette.textMuted))
                }
                .quietButton(height: 56)
            }
            .toolbarButton(focused: model.keyFocus == .stop)
            .disabled(model.phase != .recording)
            .help("Stop")
            Button(action: actions.discard) {
                Text("Discard").textStyle(QuietLabel.style).quietButton(height: 40)
            }
            .toolbarButton(focused: model.keyFocus == .discard)
            .disabled(model.phase != .recording)
            .help("Discard")
        }
    }

    /// hh:mm:ss, or Saving… while a slow stop writes the last fragment.
    @ViewBuilder private var time: some View {
        if model.phase == .stopping(showsSaving: true) {
            Text(RecordingFlow.saving).textStyle(Typography.timecodeLarge).foregroundStyle(Color(Palette.text))
        } else {
            TimelineView(.periodic(from: model.recordingStartedAt ?? .now, by: 1)) { context in
                let time = elapsed(at: context.date)
                Text(Timecode.strip(time))
                    .textStyle(Typography.timecodeLarge)
                    .foregroundStyle(Color(Palette.text))
                    // Read on focus only, not every second.
                    .accessibilityLabel(Timecode.spoken(time))
            }
        }
    }

    private var confirmRow: some View {
        HStack(spacing: Self.groupGap) {
            // Capture carries on while the row shows, so the time it names keeps counting.
            TimelineView(.periodic(from: model.recordingStartedAt ?? .now, by: 1)) { context in
                Text(Timecode.discardQuestion(elapsed(at: context.date)))
                    .textStyle(Typography.label)
                    .foregroundStyle(Color(Palette.text))
                    .fixedSize()
            }
            Button(action: actions.keep) {
                Text("Keep").textStyle(QuietLabel.style).quietButton(height: 40)
            }
            .toolbarButton(focused: model.keyFocus == .keep)
            Button(action: actions.confirmDiscard) {
                Text("Discard")
                    .textStyle(QuietLabel.strong)
                    .foregroundStyle(Color(Palette.spliceInk))
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(Color(Palette.splice))
            }
            .toolbarButton(focused: model.keyFocus == .confirmDiscard)
        }
    }

    /// Time recorded at `now`. It stops counting at Stop.
    private func elapsed(at now: Date) -> Duration {
        guard let start = model.recordingStartedAt else { return .zero }
        let end = min(now, model.recordingStoppedAt ?? now)
        return .milliseconds(Int64(max(0, end.timeIntervalSince(start)) * 1000))
    }

    static let groupGap: CGFloat = 16
}

/// The strip's presses, carried out by the controller.
struct StripActions {
    var stop: () -> Void = {}
    var discard: () -> Void = {}
    var keep: () -> Void = {}
    var confirmDiscard: () -> Void = {}
}

/// ⇧⌘2, which starts and stops recording from anywhere.
enum RecordingShortcut {
    static let label = "⇧⌘2"
}

/// A steady splice square with a splice-ink diamond. Until the fold ends it is not lit.
private struct Lamp: View {
    let lit: Bool

    var body: some View {
        ToolbarIcon(glyph: .recordDiamond, size: 14)
            .foregroundStyle(Color(lit ? Palette.spliceInk : Palette.bench700))
            .frame(width: 44, height: 44)
            .background(Color(lit ? Palette.splice : Palette.bench400))
            .accessibilityHidden(true)
    }
}

/// Quiet buttons: a 1 pt border edge and acetate-600 text.
enum QuietLabel {
    static let style = TypeStyle(family: .sans, size: 13, lineHeight: 18, weight: 500)
    static let strong = TypeStyle(family: .sans, size: 13, lineHeight: 18, weight: 700)
}

extension View {
    fileprivate func quietButton(height: CGFloat) -> some View {
        modifier(QuietButtonBody(height: height))
    }
}

private struct QuietButtonBody: ViewModifier {
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color(isEnabled ? Palette.acetate600 : Palette.bench700))
            .padding(.horizontal, 16)
            .frame(height: height)
            .overlay {
                Rectangle().strokeBorder(Color(isEnabled ? Palette.border : Palette.divider), lineWidth: Strokes.hair)
            }
            .contentShape(Rectangle())
    }
}

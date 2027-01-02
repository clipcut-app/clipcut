import ClipCutDesign
import QuartzCore
import SwiftUI

/// The timeline along the bottom of the editor: a bar of controls, then the ruler and the
/// film under it.
struct EditorTimeline: View {
    static let barHeight = 44.0

    let model: EditorModel
    let timeline: TimelineModel

    var body: some View {
        VStack(spacing: 0) {
            TimelineBar(model: model, timeline: timeline)
                .frame(height: Self.barHeight)
            TimelineStrip(timeline: timeline)
        }
        .background(Color(Palette.bench200))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
        // A mark, a cut, a put back and a finished trim are each read once.
        .onChange(of: timeline.said?.number) {
            if let said = timeline.said { AccessibilityNotification.Announcement(said.speech.text).post() }
        }
    }
}

/// Play, the timecode, one line about what is selected, then what ⌫ does with it, Add zoom and
/// Cut.
private struct TimelineBar: View {
    let model: EditorModel
    let timeline: TimelineModel

    var body: some View {
        let readout = timeline.readout
        HStack(spacing: 14) {
            // Play and the time keep their places when there is nothing to play, so the bar
            // does not change shape for a recording whose movie is missing.
            let playback = model.playback
            let isPlaying = playback?.isPlaying ?? false
            let spoken = (
                at: PreviewPlayback.spoken(playback?.playhead ?? .zero),
                of: PreviewPlayback.spoken(timeline.film.finished)
            )
            Button {
                playback?.togglePlay(clock: CACurrentMediaTime())
            } label: {
                PlayIcon(isPlaying: isPlaying)
            }
            .buttonStyle(PlayButtonStyle())
            .disabled(playback == nil || !model.canPlay)
            .help(isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(isPlaying ? "Pause" : "Play")

            // Not read as it runs: VoiceOver gets the time when it asks.
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                Text(timeline.timecode)
                    .textStyle(Typography.timecode)
                    .foregroundStyle(Color(Palette.text))
                    .frame(minWidth: 76, alignment: .leading)
                Text("/ \(timeline.total)")
                    .textStyle(Typography.mono)
                    .foregroundStyle(Color(Palette.textMuted))
            }
            .fixedSize()
            .accessibilityElement()
            .accessibilityLabel("Time")
            .accessibilityValue("\(spoken.at) of \(spoken.of)")

            Text(readout.text)
                .textStyle(Typography.label)
                .foregroundStyle(Color(readout.isHint ? Palette.textMuted : Palette.text))
                .lineLimit(1)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, alignment: .leading)

            if timeline.canPutBack {
                deleteButton("Put back", action: timeline.putBack)
            } else if timeline.selectedPiece != nil, timeline.takesEdits {
                deleteButton("Delete", action: timeline.deletePiece)
                    .disabled(!timeline.canDeletePiece)
            } else if timeline.canJoin {
                deleteButton("Join", action: timeline.join)
            } else if timeline.canRemoveZoom {
                deleteButton("Remove zoom", action: timeline.removeZoom)
            }

            Button(action: timeline.addZoom) {
                HStack(spacing: Spacing.s2) {
                    AddZoomIcon()
                    Text("Add zoom").textStyle(Typography.label)
                    ShortcutHint(key: "A")
                }
                .padding(.horizontal, Spacing.s3)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            .fixedSize()
            .disabled(!timeline.canAddZoom)
            .help(timeline.addZoomTip)

            Button(action: timeline.cut) {
                HStack(spacing: Spacing.s2) {
                    CutIcon()
                    Text("Cut").textStyle(Typography.label)
                    ShortcutHint(key: "C")
                }
                .padding(.horizontal, Spacing.s3)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            .disabled(!timeline.canCut)
            .help(timeline.cutTip)
        }
        .padding(.horizontal, Spacing.s5)
    }

    /// What ⌫ does with the piece, the line or the zoom that is selected.
    private func deleteButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.s2) {
                Text(title).textStyle(Typography.label)
                ShortcutHint(key: "⌫")
            }
            .padding(.horizontal, Spacing.s3)
        }
        .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
        .help("\(title) (⌫)")
    }
}

/// The key after a Quiet button's label: mono, quieter than the label.
struct ShortcutHint: View {
    let key: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(key)
            .textStyle(Self.style)
            .foregroundStyle(Color(isEnabled ? Palette.textMuted : Palette.bench700))
            .accessibilityHidden(true)
    }

    static let style = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 400)
}

/// Play, or Pause while playing.
struct PlayIcon: View {
    let isPlaying: Bool

    var body: some View {
        Canvas { context, _ in
            let path =
                isPlaying
                ? Path {
                    $0.addRect(CGRect(x: 2, y: 1, width: 3, height: 10))
                    $0.addRect(CGRect(x: 7, y: 1, width: 3, height: 10))
                }
                : Path {
                    $0.addLines([CGPoint(x: 2, y: 1), CGPoint(x: 11, y: 6), CGPoint(x: 2, y: 11)])
                    $0.closeSubpath()
                }
            context.fill(path, with: .foreground)
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

/// The corners of a frame and a plus in it, which is marker yellow while Add zoom is on: the
/// colour of the zooms on their lane.
private struct AddZoomIcon: View {
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            let style = StrokeStyle(lineWidth: 2, lineCap: .square)
            var corners = Path()
            for corner in [
                [(3, 8), (3, 3), (8, 3)], [(16, 3), (21, 3), (21, 8)], [(21, 16), (21, 21), (16, 21)],
                [(8, 21), (3, 21), (3, 16)],
            ] {
                corners.addLines(corner.map { CGPoint(x: $0.0, y: $0.1) })
            }
            context.stroke(corners, with: .foreground, style: style)
            var plus = Path()
            plus.addLines([CGPoint(x: 12, y: 8), CGPoint(x: 12, y: 16)])
            plus.addLines([CGPoint(x: 8, y: 12), CGPoint(x: 16, y: 12)])
            if isEnabled {
                context.stroke(plus, with: .color(Color(Palette.marker)), style: style)
            } else {
                context.stroke(plus, with: .foreground, style: style)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Two pieces of film and the cut between them. The cut is splice red while Cut is on.
private struct CutIcon: View {
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            let style = StrokeStyle(lineWidth: 2, lineCap: .square)
            var film = Path()
            for (x, y, length) in [(3.0, 8.0, 7.0), (3.0, 16.0, 5.0), (14.0, 8.0, 7.0), (16.0, 16.0, 5.0)] {
                film.move(to: CGPoint(x: x, y: y))
                film.addLine(to: CGPoint(x: x + length, y: y))
            }
            context.stroke(film, with: .foreground, style: style)
            var slash = Path()
            slash.move(to: CGPoint(x: 15, y: 3))
            slash.addLine(to: CGPoint(x: 9, y: 21))
            if isEnabled {
                context.stroke(slash, with: .color(Color(Palette.splice)), style: style)
            } else {
                context.stroke(slash, with: .foreground, style: style)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// The one filled button in the timeline: 32 pt square, acetate-800. Disabled, it loses
/// its fill as well as its colour.
struct PlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(Color(isEnabled ? Palette.bench100 : Palette.bench700))
                .frame(width: 32, height: 32)
                .background(isEnabled ? Color(Palette.acetate800) : Color.clear)
                .overlay {
                    if !isEnabled { EdgeBox() }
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
    }
}

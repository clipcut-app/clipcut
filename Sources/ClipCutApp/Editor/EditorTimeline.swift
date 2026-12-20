import ClipCutDesign
import QuartzCore
import SwiftUI

/// The timeline along the bottom of the editor: a bar of controls, with room under it for
/// the ruler and the film.
struct EditorTimeline: View {
    static let barHeight = 44.0

    let model: EditorModel
    let timeline: TimelineModel

    var body: some View {
        VStack(spacing: 0) {
            TimelineBar(model: model, timeline: timeline)
                .frame(height: Self.barHeight)
            // The ruler and the film go here.
            Color.clear
        }
        .background(Color(Palette.bench200))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }
}

/// Play, the timecode, one line about what is selected, then Put back and Cut.
private struct TimelineBar: View {
    let model: EditorModel
    let timeline: TimelineModel

    var body: some View {
        let readout = timeline.readout
        HStack(spacing: 14) {
            if let playback = model.playback {
                Button {
                    playback.togglePlay(clock: CACurrentMediaTime())
                } label: {
                    PlayIcon(isPlaying: playback.isPlaying)
                }
                .buttonStyle(PlayButtonStyle())
                .disabled(!model.canPlay)
                .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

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
                .accessibilityValue(
                    "\(PreviewPlayback.spoken(playback.playhead)) of \(PreviewPlayback.spoken(playback.plan.duration))")
            }

            Text(readout.text)
                .textStyle(Typography.label)
                .foregroundStyle(Color(readout.isHint ? Palette.textMuted : Palette.text))
                .lineLimit(1)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, alignment: .leading)

            if timeline.canPutBack {
                Button(action: timeline.putBack) {
                    Text("Put back").textStyle(Typography.label)
                        .padding(.horizontal, Spacing.s3)
                }
                .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
                .help("Put back")
            }

            Button(action: timeline.cut) {
                HStack(spacing: Spacing.s2) {
                    CutIcon()
                    Text("Cut").textStyle(Typography.label)
                }
                .padding(.horizontal, Spacing.s3)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            .disabled(!timeline.canCut)
            .help(timeline.cutTip)
        }
        .padding(.horizontal, Spacing.s5)
    }
}

/// Play, or Pause while playing.
private struct PlayIcon: View {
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
private struct PlayButtonStyle: ButtonStyle {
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
                    if !isEnabled {
                        Rectangle().strokeBorder(Color(Palette.divider), lineWidth: Strokes.hair)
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
    }
}

import ClipCutCore
import ClipCutDesign
import QuartzCore
import SwiftUI

/// The picture over the whole display, with one strip near the bottom.
struct FullScreenPreviewView: View {
    let model: EditorModel
    let playback: PreviewPlayback
    let timeline: TimelineModel
    let fullScreen: FullScreenPreview
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @FocusState private var isPictureFocused: Bool

    var body: some View {
        let zoom = fullScreen.zoom
        let display = fullScreen.display
        let fit = PreviewFit(
            display: display, housing: fullScreen.housing, savedWidth: playback.plan.width,
            savedHeight: playback.plan.height, scale: displayScale)
        let frame = zoom.zoom.frame(in: fit)
        let place =
            fullScreen.isGrown
            ? FullScreenPreview.Place(frame: frame, stage: CGRect(origin: .zero, size: display)) : fullScreen.home
        ZStack(alignment: .topLeading) {
            Color(Palette.bench000)
                .opacity(fullScreen.isGrown ? 1 : 0)
            PictureInPlace(
                frame: place.frame, stage: place.stage, fit: fit, model: model, playback: playback, zoom: zoom,
                fullScreen: fullScreen, isBorrowed: true, isFocused: isPictureFocused && fullScreen.showsFocus,
                click: model.togglePreview
            )
            .animation(zoom.glides && !reduceMotion ? .clamp() : nil, value: zoom.zoom)
            PreviewTarget(
                seen: fit.seen(of: frame), playback: playback, press: model.togglePreview,
                isFocused: $isPictureFocused, startsFocused: true)
            PreviewStrip(model: model, playback: playback, timeline: timeline, fullScreen: fullScreen)
                .frame(width: min(PreviewStripModel.size.width, max(display.width - 2 * Spacing.s4, 0)))
                .padding(.bottom, PreviewStripModel.bottomMargin(under: fit.frame, in: display))
                .frame(width: display.width, height: display.height, alignment: .bottom)
        }
        .frame(width: display.width, height: display.height, alignment: .topLeading)
        .ignoresSafeArea()
        .focusEffectDisabled()
        .onAppear { fullScreen.appeared() }
        .onChange(of: isVoiceOverOn, initial: true) { _, isOn in fullScreen.strip.hold(.voiceOver, isOn) }
        // What went wrong is said in the editor, where the picture may have no place any more.
        .onChange(of: fullScreen.canGoIn) { _, canStay in
            // Not from here: it takes this view down.
            if !canStay { Task { fullScreen.goBack(atOnce: true) } }
        }
    }
}

/// Play, the time, a line to scrub, the length, the zoom and the way back.
private struct PreviewStrip: View {
    private enum Part { case play, editor }

    let model: EditorModel
    let playback: PreviewPlayback
    let timeline: TimelineModel
    let fullScreen: FullScreenPreview
    @FocusState private var focused: Part?
    @State private var isZoomFocused = false

    var body: some View {
        let strip = fullScreen.strip
        let isPlaying = playback.isPlaying
        HStack(spacing: 14) {
            Button(action: model.togglePreview) { PlayIcon(isPlaying: isPlaying) }
                .buttonStyle(PlayButtonStyle())
                .disabled(!model.canPlay)
                .help(isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
                .focused($focused, equals: .play)
            StripTime(timeline: timeline)
            ScrubLine(timeline: timeline) { strip.hold(.scrubbing, $0) }
                .disabled(!model.canPlay)
            Text(timeline.total)
                .textStyle(Typography.mono)
                .foregroundStyle(Color(Palette.textMuted))
                .fixedSize()
                .accessibilityHidden(true)
            PreviewZoomControl(model: fullScreen.zoom) { isZoomFocused = $0 }
            Button {
                fullScreen.goBack()
            } label: {
                HStack(spacing: Spacing.s2) {
                    Text("Editor").textStyle(Typography.label)
                    ShortcutHint(key: "F")
                }
                .padding(.horizontal, Spacing.s3)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            .fixedSize()
            .focused($focused, equals: .editor)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: PreviewStripModel.size.height)
        .background(Color(Palette.bench300))
        .overlay(alignment: .top) { FloatTopEdge() }
        .clipShape(RoundedRectangle(cornerRadius: Corners.hairline))
        .shadow(
            color: Color(Elevation.float.color).opacity(Elevation.float.opacity), radius: Elevation.float.blur / 2,
            x: Elevation.float.x, y: Elevation.float.y
        )
        // Still there for Tab and the pointer, which show it.
        .opacity(strip.isShown ? 1 : 0)
        .animation(.linear(duration: strip.isShown ? Motion.fade : Motion.hide), value: strip.isShown)
        .onHover { strip.hold(.pointer, $0) }
        .onChange(of: focused != nil || isZoomFocused) { _, isFocused in strip.hold(.focus, isFocused) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview controls")
    }
}

/// Views of their own, so that only they are redrawn as the playhead moves.
private struct StripTime: View {
    let timeline: TimelineModel

    var body: some View {
        Text(timeline.timecode)
            .textStyle(Typography.timecode)
            .foregroundStyle(Color(Palette.text))
            .frame(minWidth: 76, alignment: .leading)
            .fixedSize()
            // The line beside it reads the time.
            .accessibilityHidden(true)
    }
}

/// The finished video as a line, with its splices. A click or a drag moves the playhead.
private struct ScrubLine: View {
    static let height = 32.0

    let timeline: TimelineModel
    let hold: (Bool) -> Void
    @GestureState private var isHeld = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { line in
            let width = line.size.width
            let film = timeline.film
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let rail = CGRect(x: 0, y: size.height / 2 - 1, width: size.width, height: 2)
                    context.fill(Path(rail), with: .color(Color(contrast.edge(Palette.border))))
                }
                ScrubPlace(timeline: timeline)
                Canvas { context, size in
                    guard film.finished > .zero else { return }
                    var splices = Path()
                    for splice in film.splices {
                        let share = CGFloat(film.outputTime(at: splice.position).seconds / film.finished.seconds)
                        let x = (size.width * share).rounded()
                        splices.move(to: CGPoint(x: x + 3, y: size.height / 2 - 10))
                        splices.addLine(to: CGPoint(x: x - 3, y: size.height / 2 + 10))
                    }
                    context.stroke(splices, with: .color(Color(Palette.splice)), lineWidth: 2)
                }
                ScrubHead(timeline: timeline)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isHeld) { _, held, _ in held = true }
                    .onChanged { drag in
                        guard width > 0 else { return }
                        let share = min(max(drag.location.x / width, 0), 1)
                        let time = MediaTime(seconds: film.finished.seconds * share) ?? .zero
                        timeline.movePlayhead(to: film.position(ofOutput: time))
                    })
        }
        .frame(height: Self.height)
        .onChange(of: isHeld) { _, isHeld in hold(isHeld) }
        .accessibilityHidden(true)
        .overlay { SpokenPlayhead(timeline: timeline).allowsHitTesting(false) }
    }
}

/// The line for VoiceOver, as the playhead's slider.
private struct SpokenPlayhead: View {
    let timeline: TimelineModel

    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Playhead")
            .accessibilityValue(timeline.spokenPlayhead)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: timeline.stepPlayhead(seconds: 1)
                case .decrement: timeline.stepPlayhead(seconds: -1)
                @unknown default: break
                }
            }
    }
}

/// What has been played, in the line.
private struct ScrubPlace: View {
    let timeline: TimelineModel

    var body: some View {
        let share = timeline.playedShare
        Canvas { context, size in
            let played = CGRect(x: 0, y: size.height / 2 - 1, width: size.width * share, height: 2)
            context.fill(Path(played), with: .color(Color(Palette.acetate800)))
        }
    }
}

/// The playhead's diamond, as on the timeline.
private struct ScrubHead: View {
    let timeline: TimelineModel

    var body: some View {
        let share = timeline.playedShare
        Canvas { context, size in
            let (x, y) = (6 + (size.width - 12) * share, size.height / 2)
            var head = Path()
            head.addLines([
                CGPoint(x: x, y: y - 6), CGPoint(x: x + 6, y: y), CGPoint(x: x, y: y + 6), CGPoint(x: x - 6, y: y),
            ])
            head.closeSubpath()
            context.fill(head, with: .color(Color(Palette.splice)))
        }
        // Half of it reaches past the line at either end.
        .padding(.horizontal, -6)
    }
}

extension TimelineModel {
    /// How much of the finished video is before the playhead, from 0 to 1. Not a `Double`: Swift
    /// 6.2 can't tell which `-` to use where the two are in one expression.
    fileprivate var playedShare: CGFloat {
        guard film.finished > .zero, let playhead = editor.playback?.playhead else { return 0 }
        return CGFloat(min(max(playhead.seconds / film.finished.seconds, 0), 1))
    }
}

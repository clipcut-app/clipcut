import ClipCutDesign
import QuartzCore
import SwiftUI

/// The editor window's layout: header across the top, preview in the middle, inspector on
/// the right and the timeline along the bottom. Only the preview grows with the window.
struct EditorView: View {
    static let headerHeight = 56.0
    static let inspectorWidth = 320.0
    static let timelineHeight = 250.0

    let model: EditorModel
    let timeline: TimelineModel
    let inspector: InspectorModel
    let chrome: EditorChrome
    let onShowInFinder: () -> Void
    let onShowFolder: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // While an MP4 saves the timeline and inspector dim and take no input, so the file
        // matches what was on screen when Save was pressed. They do the same for a
        // recording whose movie is missing or can't be read.
        let held = !model.takesEdits
        VStack(spacing: 0) {
            EditorHeader(model: model, leadingInset: chrome.leadingInset)
                .frame(height: Self.headerHeight)
                .overlay(alignment: .bottom) { rule(.horizontal) }
            HStack(spacing: 0) {
                PreviewStage(
                    model: model, timeline: timeline, onShowInFinder: onShowInFinder, onShowFolder: onShowFolder)
                InspectorView(inspector: inspector)
                    .animation(Self.dimming) { $0.opacity(held ? contrast.heldOpacity : 1) }
                    .allowsHitTesting(!held)
                    .frame(width: Self.inspectorWidth)
                    .overlay(alignment: .leading) { rule(.vertical) }
            }
            EditorTimeline(model: model, timeline: timeline)
                .animation(Self.dimming) { $0.opacity(held ? contrast.heldOpacity : 1) }
                .allowsHitTesting(!held)
                .frame(height: Self.timelineHeight)
                .overlay(alignment: .top) { rule(.horizontal) }
        }
        .background(Color(Palette.bench100))
        .ignoresSafeArea()
        .focusEffectDisabled()  // EditorButtonStyle draws the design's focus box instead.
    }

    /// Only the opacity: input is held from the first frame.
    private static let dimming = Animation.linear(duration: Motion.fade)

    private func rule(_ axis: Axis) -> some View {
        Rectangle()
            .fill(Color(contrast.edge(Palette.bench500)))
            .frame(
                width: axis == .vertical ? contrast.hairline : nil,
                height: axis == .horizontal ? contrast.hairline : nil)
    }
}

/// Mark, name, length, then Undo, the last saved file and Save MP4 at the far end.
/// In a narrow window the recording's name gives way first, then the saved file's.
private struct EditorHeader: View {
    let model: EditorModel
    let leadingInset: Double

    var body: some View {
        HStack(spacing: Spacing.s4) {
            EditorMark()
                .allowsHitTesting(false)
            WidthLimit(least: 120, most: 360) {
                Text(model.name)
                    .textStyle(Typography.title)
                    .foregroundStyle(Color(Palette.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(-1)
            .allowsHitTesting(false)
            Text(model.lengthReadout)
                .textStyle(Typography.mono)
                .foregroundStyle(Color(Palette.textMuted))
                .accessibilityLabel(model.lengthAccessibilityLabel)
                .fixedSize()
                .allowsHitTesting(false)
            Spacer(minLength: Spacing.s4)
                .layoutPriority(-2)

            // The save row and the question about closing take the chip's place too: a narrow
            // window has no room for both. It comes back when the save ends. Left of Undo, so
            // Undo stays put under the pointer as the chip comes, goes and changes its width.
            if let chip = model.fileChip, !model.saver.isSaving {
                FileChipView(chip: chip, show: model.saver.showLastSaved)
            }

            Button {
                model.undo()
            } label: {
                HStack(spacing: Spacing.s2) {
                    EditorIcon(glyph: .undo)
                    Text("Undo").textStyle(Typography.label)
                }
                .padding(.horizontal, 14)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet))
            .fixedSize()
            .disabled(!model.canUndo)
            .help("Undo (⌘Z)")

            HeaderSavePart(model: model)
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, Spacing.s5)
        .frame(maxHeight: .infinity)
        // Behind the header's parts, so dragging the file chip never moves the window. The
        // mark and the text let the pointer through to it.
        .background { HeaderHandle() }
    }
}

/// The header's far end: Save MP4, the save row, or the question about closing. One fades
/// into the next in place while the room for it goes from one width to the other.
private struct HeaderSavePart: View {
    let model: EditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var room = HeaderRoom()

    private var part: HeaderRoom.Part {
        model.saver.closeQuestion.map { .question($0) } ?? (model.saver.isSaving ? .row : .button)
    }

    var body: some View {
        let saver = model.saver
        let part = part
        ZStack(alignment: .trailing) {
            switch part {
            case .button: placed(saveButton, as: part)
            // What it shows is handed over, so a row on its way out stays as it was.
            case .row:
                placed(SaveRow(fraction: fraction, canStop: saver.canStop, stop: model.stopSaving), as: part)
            case .question(let question):
                placed(CloseWhileSavingRow(saver: saver, question: question), as: part)
            }
        }
        .animation(.clamp(), value: part)
        .frame(width: room.width, alignment: .trailing)
        // As tall as the header, so that only the sides cut off what fades: the row without Stop
        // is lower than the question it follows.
        .frame(maxHeight: .infinity)
        // Nothing fades over Undo as it slides past. The focus box reaches outside a button.
        .clipShape(Rectangle().inset(by: -(Strokes.focus + Strokes.focusOffset)))
        // A part that comes back while it is still fading out is not laid out again.
        .onChange(of: part) { changeRoom { $0.show(layout(of: part)) } }
    }

    /// Each part takes no width of its own and reaches left from the header's end, so one that
    /// fades out keeps its place there. Until the first has been measured it takes its width.
    private func placed(_ view: some View, as part: HeaderRoom.Part) -> some View {
        view
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { [layout = layout(of: part)] width in
                changeRoom { $0.measured(width, for: layout, shown: self.part) }
            }
            .frame(width: room.width == nil ? nil : 0, alignment: .trailing)
            .id(part)
            // Only the fade is animated. The part itself would slide as the room for it changes.
            .transaction { $0.animation = nil }
            .transition(FadeInPlace())
    }

    private func layout(of part: HeaderRoom.Part) -> HeaderRoom.Layout {
        HeaderRoom.Layout(part: part, hasStop: part == .row && model.saver.canStop)
    }

    private func changeRoom(_ change: (inout HeaderRoom) -> Bool) {
        var next = room
        let slides = change(&next)
        let force = ProcessInfo.processInfo.environment["TRIAL_MOTION"] != nil
        print("room \(room.width ?? -1) to \(next.width ?? -1), slides \(slides), \(part), stop \(model.saver.canStop)")
        withAnimation(slides && (force || !reduceMotion) ? .clamp() : nil) { room = next }
    }

    private var fraction: Double {
        if case .saving(_, let fraction) = model.saver.state { fraction } else { 1 }
    }

    private var saveButton: some View {
        Button(action: model.saveMP4) {
            HStack(spacing: 10) {
                EditorIcon(glyph: .save)
                Text("Save MP4").textStyle(Typography.bodyStrong)
                Text("⌘S").textStyle(Self.shortcut)
            }
            .padding(.horizontal, Spacing.s4)
        }
        .buttonStyle(EditorButtonStyle(kind: .primary))
        .disabled(!model.canSave)
        .help("Save MP4 (⌘S)")
    }

    /// Shortcuts after a button's label: mono, 11 pt.
    private static let shortcut = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
}

/// The stage the finished frame sits on, with one line of readout under it. The frame
/// itself is drawn by the preview (#20).
private struct PreviewStage: View {
    let model: EditorModel
    let timeline: TimelineModel
    let onShowInFinder: () -> Void
    let onShowFolder: () -> Void
    /// What is under the frame, as tall as it is drawn: a wrapped status line or a second
    /// one grows it, and the frame moves up to stay clear of it.
    @State private var rowHeight = 30.0

    static let cantPlay = "ClipCut can't play the recording in this project."
    private var cannotPlay: Bool { model.isMovieUnreadable || model.hasPreviewFailed }

    var body: some View {
        ZStack {
            Color(Palette.bench000)
            if model.isMediaMissing || cannotPlay {
                VStack(spacing: Spacing.s4) {
                    Text(
                        model.isMediaMissing
                            ? "The recording file is missing from this project."
                            : Self.cantPlay
                    )
                    .textStyle(Typography.body)
                    .foregroundStyle(Color(Palette.text))
                    Button(action: onShowInFinder) {
                        Text("Show in Finder").textStyle(Typography.label).padding(.horizontal, 14)
                    }
                    .buttonStyle(EditorButtonStyle(kind: .quiet))
                }
            } else if let playback = model.playback {
                PreviewFrame(
                    model: model, playback: playback, bottomMargin: rowHeight + Spacing.s4 + Spacing.s2
                )
                .id(model.previewFailures)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Under the frame: what saving writes at the left, the status line at the right.
        .overlay(alignment: .bottom) {
            VStack(alignment: .trailing, spacing: Spacing.s2) {
                // Over the row, so Try again stays where it is as this comes and goes. As
                // tall with a button as without one.
                if let status = timeline.statusOfSave {
                    line(status).frame(minHeight: 30)
                }
                HStack(alignment: .center, spacing: Spacing.s4) {
                    if model.canEdit, let playback = model.playback {
                        Text(playback.readout)
                            .textStyle(Typography.mono)
                            .foregroundStyle(Color(Palette.textMuted))
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                    if let status = timeline.status { line(status) }
                }
                .frame(minHeight: 30)
            }
            .onGeometryChange(for: Double.self) {
                $0.size.height
            } action: {
                rowHeight = $0
            }
            .padding(.horizontal, Spacing.s6)
            .padding(.bottom, Spacing.s4)
        }
        .onChange(of: cannotPlay) { _, cannotPlay in
            if cannotPlay { Self.announce(Self.cantPlay) }
        }
        .onChange(of: model.playback?.isPlaying) { _, isPlaying in
            if isPlaying == true { model.openPreviewAgain() }
        }
        .onChange(of: timeline.cutLeavesTooLittle) { _, refused in
            if refused, timeline.status == .tooLittleLeft {
                AccessibilityNotification.Announcement(EditorStatus.tooLittleLeft.text).post()
            }
        }
        .onAppear {
            guard let status = model.cutShort else { return }
            Self.announce(status.spoken)
        }
        // Status messages are read when they appear.
        .onChange(of: model.statusNews) {
            guard let status = model.status else { return }
            var text = AttributedString(status.text)
            // Save MP4 can apply an edit that can't be kept. What it says answers the press,
            // so this waits until that has been read. After Try again this is the answer.
            if timeline.statusOfSave != nil, !model.isNewsOfRetry {
                text.accessibilitySpeechAnnouncementPriority = .low
            }
            AccessibilityNotification.Announcement(text).post()
        }
        .onChange(of: model.saver.status) { before, status in
            guard let status else { return }
            // The folder it saves to can change once, as the save begins.
            if case .saving = status, case .saving = before { return }
            // The row says it is saving; the line says where once the save has ended.
            let text = if case .saving = status { "Saving MP4" } else { status.text }
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private func line(_ status: EditorStatus) -> StatusLine {
        StatusLine(status: status, retry: { Task { await model.retrySaving() } }, showFolder: onShowFolder)
    }

    /// Has VoiceOver read `text`, not lost to what it reads of a new window itself.
    private static func announce(_ text: String) {
        var text = AttributedString(text)
        text.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(text).post()
    }
}

/// One status message, with Try again while edits can't be saved.
private struct StatusLine: View {
    let status: EditorStatus
    let retry: () -> Void
    let showFolder: () -> Void

    var body: some View {
        let sentence = Self.sentence(of: status)
        HStack(spacing: Spacing.s3) {
            Text(sentence.text)
                .textStyle(Typography.label)
                .foregroundStyle(Color(Palette.text))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .help(sentence.tooltip ?? "")
                .accessibilityLabel(status.spoken)
            if case .editsNotKept = status {
                Button(action: retry) {
                    Text("Try again").textStyle(Typography.label).padding(.horizontal, Spacing.s3)
                }
                .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            }
            if status.showsInFinder {
                Button(action: showFolder) {
                    Text("Show in Finder").textStyle(Typography.label).padding(.horizontal, Spacing.s3)
                }
                .buttonStyle(EditorButtonStyle(kind: .quiet, height: 30))
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Room for two lines in the smallest window, where a long sentence wraps.
    static func sentence(of status: EditorStatus) -> FittedSentence {
        FittedSentence(status.sentence(naming:), in: 760, style: Typography.label)
    }
}

/// A cross-fade in which what goes takes no more clicks and keys: they are for what comes.
private struct FadeInPlace: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .allowsHitTesting(phase != .didDisappear)
            .environment(\.isFadingOut, phase == .didDisappear)
    }
}

extension EnvironmentValues {
    /// Buttons on their way out give up their keys, and look as they did.
    @Entry fileprivate var isFadingOut = false
}

/// Save MP4 while it saves: a ruler that fills as frames are written, the share done, and
/// Stop. Once the file starts to move into place it can't be stopped, so Stop goes.
private struct SaveRow: View {
    /// The share done, from 0 to 1.
    let fraction: Double
    let canStop: Bool
    let stop: () -> Void
    @State private var quarter = 0
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFadingOut) private var isFadingOut

    var body: some View {
        let percent = Int((fraction * 100).rounded(.down))
        HStack(spacing: Spacing.s3) {
            Canvas { context, size in
                let line = Color(contrast.edge(Palette.bench600))
                context.fill(Path(CGRect(x: 0, y: 10, width: size.width, height: 2)), with: .color(line))
                for tick in 0..<10 {
                    let x = (size.width * Double(tick) / 10).rounded()
                    context.fill(Path(CGRect(x: x, y: 4, width: contrast.hairline, height: 14)), with: .color(line))
                }
                let filled = CGRect(x: 0, y: 8, width: (size.width * fraction).rounded(), height: 6)
                context.fill(Path(filled), with: .color(Color(Palette.acetate800)))
            }
            .frame(width: 160, height: 22)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Saving MP4")
            .accessibilityValue("\(percent) percent")
            Text("\(percent)%")
                .textStyle(Self.percent)
                .foregroundStyle(Color(Palette.text))
                .frame(width: 44, alignment: .trailing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if canStop {
                Button(action: stop) {
                    Text("Stop").textStyle(Typography.label).padding(.horizontal, 14)
                }
                .buttonStyle(EditorButtonStyle(kind: .quiet))
                .keyboardShortcut(isFadingOut ? nil : .cancelAction)
            }
        }
        // VoiceOver hears each quarter as it is passed.
        .onChange(of: percent / 25) { _, now in
            guard now > quarter, now < 4 else { return }
            quarter = now
            AccessibilityNotification.Announcement("\(now * 25) percent").post()
        }
    }

    static let percent = TypeStyle(family: .mono, size: 14, lineHeight: 18, weight: 600)
}

/// Closing the window or quitting while an MP4 saves asks here, in place of the save row.
/// Keep saving, or Keep waiting, is the default.
private struct CloseWhileSavingRow: View {
    let saver: MP4Saver
    let question: MP4Saver.CloseQuestion
    @Environment(\.isFadingOut) private var isFadingOut

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Text(question.text)
                .textStyle(Typography.label)
                .foregroundStyle(Color(Palette.text))
                .allowsHitTesting(false)
            Button(action: saver.confirmClose) {
                Text(question.close).textStyle(Typography.label).padding(.horizontal, 14)
            }
            .buttonStyle(EditorButtonStyle(kind: .quiet))
            Button(action: saver.keepSaving) {
                Text(question.keep).textStyle(Typography.bodyStrong).padding(.horizontal, Spacing.s4)
            }
            .buttonStyle(EditorButtonStyle(kind: .primary))
            .keyboardShortcut(isFadingOut ? nil : .defaultAction)
        }
        // Esc is the default answer too. A button can take only one key, so this one has no look,
        // takes no clicks and is not a Tab stop.
        .background {
            Button(question.keep, action: saver.keepSaving)
                .keyboardShortcut(isFadingOut ? nil : .cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
                .focusable(false)
                .accessibilityHidden(true)
        }
        .onAppear { AccessibilityNotification.Announcement(question.text).post() }
    }
}

/// The finished frame, drawn by the shared renderer, in its place on the stage.
private struct PreviewFrame: View {
    let model: EditorModel
    let playback: PreviewPlayback
    let bottomMargin: Double
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { stage in
            let frame = PreviewFit.frame(
                stage: stage.size, savedWidth: playback.plan.width, savedHeight: playback.plan.height,
                scale: displayScale, bottomMargin: bottomMargin)
            PreviewSurface(model: model, playback: playback)
                .frame(width: frame.width, height: frame.height)
                // A hair of bench-500 just outside the picture, as wide as the editor's other
                // rules, so a background close to the stage colour still has an edge. The
                // frame sits on whole pixels and the hair is whole points, so it stays sharp.
                .overlay {
                    EdgeBox(color: Palette.bench500).padding(-contrast.hairline)
                }
                .overlay {
                    if isFocused {
                        Rectangle()
                            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                            .padding(-(Strokes.focus + Strokes.focusOffset))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: togglePlay)
                // In the Tab order after Save MP4. Its keys are the window's: Space, the
                // arrows, Home and End reach the preview once nothing else takes them.
                .focusable(interactions: .activate)
                .focused($isFocused)
                .position(x: frame.midX, y: frame.midY)
                .accessibilityElement()
                .accessibilityLabel("Preview")
                .accessibilityValue(playback.accessibilityValue)
                .accessibilityAction(.default, togglePlay)
        }
    }

    private func togglePlay() {
        guard model.canPlay else { return }
        playback.togglePlay(clock: CACurrentMediaTime())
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
                // Kept to the button: by default a colour fills on into the title bar above the header.
                .background(fill.map { Color($0) } ?? Color.clear, ignoresSafeAreaEdges: [])
                .overlay {
                    if kind == .quiet || !isEnabled { EdgeBox() }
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
    }
}

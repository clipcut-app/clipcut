import ClipCutDesign
import SwiftUI

/// What the toolbar becomes while recording: grip, the word RECORDING over the time, Stop,
/// Discard and Hide, or the Discard confirm row. It has the toolbar's body and height; its
/// width fits its parts. What is not a button lets presses through to the `MoveHandle` behind it.
struct RecordingStripView: View {
    let model: RecorderToolbarModel
    let actions: StripActions
    let onMoved: () -> Void

    var body: some View {
        HStack(spacing: Self.groupGap) {
            ZStack {
                MoveHandle(grip: "Move strip", onMoved: onMoved)
                ToolbarIcon(glyph: .grip).allowsHitTesting(false)
            }
            .frame(width: 34, height: 60)
            .padding(.trailing, -Self.groupGap)
            .help("Move strip")

            ZStack(alignment: .leading) {
                if let notice = model.stopNotice {
                    noticeRow(notice).transition(.opacity)
                } else if model.phase == .confirmingDiscard {
                    confirmRow.transition(.opacity)
                } else {
                    stripParts.transition(.opacity)
                }
                // Over both rows, so it stays steady while one fades into the other.
                recordingWord
            }
            .animation(reduceMotion ? nil : Self.crossFade, value: model.phase == .confirmingDiscard)
            .animation(reduceMotion ? nil : Self.crossFade, value: model.stopNotice)
        }
        .padding(.trailing, Self.groupGap)
        .frame(height: ToolbarPlacement.barSize.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ClipCut recording strip")
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// RECORDING, in the place the rows leave for it. Capture still runs while the confirm row
    /// shows, so it stays there too. It goes at Stop, and its place stays.
    private var recordingWord: some View {
        VStack(alignment: .leading, spacing: Self.lineGap) {
            Self.word.opacity(model.saysRecording ? 1 : 0)
                // At once, also when Stop ends the confirm row and that fades out.
                .animation(nil, value: model.saysRecording)
            // The lines the row that shows has under it.
            ForEach(Array(linesUnderWord.enumerated()), id: \.offset) {
                Text(" ").textStyle($0.element).oneLine()
            }
        }
        .allowsHitTesting(false)
        // The time is read as "Recording, 4 minutes".
        .accessibilityHidden(true)
    }

    private var linesUnderWord: [TypeStyle] {
        let hasLineUnderTime = model.phase != .confirmingDiscard && lineUnderTime != nil
        return [Typography.timecodeLarge] + (hasLineUnderTime ? [Typography.label] : [])
    }

    private static var word: some View {
        Text("Recording").textStyle(Typography.edge).foregroundStyle(Color(Palette.splice)).oneLine()
    }

    /// Lines with room over them for the word.
    private func underWord(@ViewBuilder _ lines: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Self.lineGap) {
            Self.word.hidden()
            lines()
        }
    }

    private var stripParts: some View {
        HStack(spacing: Self.groupGap) {
            time
            GroupRule(height: 44)
            Button(action: actions.stop) {
                HStack(spacing: 10) {
                    ToolbarIcon(glyph: .stop, size: 16)
                    Text("Stop").textStyle(QuietLabel.style)
                    shortcut(.toggleRecording)
                }
                .quietButton(height: 56, isDefault: true)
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
            if model.offersHide {
                // Apart from the others: it acts on the strip, not on the recording.
                GroupRule(height: 44)
                Button(action: actions.hide) {
                    HStack(spacing: 10) {
                        Text("Hide").textStyle(QuietLabel.style)
                        shortcut(.toggleToolbar)
                    }
                    .quietButton(height: 40)
                }
                .toolbarButton(focused: model.keyFocus == .hide)
                .disabled(model.phase != .recording)
                .help("Hide")
            }
        }
    }

    private func shortcut(_ shortcut: ToolbarShortcut) -> some View {
        Text(shortcut.label)
            .textStyle(Typography.tag)
            // Goes dark with the label when the button is off.
            .foregroundStyle(Color(model.phase == .recording ? Palette.textMuted : Palette.bench700))
    }

    /// hh:mm:ss, or Saving… while a slow stop writes the last fragment. With low disk the
    /// time turns marker and says what is free in a line under it.
    private var time: some View {
        let warning = isSaving ? nil : model.diskWarning
        return underWord {
            if isSaving {
                Text(RecordingFlow.saving)
                    .textStyle(Typography.timecodeLarge)
                    .foregroundStyle(Color(Palette.text))
                    .oneLine()
                    .allowsHitTesting(false)
            } else {
                TimelineView(.periodic(from: model.recordingStartedAt ?? .now, by: 1)) { context in
                    let time = elapsed(at: context.date)
                    Text(Timecode.strip(time))
                        .textStyle(Typography.timecodeLarge)
                        .foregroundStyle(Color(warning == nil ? Palette.text : Palette.marker))
                        .oneLine()
                        // Read on focus only, not every second; the warning comes after the time.
                        .accessibilityLabel(Self.spoken(time, model))
                }
                .allowsHitTesting(false)
            }
            if let lineUnderTime {
                Text(lineUnderTime)
                    .textStyle(Typography.label)
                    .foregroundStyle(Color(Palette.textSecondary))
                    .oneLine()
                    // Read with the time, and announced once when it appears.
                    .accessibilityHidden(true)
                    .movesBar(showing: model.folderNotice?.skipped, onMoved: onMoved)
            }
        }
        // The strip only grows while the line shows: spare width goes after the time,
        // so the buttons stay where they are as the numbers change.
        .frame(maxWidth: warning == nil ? nil : .infinity, alignment: .leading)
    }

    private var isSaving: Bool { model.phase == .stopping(showsSaving: true) }

    /// One line at a time: where the recording goes comes first.
    private var lineUnderTime: String? {
        isSaving ? nil : model.folderNotice?.text ?? model.diskWarning?.sentence
    }

    /// The time as VoiceOver reads it, with everything the line under it has to say.
    static func spoken(_ time: Duration, _ model: RecorderToolbarModel) -> String {
        [Timecode.spoken(time), model.folderNotice?.sentence, model.diskWarning?.sentence].compactMap { $0 }
            .joined(separator: ". ")
    }

    /// Capture stopped by itself: why, in place of the time and buttons, while the editor opens.
    private func noticeRow(_ notice: StopNotice) -> some View {
        let sentence = Self.sentence(of: notice)
        return HStack(spacing: Self.groupGap) {
            Text(sentence.text)
                .textStyle(Typography.body)
                .foregroundStyle(Color(Palette.text))
                .oneLine()
                .accessibilityLabel(notice.sentence)
                .movesBar(showing: sentence.tooltip, onMoved: onMoved)
            if let title = notice.buttonTitle {
                Button(action: actions.showInFinder) {
                    Text(title).textStyle(QuietLabel.style).quietButton(height: 40, isDefault: true)
                }
                .toolbarButton(focused: model.keyFocus == .noticeButton)
            }
        }
    }

    /// The strip is never wider than the toolbar: a long folder gives way, not the button.
    static func sentence(of notice: StopNotice) -> FittedSentence {
        // The grip and the gap at the right end.
        var room = ToolbarPlacement.barSize.width - 34 - groupGap
        if let title = notice.buttonTitle {
            room -= FittedSentence.width(of: title, style: QuietLabel.style) + 32 + groupGap
        }
        return FittedSentence(notice.sentence(naming:), in: room, style: Typography.body)
    }

    /// The most a folder's name takes in the notice.
    static let folderNameRoom: CGFloat = 128

    /// Where a recording goes when its folder can't be used. The folder's own name gives way
    /// past `folderNameRoom`, and where the strip would get wider than the toolbar.
    static func folderNotice(_ skipped: URL, savingTo folder: SaveFolderName) -> FolderNotice {
        func sentence(_ name: String) -> String { "\(name) is not available. Saving to \(folder.full)." }
        let labels: CGFloat =
            FittedSentence.width(of: "Stop", style: QuietLabel.style)
            + FittedSentence.width(of: RecordingShortcut.label, style: Typography.tag)
            + FittedSentence.width(of: "Discard", style: QuietLabel.style)
        // The grip, the rule, the gaps, and what Stop and Discard have round their labels.
        let rest: CGFloat = 34 + 1 + 4 * groupGap + 68 + 32
        let room = ToolbarPlacement.barSize.width - rest - labels
        let whole = SaveFolderName.readable(skipped.lastPathComponent)
        let name = SaveFolderName.cut(whole) {
            FittedSentence.width(of: $0, style: Typography.label) <= folderNameRoom
                && FittedSentence.width(of: sentence($0), style: Typography.label) <= room
        }
        return FolderNotice(text: sentence(name), sentence: sentence(whole), skipped: name == whole ? nil : whole)
    }

    private var confirmRow: some View {
        HStack(spacing: Self.groupGap) {
            underWord {
                // Capture carries on while the row shows, so the time it names keeps counting.
                TimelineView(.periodic(from: model.recordingStartedAt ?? .now, by: 1)) { context in
                    // As tall as the time it stands in for, so the word over it doesn't move.
                    ZStack(alignment: .leading) {
                        Text(" ").textStyle(Typography.timecodeLarge).oneLine().hidden()
                        Text(Timecode.discardQuestion(elapsed(at: context.date)))
                            .textStyle(Typography.label)
                            .foregroundStyle(Color(Palette.text))
                            .oneLine()
                    }
                }
            }
            .allowsHitTesting(false)
            Button(action: actions.keep) {
                Text("Keep").textStyle(QuietLabel.style).quietButton(height: 40, isDefault: true)
            }
            .toolbarButton(focused: model.keyFocus == .keep)
            Button(action: actions.confirmDiscard) {
                Text("Discard")
                    .textStyle(QuietLabel.strong)
                    .foregroundStyle(Color(Palette.spliceInk))
                    .oneLine()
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
    /// Between the word, the time and the line under it.
    private static let lineGap: CGFloat = 4
    /// The confirm row's cross-fade, on the clamp curve like all motion.
    static let crossFade = Animation.timingCurve(
        Motion.clampCurve.x1, Motion.clampCurve.y1, Motion.clampCurve.x2, Motion.clampCurve.y2, duration: Motion.clamp)
}

/// Why a recording goes somewhere else, under the strip's time.
struct FolderNotice: Equatable {
    /// As the strip shows it.
    let text: String
    /// With the folder's whole name, for VoiceOver.
    let sentence: String
    /// That name, for a tooltip, when `text` has it cut.
    let skipped: String?
}

/// The strip's presses, carried out by the controller.
struct StripActions {
    var stop: () -> Void = {}
    var discard: () -> Void = {}
    var hide: () -> Void = {}
    var keep: () -> Void = {}
    var confirmDiscard: () -> Void = {}
    var showInFinder: () -> Void = {}
}

/// Quiet buttons: a 1 pt border edge and acetate-600 text, or acetate-800 for the strip's
/// main action and the confirm row's default.
enum QuietLabel {
    static let style = TypeStyle(family: .sans, size: 13, lineHeight: 18, weight: 500)
    static let strong = TypeStyle(family: .sans, size: 13, lineHeight: 18, weight: 700)
}

extension View {
    fileprivate func quietButton(height: CGFloat, isDefault: Bool = false) -> some View {
        modifier(QuietButtonBody(height: height, isDefault: isDefault))
    }

    /// Keeps every label at full size on its one line, whatever width it is offered. The
    /// strip's width is measured before it is shown, and text laid out in exactly its
    /// measured width can still wrap.
    fileprivate func oneLine() -> some View {
        lineLimit(1).fixedSize()
    }
}

private struct QuietButtonBody: ViewModifier {
    let height: CGFloat
    let isDefault: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .foregroundStyle(
                Color(isEnabled ? (isDefault ? Palette.acetate800 : Palette.acetate600) : Palette.bench700)
            )
            .oneLine()
            .padding(.horizontal, 16)
            .frame(height: height)
            .overlay { EdgeBox() }
            .contentShape(Rectangle())
    }
}

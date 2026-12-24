import AppKit
import ClipCutDesign
import SwiftUI

/// One sentence under the toolbar, with a button only for Screen Recording access.
struct StatusSlipView: View {
    let model: RecorderToolbarModel
    let message: StatusMessage
    let onButton: () -> Void

    var body: some View {
        let sentence = Self.sentence(of: message)
        HStack(spacing: 16) {
            Text(sentence.text)
                .textStyle(Typography.body)
                .foregroundStyle(Color(Palette.text))
                .lineLimit(1)
                .fixedSize()
                .help(sentence.tooltip ?? "")
                .accessibilityLabel(message.sentence)
                .padding(.leading, 16)
                .padding(.trailing, message.buttonTitle == nil ? 16 : 0)
            if let title = message.buttonTitle {
                Button(action: onButton) {
                    Text(title)
                        .textStyle(Typography.bodyStrong)
                        .foregroundStyle(Color(Palette.acetate800))
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .overlay { Rectangle().strokeBorder(Color(Palette.border), lineWidth: Strokes.hair) }
                        .contentShape(Rectangle())
                }
                .toolbarButton(focused: model.keyFocus == .statusButton)
                .padding(.trailing, 8)
            }
        }
        .frame(height: StatusSlipPanel.height)
        .frame(maxWidth: ToolbarPlacement.barSize.width, alignment: .leading)
        .background(Color(Palette.bench300))
        .overlay(alignment: .top) { Color(Elevation.floatTopEdge).frame(height: Strokes.hair) }
        .clipShape(RoundedRectangle(cornerRadius: Corners.hairline))
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
    }

    /// The slip is never wider than the toolbar: a long folder gives way, not the button.
    static func sentence(of message: StatusMessage) -> FittedSentence {
        var room = ToolbarPlacement.barSize.width - 32
        if let title = message.buttonTitle {
            room -= FittedSentence.width(of: title, style: Typography.bodyStrong) + 40
        }
        return FittedSentence(message.sentence(naming:), in: room, style: Typography.body)
    }
}

/// The StatusSlip's own panel. It moves with the toolbar as its child window, is left out
/// of capture, and never takes focus away from the app in front.
final class StatusSlipPanel: NSPanel {
    static let height = ToolbarPlacement.slipHeight

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        sharingType = .none
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

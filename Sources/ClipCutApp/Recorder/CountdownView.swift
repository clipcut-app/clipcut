import AppKit
import ClipCutDesign
import SwiftUI

/// Three leader frames, 3 2 1, in the middle of the display being recorded. The marker box
/// jumps to the current one on the beat; after 1 the whole row shows splice red for one
/// display refresh.
struct CountdownView: View {
    /// The numeral now showing, or nil during the flash.
    let current: Int?

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach([3, 2, 1], id: \.self) { number in
                let isCurrent = number == current
                if current == nil {
                    // The flash: a plain splice row.
                    Color(Palette.splice).frame(width: Self.frameSide, height: Self.frameSide)
                } else {
                    Text("\(number)")
                        .textStyle(Self.numeral)
                        .foregroundStyle(Color(isCurrent ? Palette.text : Palette.bench700))
                        .frame(width: Self.frameSide, height: Self.frameSide)
                        .background(Color(Palette.bench300))
                        .overlay {
                            Rectangle().strokeBorder(
                                Color(isCurrent ? Palette.marker : Palette.divider),
                                lineWidth: isCurrent ? Strokes.mark : Self.edge)
                        }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current.map { "Recording starts in \($0)" } ?? "Recording")
    }

    static let frameSide: CGFloat = 56
    static let gap: CGFloat = 6
    /// Opaque frames with a 2 pt divider edge, so the numerals hold over any desktop.
    static let edge: CGFloat = 2
    /// 22 pt heavy numerals: bench-700 passes at this size and weight (3.7:1).
    static let numeral = TypeStyle(family: .mono, size: 22, lineHeight: 28, weight: 800)
    static let size = CGSize(width: frameSide * 3 + gap * 2, height: frameSide)
}

/// A borderless panel above everything else for the countdown. It takes Esc without
/// making ClipCut the active app, and is left out of the recording.
final class CountdownPanel: NSPanel {
    var onEscape: () -> Void = {}

    init() {
        super.init(
            contentRect: CGRect(origin: .zero, size: CountdownView.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Capture leaves out every ClipCut window; screenshots and sharing leave this out too.
        sharingType = .none
        animationBehavior = .none
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    /// Shows `current` in the middle of `screen`, or the flash when it is nil.
    func show(_ current: Int?, on screen: NSScreen) {
        if let host = contentView as? NSHostingView<CountdownView> {
            host.rootView = CountdownView(current: current)
        } else {
            contentView = NSHostingView(rootView: CountdownView(current: current))
        }
        let size = CountdownView.size
        setFrame(
            CGRect(
                x: (screen.frame.midX - size.width / 2).rounded(), y: (screen.frame.midY - size.height / 2).rounded(),
                width: size.width, height: size.height),
            display: true)
        if !isVisible { makeKeyAndOrderFront(nil) }
    }
}

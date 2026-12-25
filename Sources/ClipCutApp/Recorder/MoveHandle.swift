import AppKit
import SwiftUI

/// A part of the toolbar or the strip that moves it when dragged: the grip, or the space
/// between the buttons. The drag is tracked here rather than by the window server, so only a
/// move the person makes is reported.
struct MoveHandle: NSViewRepresentable {
    /// What VoiceOver calls the grip, the one handle it finds. The grip shows the open hand.
    /// Nil for the space between the buttons.
    var grip: String?
    var toolTip: String?
    let onMoved: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView(grip: grip) }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onMoved = onMoved
        view.toolTip = toolTip
    }

    final class HandleView: NSView {
        let isGrip: Bool
        var onMoved: () -> Void = {}
        /// Where the pointer is, in screen points. Tests replace it.
        var pointer: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
        private var start: (pointer: NSPoint, origin: NSPoint)?

        init(grip: String?) {
            isGrip = grip != nil
            super.init(frame: .zero)
            setAccessibilityElement(isGrip)
            if isGrip {
                setAccessibilityRole(.handle)
                setAccessibilityLabel(grip)
            }
        }

        required init?(coder: NSCoder) { nil }

        // The bar is rarely key when the person reaches for it; the first click drags.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (pointer(), window.frame.origin)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let start else { return }
            let pointer = pointer()
            window.setFrameOrigin(
                NSPoint(
                    x: start.origin.x + pointer.x - start.pointer.x, y: start.origin.y + pointer.y - start.pointer.y))
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            if let start, let window, window.frame.origin != start.origin { onMoved() }
        }

        /// The strip's lines come and go. One that goes during a drag keeps the place it got to.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard newWindow !== window else { return }
            if let start, let window, window.frame.origin != start.origin { onMoved() }
            start = nil
        }

        override func resetCursorRects() {
            if isGrip { addCursorRect(bounds, cursor: .openHand) }
        }
    }
}

extension View {
    /// Words on the bar that let presses through to the handle behind it. Where they are cut
    /// they are a handle themselves, and show the `whole` when the pointer rests on them.
    func movesBar(showing whole: String?, onMoved: @escaping () -> Void) -> some View {
        overlay { if let whole { MoveHandle(toolTip: whole, onMoved: onMoved) } }
            .allowsHitTesting(whole != nil)
    }
}

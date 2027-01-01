import AppKit
import ClipCutDesign

/// What shows around an area while it is recorded: everything else on its display is as dark
/// as in the area picker, with the picker's brackets just outside the area's corners.
struct AreaSurround: Equatable {
    /// A display, in screen points.
    let display: CGRect
    /// The area recorded, in points from the display's bottom-left corner.
    let area: CGRect

    /// The parts of the display outside the area, in the display's points. Each has a window of
    /// its own, so no window of ClipCut's lies over what is recorded.
    var sides: [CGRect] { whole.without(area) }

    /// The display, in its own points.
    private var whole: CGRect { CGRect(origin: .zero, size: display.size) }

    func arms(in side: CGRect) -> SurroundArms { SurroundArms(around: area, in: side, on: whole) }

    /// What each side's window draws.
    var panes: [SurroundPane] {
        sides.map { side in
            SurroundPane(
                frame: side.offsetBy(dx: display.minX, dy: display.minY),
                dark: [CGRect(origin: .zero, size: side.size)], arms: arms(in: side), staysPut: true)
        }
    }
}

extension CGRect {
    /// The parts of this rectangle outside `other`: above it, left, right and below.
    func without(_ other: CGRect) -> [CGRect] {
        let hole = intersection(other)
        guard hole.width > 0, hole.height > 0 else { return [self] }
        return [
            CGRect(x: minX, y: hole.maxY, width: width, height: maxY - hole.maxY),
            CGRect(x: minX, y: hole.minY, width: hole.minX - minX, height: hole.height),
            CGRect(x: hole.maxX, y: hole.minY, width: maxX - hole.maxX, height: hole.height),
            CGRect(x: minX, y: minY, width: width, height: hole.minY - minY),
        ].filter { $0.width > 0 && $0.height > 0 }
    }
}

/// The brackets around a recorded area or window, as far as they are in one rectangle, in that
/// rectangle's own points. An arm past its edge is not drawn, nor is any at a corner off the display.
struct SurroundArms: Equatable {
    /// All of each arm, for the keyline.
    let edges: [CGRect]
    /// What is inside the keyline.
    let fills: [CGRect]

    init(around recorded: CGRect, in rect: CGRect, on display: CGRect) {
        let arms = AreaSelection.bracketArms(around: recorded, on: display)
        let visible = { (rects: [CGRect]) in
            rects.map { $0.intersection(rect) }.filter { $0.width > 0 && $0.height > 0 }
                .map { $0.offsetBy(dx: -rect.minX, dy: -rect.minY) }
        }
        edges = visible(arms)
        fills = visible(arms.map { $0.insetBy(dx: 1, dy: 1) })
    }
}

/// One window of the dark: where it is, and what it draws in its own points.
struct SurroundPane: Equatable {
    /// In screen points.
    let frame: CGRect
    /// The dark parts. None overlaps another, which would be darker there.
    let dark: [CGRect]
    let arms: SurroundArms
    /// Whether it stays in its place on every Space, over full-screen apps and in Mission
    /// Control, as a recorded area does.
    let staysPut: Bool
}

/// Puts the dark and the brackets around an area or a window on screen and takes them off.
@MainActor
final class SurroundController {
    /// Called once the dark has faded out.
    var onGone: () -> Void = {}
    private(set) var panels: [SurroundPanel] = []
    /// What is asked for now: none from the moment it begins to fade out.
    private(set) var shown: [SurroundPane]?
    private var fadeOuts = 0
    /// Tests replace it.
    var reducesMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// On screen, also while it fades out.
    var isOnScreen: Bool { !panels.isEmpty }

    /// Shows `panes` with their brackets in `color`. A window already up for a pane's place only
    /// draws what has changed. The brackets are there at once; the dark fades in, unless it takes
    /// over from a picker.
    func show(_ panes: [SurroundPane], color: DesignColor, fades: Bool) {
        let fadesIn = fades && !reducesMotion()
        let isLeaving = shown == nil
        shown = panes
        let before = panels
        panels = panes.map { pane in
            before.first { $0.isFor(pane) } ?? SurroundPanel(pane)
        }
        for panel in before where !panels.contains(panel) { panel.orderOut(nil) }
        for (panel, pane) in zip(panels, panes) {
            let isNew = !before.contains(panel)
            panel.draw(pane, color)
            // Asked for again while it fades out: back from how dark it still is.
            if isNew || isLeaving { panel.dim(from: fadesIn ? 0 : 1, to: 1) }
            if isNew { panel.orderFrontRegardless() }
        }
        // On screen before the picker goes, so the display is never bright in between.
        if panels != before { CATransaction.flush() }
    }

    /// The brackets go at once and the dark fades out.
    func hide() {
        guard shown != nil else { return }
        shown = nil
        for panel in panels { panel.hideBrackets() }
        guard !panels.isEmpty, !reducesMotion() else { return remove() }
        fadeOuts += 1
        let fadeOut = fadeOuts
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // Not when it was asked for again since.
                guard let self, self.shown == nil, self.fadeOuts == fadeOut else { return }
                self.remove()
            }
        }
        for panel in panels { panel.dim(from: 1, to: 0) }
        CATransaction.commit()
    }

    /// Takes it off at once: another Space is in front, and this stayed on the last one.
    func remove() {
        shown = nil
        for panel in panels { panel.orderOut(nil) }
        panels = []
        onGone()
    }
}

/// One window of the dark. Clicks and scrolls go through it to the app below, it never takes
/// the keyboard, and VoiceOver skips it.
final class SurroundPanel: NSPanel {
    private let dark = CALayer()
    private let brackets = CALayer()
    private let place: (frame: CGRect, staysPut: Bool)
    private var drawn: (pane: SurroundPane, color: DesignColor)?
    private let darkColor: CGColor

    init(_ pane: SurroundPane) {
        place = (pane.frame, pane.staysPut)
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        darkColor = NSColor(Palette.bench100, alpha: AreaPickerView.dim(increaseContrast)).cgColor
        super.init(
            contentRect: pane.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // Over the menu bar and the Dock, under open menus.
        level = .statusBar
        // Around a window it is on that window's Space only, and macOS hides it in Mission Control.
        collectionBehavior =
            pane.staysPut
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle] : [.transient, .ignoresCycle]
        hidesOnDeactivate = false
        // Hiding ClipCut doesn't end the recording.
        canHide = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Capture leaves out every ClipCut window; screenshots and sharing leave this out too.
        sharingType = .none
        animationBehavior = .none
        ignoresMouseEvents = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)

        // Plain colours in layers: a window the size of a display then holds no picture.
        let view = NSView(frame: CGRect(origin: .zero, size: pane.frame.size))
        let root = CALayer()
        root.addSublayer(dark)
        root.addSublayer(brackets)
        view.layer = root
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        contentView = view
        withoutAnimation { dark.frame = view.bounds }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The brackets' colour, or none for no brackets.
    private(set) var bracketColor: DesignColor?
    var isFading: Bool { dark.animation(forKey: "dim") != nil }

    /// Whether it is where `pane` goes, so it can draw that.
    func isFor(_ pane: SurroundPane) -> Bool { place == (pane.frame, pane.staysPut) }

    /// Draws `pane` with its brackets in `color`. A window that is dragged has its dark drawn
    /// again on every frame of the display, so the layers there are moved.
    func draw(_ pane: SurroundPane, _ color: DesignColor) {
        if let drawn, drawn == (pane, color) { return }
        drawn = (pane, color)
        bracketColor = color
        withoutAnimation {
            Self.fill(dark, pane.dark.map { ($0, darkColor) })
            let (keyline, inside) = (NSColor(Palette.markerInk).cgColor, NSColor(color).cgColor)
            Self.fill(brackets, pane.arms.edges.map { ($0, keyline) } + pane.arms.fills.map { ($0, inside) })
        }
    }

    func hideBrackets() {
        drawn = nil
        bracketColor = nil
        withoutAnimation { brackets.sublayers = nil }
    }

    func dim(from start: Float, to end: Float) {
        withoutAnimation { dark.opacity = end }
        guard start != end else { return dark.removeAnimation(forKey: "dim") }
        let fade = CABasicAnimation(keyPath: "opacity")
        // From where a fade still running has got to.
        fade.fromValue = isFading ? dark.presentation()?.opacity ?? start : start
        fade.toValue = end
        fade.duration = Motion.clamp
        fade.timingFunction = .clamp
        dark.add(fade, forKey: "dim")
    }

    /// Gives `parent` one plain layer for each rectangle.
    private static func fill(_ parent: CALayer, _ parts: [(CGRect, CGColor)]) {
        var layers = parent.sublayers ?? []
        while layers.count > parts.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < parts.count {
            let layer = CALayer()
            // Two that meet between pixels would leave a line.
            layer.edgeAntialiasingMask = []
            parent.addSublayer(layer)
            layers.append(layer)
        }
        for (layer, (frame, color)) in zip(layers, parts) {
            layer.frame = frame
            layer.backgroundColor = color
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

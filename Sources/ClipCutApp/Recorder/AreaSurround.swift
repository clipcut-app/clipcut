import AppKit
import ClipCutDesign

/// What shows around an area while it is recorded: everything else on its display is as dark
/// as in the area picker, with the picker's brackets just outside the area's corners.
struct AreaSurround: Equatable {
    /// A display, in screen points.
    let display: CGRect
    /// The area recorded, in points from the display's bottom-left corner.
    let area: CGRect

    /// The parts of the display outside the area, from the top down, in the display's points.
    /// Each has a window of its own, so no window of ClipCut's lies over what is recorded.
    var sides: [CGRect] {
        let (width, height) = (display.width, display.height)
        return [
            CGRect(x: 0, y: area.maxY, width: width, height: height - area.maxY),
            CGRect(x: 0, y: area.minY, width: area.minX, height: area.height),
            CGRect(x: area.maxX, y: area.minY, width: width - area.maxX, height: area.height),
            CGRect(x: 0, y: 0, width: width, height: area.minY),
        ].filter { $0.width > 0 && $0.height > 0 }
    }

    /// The bracket arms within one side, in that side's own points: first all of each arm, for
    /// the keyline, then what is inside it. An arm past the display's edge is not drawn.
    func arms(in side: CGRect) -> (edges: [CGRect], fills: [CGRect]) {
        let arms = AreaSelection.bracketArms(around: area)
        let visible = { (rects: [CGRect]) in
            rects.map { $0.intersection(side) }.filter { $0.width > 0 && $0.height > 0 }
                .map { $0.offsetBy(dx: -side.minX, dy: -side.minY) }
        }
        return (visible(arms), visible(arms.map { $0.insetBy(dx: 1, dy: 1) }))
    }
}

/// Puts an `AreaSurround` on screen and takes it off.
@MainActor
final class AreaSurroundController {
    /// Called once the dark has faded out.
    var onGone: () -> Void = {}
    private(set) var panels: [AreaSurroundPanel] = []
    /// What is asked for now: none from the moment it begins to fade out.
    private(set) var shown: AreaSurround?
    /// What the panels are for, also while they fade out.
    private var placed: AreaSurround?
    private var fadeOuts = 0
    /// Tests replace it.
    var reducesMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// On screen, also while it fades out.
    var isOnScreen: Bool { !panels.isEmpty }

    /// Shows `surround` with its brackets in `color`. What is up already only changes colour.
    /// The brackets are there at once; the dark fades in, unless it takes over from a picker.
    func show(_ surround: AreaSurround, color: DesignColor, fades: Bool) {
        let fadesIn = fades && !reducesMotion()
        let isLeaving = shown == nil
        shown = surround
        if placed == surround {
            for panel in panels {
                panel.color(color)
                // Asked for again while it fades out: back from how dark it still is.
                if isLeaving { panel.dim(from: fadesIn ? 0 : 1, to: 1) }
            }
            return
        }
        for panel in panels { panel.orderOut(nil) }
        placed = surround
        panels = surround.sides.map { AreaSurroundPanel(surround, side: $0) }
        for panel in panels {
            panel.color(color)
            panel.dim(from: fadesIn ? 0 : 1, to: 1)
            panel.orderFrontRegardless()
        }
        // On screen before the picker goes, so the display is never bright in between.
        CATransaction.flush()
    }

    /// The brackets go at once and the dark fades out.
    func hide() {
        guard shown != nil else { return }
        shown = nil
        for panel in panels { panel.color(nil) }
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

    private func remove() {
        for panel in panels { panel.orderOut(nil) }
        panels = []
        placed = nil
        onGone()
    }
}

/// One dark side. Clicks and scrolls go through it to the app below, it never takes the
/// keyboard, and VoiceOver skips it.
final class AreaSurroundPanel: NSPanel {
    private let dark = CALayer()
    private let brackets = CALayer()
    private let arms: (edges: [CGRect], fills: [CGRect])

    init(_ surround: AreaSurround, side: CGRect) {
        arms = surround.arms(in: side)
        super.init(
            contentRect: side.offsetBy(dx: surround.display.minX, dy: surround.display.minY),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // Over the menu bar and the Dock, under open menus.
        level = .statusBar
        // Stationary: what is recorded stays in its place in Mission Control too.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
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
        let view = NSView(frame: CGRect(origin: .zero, size: side.size))
        let root = CALayer()
        root.addSublayer(dark)
        root.addSublayer(brackets)
        view.layer = root
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        contentView = view
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        withoutAnimation {
            dark.frame = view.bounds
            dark.backgroundColor = NSColor(Palette.bench100, alpha: AreaPickerView.dim(increaseContrast)).cgColor
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private(set) var bracketColor: DesignColor?
    var isFading: Bool { dark.animation(forKey: "dim") != nil }

    /// The brackets' colour, or none for no brackets.
    func color(_ color: DesignColor?) {
        bracketColor = color
        withoutAnimation {
            brackets.sublayers = color.map { color in
                arms.edges.map { Self.layer($0, Palette.markerInk) } + arms.fills.map { Self.layer($0, color) }
            }
        }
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

    private static func layer(_ frame: CGRect, _ color: DesignColor) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.backgroundColor = NSColor(color).cgColor
        return layer
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

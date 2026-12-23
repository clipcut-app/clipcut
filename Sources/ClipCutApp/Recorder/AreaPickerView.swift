import AppKit
import ClipCutDesign

/// A borderless panel over one whole display, menu bar and Dock included, where the area
/// is drawn. It takes keys without making ClipCut the active app.
final class AreaPickerPanel: NSPanel {
    convenience init(screen: NSScreen) { self.init(frame: screen.frame) }

    init(frame: CGRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Screenshots and screen sharing leave the picker out, like the toolbar.
        sharingType = .none
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        // A clear part of a window lets clicks through to the app behind unless the window
        // asks for them. The area itself is clear, and pressing in it must move the area,
        // not select text in the window under it.
        ignoresMouseEvents = false
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws the area picker and turns pointer and keys into changes to the selection.
/// Coordinates are the display's points with the origin at the bottom left, the same as
/// `AreaSelection`, since the view fills the display.
final class AreaPickerView: NSView {
    static let hint = "Drag to draw an area, or press an arrow key. Record or Return films it, Esc goes back."

    private(set) var selection: AreaSelection {
        didSet {
            needsDisplay = true
            if selection.area != oldValue.area {
                onAreaChange(selection.area)
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}
    var onAreaChange: (CGRect?) -> Void = { _ in }
    /// How far the dim has faded in, from 0 to 1. Animatable through `animator()`.
    @objc dynamic var dimLevel: CGFloat = 1 {
        didSet { needsDisplay = true }
    }

    private let scale: CGFloat
    private let tagFont = DesignFonts.appKitFont(for: Typography.tag)
    private let hintFont = DesignFonts.appKitFont(for: Typography.label)
    private var dragging = false
    /// The arrow press that made the first area is still held: its repeats don't move the area.
    private var firstPressHeld = false

    init(selection: AreaSelection, scale: CGFloat) {
        self.selection = selection
        self.scale = scale
        super.init(frame: selection.bounds)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Area")
        setAccessibilityHelp(Self.hint)
    }

    required init?(coder: NSCoder) { nil }

    override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "dimLevel" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        selection.press(at: point)
        dragging = true
        if selection.hit(point) == .inside { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        selection.release()
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    /// Shift and Command change the drag as soon as they go down or up.
    override func flagsChanged(with event: NSEvent) {
        guard dragging, let window else { return }
        drag(to: convert(window.mouseLocationOutsideOfEventStream, from: nil), flags: event.modifierFlags)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !dragging else { return }
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !dragging else { return }
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    private func drag(to point: CGPoint, flags: NSEvent.ModifierFlags) {
        selection.drag(to: point, keepRatio: flags.contains(.shift), snap: !flags.contains(.command))
    }

    private func cursor(at point: CGPoint) -> NSCursor {
        switch selection.hit(point) {
        case .outside: .crosshair
        case .inside: .openHand
        case .grip(let grip): .frameResize(position: grip.cursorPosition, directions: .all)
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if let arrow = Self.arrow(for: event.keyCode) {
            guard !dragging else { return }
            if !event.isARepeat { firstPressHeld = selection.area == nil }
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            if firstPressHeld {
                selection.makeFirst()
            } else if flags.contains(.option) {
                selection.resize(arrow, by: step)
            } else {
                selection.nudge(arrow, by: step)
            }
            return
        }
        switch event.keyCode {
        case 53:  // Esc
            onCancel()
        case 36, 76:  // Return, Enter
            if selection.area != nil, !event.isARepeat { onConfirm() }
        default:
            super.keyDown(with: event)
        }
    }

    private static func arrow(for keyCode: UInt16) -> ArrowKey? {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: nil
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        // Outside the area the display is dimmed; inside is left exactly as it will be filmed.
        NSColor(Palette.bench100, alpha: (increaseContrast ? 0.7 : 0.5) * dimLevel).setFill()
        let dim = NSBezierPath(rect: bounds)
        if let area = selection.area {
            dim.appendRect(area)
            dim.windingRule = .evenOdd
        }
        dim.fill()

        guard let area = selection.area else {
            drawHint()
            return
        }
        let hairline: CGFloat = increaseContrast ? Strokes.hairIncreased : Strokes.hair
        for line in selection.snapLines {
            fill(band(for: line, width: hairline + 2), Palette.markerInk)
            fill(band(for: line, width: hairline), Palette.marker)
        }
        drawBrackets(around: area)
        drawTag(for: area)
    }

    /// Four marker brackets in the 6 pt band just outside the area's corners: a 1 pt
    /// marker-ink keyline, 4 pt of marker, another keyline, so they hold over white and over
    /// yellow. A side within the band of the display's edge draws its arms just inside instead.
    private func drawBrackets(around area: CGRect) {
        let band = AreaSelection.bracketBand
        let length = AreaSelection.bracketLength
        let inside = selection.bracketsInside(area)
        // Each corner with the direction pointing into the area.
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: area.minX, y: area.minY), 1, 1), (CGPoint(x: area.maxX, y: area.minY), -1, 1),
            (CGPoint(x: area.minX, y: area.maxY), 1, -1), (CGPoint(x: area.maxX, y: area.maxY), -1, -1),
        ]
        let arms = corners.flatMap { corner, inwardX, inwardY in
            let xInside = inwardX > 0 ? inside.left : inside.right
            let yInside = inwardY > 0 ? inside.bottom : inside.top
            // Where each band starts: at the edge when inside, a band's width out when outside.
            let x0 = xInside ? corner.x : corner.x - inwardX * band
            let y0 = yInside ? corner.y : corner.y - inwardY * band
            return [
                Self.rect(x0, corner.x + inwardX * length, y0, y0 + inwardY * band),
                Self.rect(x0, x0 + inwardX * band, y0, corner.y + inwardY * length),
            ]
        }
        arms.forEach { fill($0, Palette.markerInk) }
        arms.forEach { fill($0.insetBy(dx: 1, dy: 1), Palette.marker) }
    }

    /// The size tag under the bottom-left bracket, above the top-left one near the bottom of
    /// the display, or inside the area when it fills the display's height.
    private func drawTag(for area: CGRect) {
        let text = NSAttributedString(
            string: AreaSelection.tag(for: area.size, scale: scale),
            attributes: [.font: tagFont, .foregroundColor: NSColor(Palette.markerInk), .kern: Typography.tag.tracking])
        let padding = CGSize(width: Spacing.s2, height: Spacing.s1)
        let size = CGSize(
            width: (text.size().width + padding.width * 2).rounded(.up),
            height: Typography.tag.lineHeight + padding.height * 2)
        let tag = selection.tagFrame(for: area, tagSize: size)
        fill(tag, Palette.marker)
        text.draw(at: CGPoint(x: tag.minX + padding.width, y: tag.minY + padding.height + Self.baselineNudge(tagFont)))
    }

    /// With nothing drawn yet, the hint sits on an opaque plate in the middle of the display,
    /// so it reads over any desktop.
    private func drawHint() {
        let text = NSAttributedString(
            string: Self.hint, attributes: [.font: hintFont, .foregroundColor: NSColor(Palette.text)])
        let textSize = text.size()
        let plate = CGRect(
            x: (bounds.midX - textSize.width / 2 - Spacing.s4).rounded(),
            y: (bounds.midY - textSize.height / 2 - Spacing.s3).rounded(),
            width: (textSize.width + Spacing.s4 * 2).rounded(.up),
            height: (textSize.height + Spacing.s3 * 2).rounded(.up))
        fill(plate, Palette.bench300)
        // Increase Contrast moves dividers to acetate-400.
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor(contrast ? Palette.edgeIncreased : Palette.divider).setStroke()
        let edge = NSBezierPath(rect: plate.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = 1
        edge.stroke()
        text.draw(at: CGPoint(x: plate.minX + Spacing.s4, y: plate.minY + Spacing.s3))
    }

    /// A snap hairline across the whole display.
    private func band(for line: SnapLine, width: CGFloat) -> CGRect {
        switch line.axis {
        case .vertical: CGRect(x: line.position - width / 2, y: 0, width: width, height: bounds.height)
        case .horizontal: CGRect(x: 0, y: line.position - width / 2, width: bounds.width, height: width)
        }
    }

    private func fill(_ rect: CGRect, _ color: DesignColor) {
        NSColor(color).setFill()
        rect.fill()
    }

    /// The rectangle between two x and two y values, in either order.
    private static func rect(_ x0: CGFloat, _ x1: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// Centres the font's line box in the style's line height.
    private static func baselineNudge(_ font: NSFont) -> CGFloat {
        ((Typography.tag.lineHeight - (font.ascender - font.descender)) / 2).rounded()
    }

    // MARK: Accessibility

    override func accessibilityValue() -> Any? { selection.accessibilityValue(scale: scale) }

    /// VoiceOver's press makes the first area, as an arrow key does.
    override func accessibilityPerformPress() -> Bool {
        guard selection.area == nil, !dragging else { return false }
        selection.makeFirst()
        return true
    }
}

extension AreaGrip {
    fileprivate var cursorPosition: NSCursor.FrameResizePosition {
        switch self {
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .left: .left
        case .right: .right
        case .bottom: .bottom
        case .top: .top
        }
    }
}

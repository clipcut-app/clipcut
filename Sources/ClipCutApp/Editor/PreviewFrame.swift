import AppKit
import ClipCutDesign
import QuartzCore
import SwiftUI

/// The finished frame, drawn by the shared renderer, in its place on the stage.
struct PreviewFrame: View {
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
    let fullScreen: FullScreenPreview
    let bottomMargin: Double
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { stage in
            let fit = PreviewFit(
                stage: stage.size, savedWidth: playback.plan.width, savedHeight: playback.plan.height,
                scale: displayScale, bottomMargin: bottomMargin)
            let frame = zoom.zoom.frame(in: fit)
            PictureInPlace(
                frame: frame, stage: CGRect(origin: .zero, size: fit.view), fit: fit, model: model, playback: playback,
                zoom: zoom, fullScreen: fullScreen, isBorrowed: false, isFocused: isFocused, click: model.togglePreview
            )
            .animation(zoom.glides && !reduceMotion ? .clamp() : nil, value: zoom.zoom)

            // In the Tab order after Save MP4. Its keys are the window's: Space, the arrows,
            // Home and End reach the preview once nothing else takes them.
            PreviewTarget(
                seen: fit.seen(of: frame), playback: playback, press: model.togglePreview, isFocused: $isFocused)
        }
    }
}

extension EditorModel {
    /// Plays or pauses: a click on the picture, or the button.
    func togglePreview() {
        guard canPlay else { return }
        playback?.togglePlay(clock: CACurrentMediaTime())
    }
}

/// What the keyboard and VoiceOver find in the picture's place. The pointer goes to the picture.
struct PreviewTarget: View {
    let seen: CGRect
    let playback: PreviewPlayback
    let press: () -> Void
    let isFocused: FocusState<Bool>.Binding
    /// The keyboard and VoiceOver start here.
    var startsFocused = false
    @AccessibilityFocusState private var isSpoken: Bool

    var body: some View {
        Color.clear
            .frame(width: seen.width, height: seen.height)
            .focusable(interactions: .activate)
            .focused(isFocused)
            .accessibilityElement()
            .accessibilityLabel("Preview")
            .accessibilityValue(playback.accessibilityValue)
            .accessibilityAction(.default, press)
            .accessibilityFocused($isSpoken)
            .allowsHitTesting(false)
            .position(x: seen.midX, y: seen.midY)
            .onAppear {
                guard startsFocused else { return }
                isFocused.wrappedValue = true
                isSpoken = true
            }
    }
}

/// The picture with its edge and its focus box. Where it is can be animated, so a step of the
/// zoom lays this out again at each refresh and the rest of the stage once.
struct PictureInPlace: View, Animatable {
    var frame: CGRect
    /// What the picture is seen through.
    var stage: CGRect
    let fit: PreviewFit
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
    let fullScreen: FullScreenPreview
    /// It is the editor's picture, here for now.
    let isBorrowed: Bool
    let isFocused: Bool
    let click: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    // SwiftUI may read and set this off the main actor.
    nonisolated var animatableData: AnimatablePair<CGRect.AnimatableData, CGRect.AnimatableData> {
        get { AnimatablePair(frame.animatableData, stage.animatableData) }
        set {
            frame.animatableData = newValue.first
            stage.animatableData = newValue.second
        }
    }

    var body: some View {
        let (frame, view) = (self.frame.offsetBy(dx: -stage.minX, dy: -stage.minY), stage.size)
        let part = frame.intersection(CGRect(origin: .zero, size: view))
        let seen = part.isNull ? CGRect(origin: frame.origin, size: .zero) : part
        ZStack(alignment: .topLeading) {
            PreviewSurface(
                model: model, playback: playback, zoom: zoom, fullScreen: fullScreen, isBorrowed: isBorrowed, fit: fit,
                frame: frame, click: click
            )
            .frame(width: view.width, height: view.height)
            .contentShape(Path(seen))
            .pointerStyle(hand)
            // A hair of bench-500 just outside the picture, as wide as the editor's other
            // rules, so a background close to the stage colour still has an edge. The frame
            // sits on whole pixels and the hair is whole points, so it stays sharp.
            EdgeBox(color: Palette.bench500)
                .padding(-contrast.hairline)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
                // The view ends where the fitted frame can, and the hair is outside that.
                .frame(
                    width: view.width,
                    height: view.height + (frame.maxY > view.height + 0.01 ? 0 : contrast.hairline),
                    alignment: .topLeading
                )
                .clipped()
                .allowsHitTesting(false)
            if isFocused {
                // Round what is seen of the picture, and never off the stage.
                let reach = Strokes.focus + Strokes.focusOffset
                let box = seen.insetBy(dx: -reach, dy: -reach)
                    .intersection(CGRect(x: 0, y: 0, width: view.width, height: view.height + reach))
                Rectangle()
                    .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                    .allowsHitTesting(false)
            }
        }
        .offset(x: stage.minX, y: stage.minY)
    }

    /// An open hand over a picture that can be moved, closed while it is.
    private var hand: PointerStyle? {
        guard zoom.zoom.isZoomed || zoom.movesVideo && !isBorrowed else { return nil }
        return zoom.isDragging ? .grabActive : .grabIdle
    }
}

/// The Metal view that draws the picture, at `frame` in the view it is seen through.
private struct PreviewSurface: NSViewRepresentable {
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
    let fullScreen: FullScreenPreview
    let isBorrowed: Bool
    let fit: PreviewFit
    let frame: CGRect
    let click: () -> Void

    func makeNSView(context: Context) -> PreviewPane {
        if isBorrowed, let home = fullScreen.pane {
            return PreviewPane(picture: home.picture, zoom: zoom, isBorrowed: true)
        }
        let pane = PreviewPane(picture: PreviewLayerView(model: model, playback: playback), zoom: zoom)
        if !isBorrowed { fullScreen.pane = pane }
        return pane
    }

    func updateNSView(_ view: PreviewPane, context: Context) {
        // Reading these here makes SwiftUI call again whenever one changes.
        _ = (model.project, playback.pictureTime, playback.isPlaying, playback.plan)
        view.click = click
        view.show(frame, in: fit)
        view.picture.changed()
    }

    static func dismantleNSView(_ view: PreviewPane, coordinator: ()) {
        if !view.isBorrowed { view.picture.stop() }
    }
}

/// What the picture is seen through. It cuts off what is outside, and takes the pinches,
/// scrolls, drags and clicks on the picture. The full-screen preview has one of its own, which
/// borrows the editor's picture.
final class PreviewPane: NSView {
    let picture: PreviewLayerView
    let isBorrowed: Bool
    private let zoom: PreviewZoomModel
    var click: () -> Void = {}
    /// The room for the picture here, and its place in it. Kept while the picture is elsewhere.
    private(set) var fit: PreviewFit?
    private var lastPlace = CGRect.zero

    init(picture: PreviewLayerView, zoom: PreviewZoomModel, isBorrowed: Bool = false) {
        self.picture = picture
        self.zoom = zoom
        self.isBorrowed = isBorrowed
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(false)
        // One that is borrowed comes once there is a window to show it in.
        if !isBorrowed { take() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isBorrowed, window != nil { take() }
    }

    private var hasPicture: Bool { picture.superview === self }

    /// Brings the picture here, and with it what the zoom goes by.
    func take() {
        guard !hasPicture else { return }
        picture.move(to: self)
        if let fit { show(isBorrowed ? lastPlace : zoom.zoom.frame(in: fit), in: fit) }
        zoom.pointer = { [weak self] in
            guard let self, let window else { return nil }
            let place = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return holds(place) ? place : nil
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Counted from the top, as SwiftUI does.
    override var isFlipped: Bool { true }

    func show(_ frame: CGRect, in fit: PreviewFit) {
        self.fit = fit
        lastPlace = frame
        guard hasPicture else { return }
        zoom.fit = fit
        picture.drawnSize = fit.drawnSize(atWidth: frame.width)
        if picture.frame != frame { picture.frame = frame }
    }

    private func holds(_ place: CGPoint) -> Bool {
        hasPicture && bounds.contains(place) && picture.frame.contains(place)
    }

    private func place(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// The stage beside the picture takes nothing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        holds(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        zoom.pressed(at: place(of: event), recording: isBorrowed ? nil : picture.recordingSize)
    }

    override func mouseDragged(with event: NSEvent) { zoom.dragged(to: place(of: event)) }

    override func mouseUp(with event: NSEvent) {
        // Let go beside the picture, a press is taken back.
        if zoom.released(), holds(place(of: event)) { click() }
    }

    override func magnify(with event: NSEvent) {
        if event.phase.contains(.began) { zoom.pinchBegan() }
        zoom.pinched(event.magnification, at: place(of: event))
    }

    override func scrollWheel(with event: NSEvent) {
        var phase = PreviewZoomModel.ScrollPhase.moved
        if !event.momentumPhase.isEmpty {
            phase = .momentum
        } else if event.phase.isEmpty {
            phase = .wheel
        } else if event.phase.contains(.began) {
            phase = .began
        }
        let isTaken = zoom.scrolled(
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas,
            command: event.modifierFlags.contains(.command), phase: phase, at: place(of: event))
        if !isTaken { super.scrollWheel(with: event) }
    }
}

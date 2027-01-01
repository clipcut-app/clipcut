import AppKit
import ClipCutDesign
import QuartzCore
import SwiftUI

/// The finished frame, drawn by the shared renderer, in its place on the stage.
struct PreviewFrame: View {
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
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
                frame: frame, fit: fit, model: model, playback: playback, zoom: zoom, isFocused: isFocused,
                click: togglePlay
            )
            .animation(zoom.glides && !reduceMotion ? .clamp() : nil, value: zoom.zoom)

            // In the Tab order after Save MP4. Its keys are the window's: Space, the arrows,
            // Home and End reach the preview once nothing else takes them.
            let seen = fit.seen(of: frame)
            Color.clear
                .frame(width: seen.width, height: seen.height)
                .focusable(interactions: .activate)
                .focused($isFocused)
                .accessibilityElement()
                .accessibilityLabel("Preview")
                .accessibilityValue(playback.accessibilityValue)
                .accessibilityAction(.default, togglePlay)
                .allowsHitTesting(false)
                .position(x: seen.midX, y: seen.midY)
        }
    }

    private func togglePlay() {
        guard model.canPlay else { return }
        playback.togglePlay(clock: CACurrentMediaTime())
    }
}

/// The picture with its edge and its focus box. Where it is can be animated, so a step of the
/// zoom lays this out again at each refresh and the rest of the stage once.
private struct PictureInPlace: View, Animatable {
    var frame: CGRect
    let fit: PreviewFit
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
    let isFocused: Bool
    let click: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    // SwiftUI may read and set this off the main actor.
    nonisolated var animatableData: CGRect.AnimatableData {
        get { frame.animatableData }
        set { frame.animatableData = newValue }
    }

    var body: some View {
        let seen = fit.seen(of: frame)
        ZStack(alignment: .topLeading) {
            PreviewSurface(model: model, playback: playback, zoom: zoom, fit: fit, frame: frame, click: click)
                .frame(width: fit.view.width, height: fit.view.height)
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
                    width: fit.view.width,
                    height: fit.view.height + (frame.maxY > fit.view.height + 0.01 ? 0 : contrast.hairline),
                    alignment: .topLeading
                )
                .clipped()
                .allowsHitTesting(false)
            if isFocused {
                // Round what is seen of the picture, and never off the stage.
                let reach = Strokes.focus + Strokes.focusOffset
                let box = seen.insetBy(dx: -reach, dy: -reach)
                    .intersection(CGRect(x: 0, y: 0, width: fit.view.width, height: fit.view.height + reach))
                Rectangle()
                    .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                    .allowsHitTesting(false)
            }
        }
    }

    /// An open hand over a picture that can be moved, closed while it is.
    private var hand: PointerStyle? {
        guard zoom.zoom.isZoomed else { return nil }
        return zoom.isDragging ? .grabActive : .grabIdle
    }
}

/// The Metal view that draws the picture, at `frame` in the view it is seen through.
private struct PreviewSurface: NSViewRepresentable {
    let model: EditorModel
    let playback: PreviewPlayback
    let zoom: PreviewZoomModel
    let fit: PreviewFit
    let frame: CGRect
    let click: () -> Void

    func makeNSView(context: Context) -> PreviewPane {
        PreviewPane(picture: PreviewLayerView(model: model, playback: playback), zoom: zoom)
    }

    func updateNSView(_ view: PreviewPane, context: Context) {
        // Reading these here makes SwiftUI call again whenever one changes.
        _ = (model.project, playback.pictureTime, playback.isPlaying, playback.plan)
        view.click = click
        zoom.fit = fit
        view.show(frame, in: fit)
        view.picture.changed()
    }

    static func dismantleNSView(_ view: PreviewPane, coordinator: ()) {
        view.picture.stop()
    }
}

/// What the picture is seen through. It cuts off what is outside, and takes the pinches,
/// scrolls, drags and clicks on the picture.
final class PreviewPane: NSView {
    let picture: PreviewLayerView
    private let zoom: PreviewZoomModel
    var click: () -> Void = {}

    init(picture: PreviewLayerView, zoom: PreviewZoomModel) {
        self.picture = picture
        self.zoom = zoom
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(picture)
        setAccessibilityElement(false)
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
        picture.drawnSize = fit.drawnSize(atWidth: frame.width)
        if picture.frame != frame { picture.frame = frame }
    }

    private func holds(_ place: CGPoint) -> Bool { bounds.contains(place) && picture.frame.contains(place) }

    private func place(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// The stage beside the picture takes nothing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        holds(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { zoom.pressed(at: place(of: event)) }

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

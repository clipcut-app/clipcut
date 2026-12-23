import AppKit
import ClipCutCore
import ClipCutRender
import CoreVideo
import Metal
import OSLog
import QuartzCore
import SwiftUI

/// Draws recording frames through the shared compositor, the same one Save MP4 uses.
@MainActor
final class PreviewRenderer {
    let compositor: Compositor
    private let textures: CVMetalTextureCache

    /// Makes a renderer once the shader is compiled, which happens off the main actor: the
    /// first editor window since launch would stall for it.
    static func make() async throws -> PreviewRenderer {
        try await compileShader()
        return try PreviewRenderer()
    }

    @concurrent nonisolated private static func compileShader() async throws {
        try Compositor.prepare(for: RenderDevice(), pixelFormat: .bgra8Unorm)
    }

    init() throws {
        let device = try RenderDevice()
        compositor = try Compositor(device: device, pixelFormat: .bgra8Unorm)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device.device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw RenderError.resourceAllocation("a texture cache")
        }
        textures = cache
    }

    /// A texture over a decoded BGRA frame, without copying it. The texture is only valid
    /// while `owner` is alive.
    func texture(for buffer: CVPixelBuffer) -> (texture: any MTLTexture, owner: CVMetalTexture)? {
        var owner: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, textures, buffer, nil, .bgra8Unorm, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0,
            &owner)
        guard status == kCVReturnSuccess, let owner, let texture = CVMetalTextureGetTexture(owner) else { return nil }
        return (texture, owner)
    }

    /// Composes `buffer` as the finished frame at `time` into `target`, and commits.
    /// `cursor` is drawn where the plan has the pointer; there is no default, so no caller
    /// leaves the cursor out by oversight. `present` shows a drawable once the frame is drawn.
    func draw(
        _ buffer: CVPixelBuffer, plan: CompositionPlan, cursor: CursorPicture?, at time: MediaTime,
        into target: any MTLTexture, present drawable: (any MTLDrawable)? = nil
    ) throws -> any MTLCommandBuffer {
        guard let frame = texture(for: buffer) else { throw RenderError.invalidFrame("a frame the GPU can't read") }
        guard let commands = compositor.renderDevice.queue.makeCommandBuffer() else {
            throw RenderError.resourceAllocation("a command buffer")
        }
        try compositor.encode(plan, frame: frame.texture, cursor: cursor, at: time, into: target, on: commands)
        if let drawable { commands.present(drawable) }
        // The frame's texture lives on its decoded buffer: keep both until the GPU is done.
        // Only kept alive here, never used, so it can cross to the GPU's thread.
        nonisolated(unsafe) let owner = frame.owner
        commands.addCompletedHandler { _ in withExtendedLifetime(owner) {} }
        commands.commit()
        return commands
    }
}

/// The preview picture: a Metal layer the size of the frame, redrawn at display refresh.
struct PreviewSurface: NSViewRepresentable {
    let model: EditorModel
    let playback: PreviewPlayback

    func makeNSView(context: Context) -> PreviewLayerView {
        PreviewLayerView(model: model, playback: playback)
    }

    func updateNSView(_ view: PreviewLayerView, context: Context) {
        // Reading these here makes SwiftUI call again whenever one changes.
        _ = (model.project, playback.pictureTime, playback.isPlaying, playback.plan)
        view.changed()
    }

    static func dismantleNSView(_ view: PreviewLayerView, coordinator: ()) {
        view.stop()
    }
}

/// Keeps the movie player in step with the playhead and draws each refresh.
@MainActor
final class PreviewLayerView: NSView {
    private static let log = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "preview")

    /// An error's domain and code only: its description can hold the movie's path.
    private static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) error \(error.code)"
    }

    private let model: EditorModel
    private let playback: PreviewPlayback
    private let metalLayer = CAMetalLayer()
    /// Nil until its shader is compiled, and for good on a Mac where that fails.
    private(set) var renderer: PreviewRenderer?
    /// Whether `renderer` is as it will stay. Nothing is drawn or played before.
    private var isPrepared = false
    private(set) var movie: PreviewMovie?
    private var link: CADisplayLink?
    private var plan: CompositionPlan
    private var planned: Project
    /// The recording's pointer and the cursor's picture, read once in the background when
    /// the recording opens. Nil until then, so opening a project never waits for them.
    private var pointer: PreviewPointer?
    /// The time the paused movie was last asked to show: the playhead, or the edge under
    /// a held trim handle.
    private var shown: MediaTime?
    /// A seek, or a start of play, the movie hasn't finished yet.
    private var waiting = false
    /// The movie was asked to play, and has started.
    private var asked = false
    private var started = false
    private var redraw = PreviewRedraw()

    init(model: EditorModel, playback: PreviewPlayback) {
        self.model = model
        self.playback = playback
        planned = model.project
        plan = CompositionPlan(project: model.project)
        super.init(frame: .zero)
        wantsLayer = true
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        layer = metalLayer
        setAccessibilityElement(false)
        Task { await prepareRenderer() }
        Task { await openMovie() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func prepareRenderer() async {
        do {
            let made = try await PreviewRenderer.make()
            metalLayer.device = made.compositor.renderDevice.device
            renderer = made
        } catch {
            Self.log.error("Could not make the preview's renderer: \(String(describing: error), privacy: .public)")
        }
        isPrepared = true
        loadPointer()
        redraw.invalidate()
        changed()
    }

    private func openMovie() async {
        let movie: PreviewMovie
        do {
            let url = try PreviewMovie.file(model.project.recording.video, in: model.package.currentURL)
            movie = try await PreviewMovie(url: url)
        } catch {
            Self.log.error("Could not open the recording for the preview: \(Self.brief(error), privacy: .public)")
            model.movieCouldNotBeRead()
            return
        }
        self.movie = movie
        movie.frameCameLate = { [weak self] in self?.changed() }
        model.setRecordingFramesPerSecond(movie.framesPerSecond)
        join()
    }

    /// The plan for `planned`, from the pointer read when the recording opened. Until it
    /// is read there is no cursor, and a zoom that follows the pointer stays on the middle.
    private func makePlan() -> CompositionPlan {
        pointer?.plan(for: planned) ?? CompositionPlan(project: planned)
    }

    /// Reads the pointer events and makes the cursor's picture, once, in the background.
    private func loadPointer() {
        guard let renderer, model.project.recording.events != nil else { return }
        let project = model.project
        let package = model.package.currentURL
        // Only used to make the picture, which Metal allows from any thread.
        nonisolated(unsafe) let device = renderer.compositor.renderDevice
        Task { [weak self] in
            // AppKit is read here, on the main actor. Without the arrow no cursor is drawn.
            var read: CursorBitmap?
            do {
                read = try await CursorBitmap.systemArrow()
            } catch {
                Self.log.error("No cursor is drawn in the preview: \(String(describing: error), privacy: .public)")
            }
            let arrow = read
            // Up to 64 MiB to read and check, and a wait for the GPU, so never on the main actor.
            let loaded = await Task.detached(priority: .userInitiated) {
                PreviewPointer.load(project: project, package: package, arrow: arrow, device: device)
            }.value
            guard let self else { return }
            pointer = loaded
            model.pointerDataRead(isEmpty: loaded.isEmpty, hasClicks: loaded.hasClicks)
            plan = makePlan()
            redraw.invalidate()
            changed()
        }
    }

    /// Joins the kept spans again, if they changed, and waits for the frame at the playhead.
    private func join() {
        guard let movie else { return }
        do {
            let joined = try movie.show(planned.timeline, at: playback.pictureTime) { [weak self] in
                self?.waiting = false
                self?.changed()
            }
            if joined {
                shown = playback.pictureTime
                waiting = true
                asked = false
                started = false
            }
        } catch {
            Self.log.error("Could not join the kept spans for the preview: \(Self.brief(error), privacy: .public)")
        }
        changed()
    }

    /// Something the picture depends on changed: start drawing again.
    func changed() {
        if model.project != planned {
            planned = model.project
            plan = makePlan()
            redraw.invalidate()
            join()
            return
        }
        redraw.wake()
        guard isPrepared else { return }
        if link == nil, window != nil {
            let link = displayLink(target: self, selector: #selector(refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        link?.isPaused = false
    }

    func stop() {
        link?.invalidate()
        link = nil
        movie?.pause()
        movie?.letGoOfKeptFrames()
    }

    /// Behind another window nobody scrubs, so the frames kept for it are freed.
    @objc private func windowResignedKey(_ notification: Notification) {
        movie?.letGoOfKeptFrames()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let name = NSWindow.didResignKeyNotification
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResignedKey(_:)), name: name, object: window)
        }
        if window == nil { stop() } else { changed() }
    }

    override func layout() {
        super.layout()
        resize()
    }

    /// Moving to a display of another scale changes the pixel size but not the bounds,
    /// so layout alone would leave the picture drawn for the old display.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }

    private func resize() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        redraw.invalidate()
        changed()
    }

    @objc private func refresh(_ link: CADisplayLink) {
        let hostTime = link.targetTimestamp
        if let movie { keepInStep(movie, at: hostTime) }
        var isNew = false
        if let movie, let frame = movie.frame(forHostTime: hostTime) {
            isNew = frame.time != drawnAt || frame.buffer !== drawn
            if redraw.shouldDraw(isNew: isNew) { draw(frame) }
        }
        // A paused preview with its frame on screen, or with no movie, has nothing more to
        // do until something changes.
        if redraw.refreshed(isNew: isNew, isBusy: playback.isPlaying || waiting) { link.isPaused = true }
    }

    /// Plays, pauses or seeks the movie to match the playhead.
    private func keepInStep(_ movie: PreviewMovie, at hostTime: CFTimeInterval) {
        if playback.isPlaying {
            if !asked {
                asked = true
                started = false
                waiting = true
                movie.play(from: playback.playhead) { [weak self] in
                    self?.started = true
                    self?.waiting = false
                }
            } else if started {
                // The movie stops at its end, which can be a little before the last frame.
                playback.follow(movie.isPlaying ? movie.time(forHostTime: hostTime) : playback.lastFrameTime)
            }
            shown = nil
        } else {
            if asked {
                asked = false
                started = false
                movie.pause()
            }
            if shown != playback.pictureTime {
                shown = playback.pictureTime
                waiting = true
                movie.seek(to: playback.pictureTime) { [weak self] in
                    self?.waiting = false
                    self?.changed()
                }
            }
        }
    }

    private var drawn: CVPixelBuffer?
    private var drawnAt: MediaTime?

    private func draw(_ frame: (buffer: CVPixelBuffer, time: MediaTime)) {
        guard let renderer, metalLayer.drawableSize.width >= 1, metalLayer.drawableSize.height >= 1,
            let drawable = metalLayer.nextDrawable()
        else { return }
        // Composed at the frame's own time, so a zoom always matches the picture under it.
        let time = min(frame.time, playback.lastFrameTime)
        do {
            _ = try renderer.draw(
                frame.buffer, plan: plan, cursor: pointer?.picture, at: time, into: drawable.texture,
                present: drawable)
            drawn = frame.buffer
            drawnAt = frame.time
            redraw.drew()
        } catch {
            Self.log.error("Could not draw the preview: \(Self.brief(error), privacy: .public)")
        }
    }
}

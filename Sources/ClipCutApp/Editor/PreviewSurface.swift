import AppKit
import ClipCutCore
import ClipCutRender
import CoreVideo
import Metal
import OSLog
import QuartzCore

/// Draws recording frames through the shared compositor, the same one Save MP4 uses.
@MainActor
final class PreviewRenderer {
    let compositor: Compositor
    let textures: FrameTextures

    /// Makes a renderer once the shader is compiled, which happens off the main actor: the
    /// first editor window since launch would stall for it. Tests pass their own `compile`.
    static func make(
        compile: @escaping @Sendable () throws -> Void = {
            try Compositor.prepare(for: RenderDevice(), pixelFormat: Compositor.videoPixelFormat)
        }
    ) async throws -> PreviewRenderer {
        try await inBackground(compile)
        return try PreviewRenderer()
    }

    @concurrent nonisolated private static func inBackground(_ work: @Sendable () throws -> Void) async throws {
        try work()
    }

    init() throws {
        let device = try RenderDevice()
        compositor = try Compositor(device: device, pixelFormat: Compositor.videoPixelFormat)
        textures = try FrameTextures(device: device.device)
    }

    /// Composes `buffer` as the finished frame at `time` into `target`, and commits.
    /// `cursor` is drawn where the plan has the pointer; there is no default, so no caller
    /// leaves the cursor out by oversight. `present` shows a drawable once the frame is drawn.
    /// `ended` runs then too, on any thread, with the error if the GPU failed.
    func draw(
        _ buffer: CVPixelBuffer, plan: CompositionPlan, cursor: CursorPicture?, at time: MediaTime,
        into target: any MTLTexture, present drawable: (any MTLDrawable)? = nil,
        ended: @escaping @Sendable ((any Error)?) -> Void = { _ in }
    ) throws -> any MTLCommandBuffer {
        let frame = try textures.texture(for: buffer)
        guard let commands = compositor.renderDevice.queue.makeCommandBuffer() else {
            throw RenderError.resourceAllocation("a command buffer")
        }
        try compositor.encode(plan, frame: frame.texture, cursor: cursor, at: time, into: target, on: commands)
        if let drawable { commands.present(drawable) }
        // The frame's texture lives on its decoded buffer: keep both until the GPU is done.
        // Only kept alive here, never used, so it can cross to the GPU's thread.
        nonisolated(unsafe) let backing = frame.backing
        commands.addCompletedHandler { commands in
            withExtendedLifetime(backing) {}
            ended(commands.error)
        }
        commands.commit()
        return commands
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
    /// Nil until its shader is compiled. Nothing is drawn or played before.
    private(set) var renderer: PreviewRenderer?
    /// Nil until it is open, and while it is opened again.
    private(set) var movie: PreviewMovie?
    private var openedAgain: ContinuousClock.Instant?
    /// Counts the times it was opened again. What the GPU says about a frame from before the
    /// last one is of no interest.
    private var reopenings = 0
    private var drawFailures = DrawFailures()
    private var playStops = PlayStops()
    /// This view has given up. If the window tries again, it makes another one.
    private var hasGivenUp = false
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
    /// The time in the finished video the cursor and the zoom are drawn at.
    private var place: MediaTime = .zero
    private(set) var redraw = PreviewRedraw()
    /// The pixels to draw the frame at. The layer stretches it to the view, so a view that only
    /// grows or moves needs no new frame. Nil for the view's own size.
    var drawnSize: CGSize? {
        didSet { if drawnSize != oldValue { resize() } }
    }
    /// What the next frame is drawn into: the layer's next drawable. Tests give a texture of
    /// their own.
    var nextTarget: @MainActor (CAMetalLayer) -> (texture: any MTLTexture, drawable: (any MTLDrawable)?)? = { layer in
        guard let drawable = layer.nextDrawable() else { return nil }
        return (drawable.texture, drawable)
    }

    /// Tests pass their own `makeRenderer`.
    init(
        model: EditorModel, playback: PreviewPlayback,
        makeRenderer: @escaping @MainActor () async throws -> PreviewRenderer = { try await PreviewRenderer.make() }
    ) {
        self.model = model
        self.playback = playback
        planned = model.project
        plan = CompositionPlan(project: model.project)
        super.init(frame: .zero)
        wantsLayer = true
        metalLayer.pixelFormat = Compositor.videoPixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        layer = metalLayer
        setAccessibilityElement(false)
        loadPointer()
        Task { await prepareRenderer(makeRenderer) }
        Task { await openMovie() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func prepareRenderer(_ make: @MainActor () async throws -> PreviewRenderer) async {
        do {
            let made = try await make()
            metalLayer.device = made.compositor.renderDevice.device
            renderer = made
        } catch {
            Self.log.error("Could not make the preview's renderer: \(String(describing: error), privacy: .public)")
            giveUp()
            model.previewFailed()
            return
        }
        redraw.invalidate()
        changed()
    }

    private func openMovie() async {
        let movie: PreviewMovie
        do {
            movie = try await findMovie()
        } catch {
            Self.log.error("Could not open the recording for the preview: \(Self.brief(error), privacy: .public)")
            giveUp()
            model.movieCouldNotBeRead()
            return
        }
        model.setRecordingFramesPerSecond(movie.framesPerSecond)
        guard !hasGivenUp else { return }
        self.movie = movie
        movie.frameCameLate = { [weak self] in self?.changed() }
        movie.gaveUp = { [weak self, weak movie] error in
            guard let self, let movie, self.movie === movie else { return }
            let reason = error.map { Self.brief($0) } ?? "no error given"
            Self.log.error("The preview's player gave up: \(reason, privacy: .public)")
            openAgain()
        }
        join()
    }

    /// Opens the movie. A package that is renamed meanwhile takes it along, so it is then
    /// looked for where the package is now.
    private func findMovie() async throws -> PreviewMovie {
        var package = model.package.currentURL
        while true {
            do {
                return try await PreviewMovie(url: PreviewMovie.file(model.project.recording.video, in: package))
            } catch {
                let now = model.package.currentURL
                guard now != package else { throw error }
                package = now
            }
        }
    }

    /// The movie can't go on as it is: its player gave up, or its frames can't be joined or
    /// drawn. macOS's video service can stop and start again, so the movie is opened once
    /// more, and plays on if it was playing. If that is no better, the preview says so.
    private func openAgain() {
        movie?.pause()
        movie = nil
        shown = nil
        (waiting, asked, started) = (false, false, false)
        reopenings += 1
        (drawFailures, playStops) = (DrawFailures(), PlayStops())
        let now = ContinuousClock.now
        guard PreviewMovieRules.opensAgain(after: openedAgain, at: now) else {
            giveUp()
            model.previewFailed()
            return
        }
        openedAgain = now
        Task { await openMovie() }
    }

    /// Nothing more is played or drawn. The model is told why after this.
    private func giveUp() {
        hasGivenUp = true
        stop()
        movie = nil
    }

    /// The plan for `planned`, from the pointer read when the recording opened. Until it
    /// is read there is no cursor, and a zoom that follows the pointer stays on the middle.
    private func makePlan() -> CompositionPlan {
        pointer?.plan(for: planned) ?? CompositionPlan(project: planned)
    }

    /// Reads the pointer events and makes the cursor's picture, once, in the background.
    /// It needs the GPU but not the shader, so it doesn't wait for the renderer: the
    /// inspector's cursor and zoom controls wait for this.
    private func loadPointer() {
        guard model.project.recording.events != nil else { return }
        let project = model.project
        let package = model.package
        Task { [weak self] in
            // AppKit is read here, on the main actor. Without the arrow no cursor is drawn.
            var read: CursorBitmap?
            do {
                read = try await CursorBitmap.systemArrow()
            } catch {
                Self.log.error("No cursor is drawn in the preview: \(String(describing: error), privacy: .public)")
            }
            let arrow = read
            // Up to 64 MiB to read and check, and a wait for the GPU, which can have to start
            // first, so never on the main actor.
            let loaded = await Task.detached(priority: .userInitiated) { () -> PreviewPointer? in
                guard let device = try? RenderDevice() else { return nil }
                while true {
                    let url = package.currentURL
                    let loaded = PreviewPointer.load(project: project, package: url, arrow: arrow, device: device)
                    // None are found either when the package is renamed meanwhile.
                    guard loaded.isEmpty, package.currentURL != url else { return loaded }
                }
            }.value
            guard let self, let loaded else { return }
            pointer = loaded
            model.pointerDataRead(isEmpty: loaded.isEmpty, hasClicks: loaded.hasClicks, track: loaded.track)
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
                place = playback.pictureTime
                waiting = true
                asked = false
                started = false
            }
        } catch {
            Self.log.error("Could not join the kept spans for the preview: \(Self.brief(error), privacy: .public)")
            openAgain()
            return
        }
        changed()
    }

    /// Something the picture depends on changed: start drawing again.
    func changed() {
        guard !hasGivenUp else { return }
        if model.project != planned {
            planned = model.project
            plan = makePlan()
            redraw.invalidate()
            join()
            return
        }
        redraw.wake()
        guard renderer != nil else { return }
        if link == nil, window != nil {
            let link = displayLink(target: self, selector: #selector(refresh(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        link?.isPaused = false
    }

    /// Whether each refresh of the display is followed.
    var isRefreshing: Bool { link.map { !$0.isPaused } ?? false }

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

    /// On its way from one window to another.
    private var isMoving = false

    /// Goes to `view`, in this window or another, and plays on. Between two windows it would
    /// stop.
    func move(to view: NSView) {
        isMoving = true
        view.addSubview(self)
        isMoving = false
        guard window != nil else { return }
        // Made again for the window it is in now.
        link?.invalidate()
        link = nil
        changed()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let name = NSWindow.didResignKeyNotification
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResignedKey(_:)), name: name, object: window)
        }
        if isMoving { return }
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
        let size = drawnSize ?? CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard size != metalLayer.drawableSize else { return }
        metalLayer.drawableSize = size
        redraw.invalidate()
        changed()
    }

    @objc private func refresh(_ link: CADisplayLink) {
        let refresh = PreviewRefresh(time: link.targetTimestamp, duration: link.targetTimestamp - link.timestamp)
        if draw(at: refresh) { link.isPaused = true }
    }

    /// Draws what is new or has moved by `refresh`. Returns true once the refreshes can stop.
    func draw(at refresh: PreviewRefresh) -> Bool {
        if let movie { keepInStep(movie, at: refresh.time) }
        var isNew = false
        if let movie, let frame = movie.frame(forHostTime: refresh.time) {
            isNew = frame.time != drawnAt || frame.buffer !== drawn
            // Not the frame's own time: a still screen has one frame for as long as it stays
            // still, while the cursor and the zoom move on.
            if !waiting {
                place = playback.drawingTime(movieAt: started ? movie.time(forHostTime: refresh.time) : nil)
            } else if playback.isPlaying {
                // Play has moved the playhead, as from the end to the start, but not yet the
                // picture. The first one it brings can come before the movie is said to play.
                if isNew, frame.time <= playback.playhead + .milliseconds(1) { place = playback.playhead }
            } else {
                // The frame for the playhead isn't here yet. The cursor and the zoom stay with
                // the one on show.
                place = min(max(movie.shownFor ?? place, frame.time), playback.lastFrameTime)
            }
            draw(frame, isNew: isNew, at: place, for: refresh)
        }
        // A paused preview with its frame on screen, or with no movie, has nothing more to
        // do until something changes.
        let isBusy = playback.isPlaying || waiting || drawFailures.isRecent(at: .now)
        return redraw.refreshed(isNew: isNew, isBusy: isBusy)
    }

    /// Plays, pauses or seeks the movie to match the playhead.
    func keepInStep(_ movie: PreviewMovie, at hostTime: CFTimeInterval) {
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
                if movie.isPlaying {
                    playback.follow(movie.time(forHostTime: hostTime))
                } else if movie.hasEnded {
                    // Its end can be a little before the last frame.
                    playback.follow(playback.lastFrameTime)
                } else if playStops.stopped(at: playback.playhead) {
                    Self.log.error("The preview's player stops at the same place each time")
                    openAgain()
                    return
                } else {
                    // It ran out of frames, and is asked to play on from the playhead. If its
                    // player gave up, `gaveUp` runs in a moment.
                    asked = false
                }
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
                // A frame kept from before is there at once.
                waiting = !movie.seek(to: playback.pictureTime) { [weak self] in
                    self?.waiting = false
                    self?.changed()
                }
            }
        }
    }

    /// How large the recording is in the picture, in points: the rest is padding.
    var recordingSize: CGSize {
        let (width, height) = (playback.plan.width, playback.plan.height)
        let rect = plan.layout(width: width, height: height).recordingRect
        let across = Double(rect.width) / Double(max(width, 1))
        let down = Double(rect.height) / Double(max(height, 1))
        return CGSize(width: Double(frame.width) * across, height: Double(frame.height) * down)
    }

    private var drawn: CVPixelBuffer?
    private var drawnAt: MediaTime?

    private func draw(
        _ frame: (buffer: CVPixelBuffer, time: MediaTime), isNew: Bool, at time: MediaTime, for refresh: PreviewRefresh
    ) {
        let size = metalLayer.drawableSize
        guard let renderer, size.width >= 1, size.height >= 1 else { return }
        let motion = PreviewMotion(
            view: plan.view(atOutput: time),
            cursor: pointer?.picture.flatMap {
                plan.cursorFrame(
                    atOutput: time, width: Int(size.width), height: Int(size.height), metrics: $0.metrics)
            })
        let rate = playback.isPlaying ? playback.plan.framesPerSecond : nil
        guard redraw.shouldDraw(isNew: isNew, motion: motion, at: refresh, framesPerSecond: rate),
            let target = nextTarget(metalLayer)
        else { return }
        let (wasFailing, opening) = (hasFailedToDraw, reopenings)
        do {
            _ = try renderer.draw(
                frame.buffer, plan: plan, cursor: pointer?.picture, at: time, into: target.texture,
                present: target.drawable
            ) { [weak self] error in
                // Nothing to say about most frames, so the main actor isn't asked for them.
                guard error != nil || wasFailing else { return }
                Task { @MainActor [weak self] in self?.drawingEnded(error, opening) }
            }
            drawn = frame.buffer
            drawnAt = frame.time
            redraw.drew(motion, at: refresh)
        } catch {
            drawingEnded(error, opening)
        }
    }

    /// The last frame could not be drawn.
    private var hasFailedToDraw = false

    /// A frame is drawn, or could not be: then it is drawn again at the next refresh. Its
    /// `opening` is what `reopenings` was.
    private func drawingEnded(_ error: (any Error)?, _ opening: Int) {
        guard opening == reopenings else { return }
        let hadFailed = hasFailedToDraw
        hasFailedToDraw = error != nil
        guard let error else {
            drawFailures.drew()
            return
        }
        if !hadFailed {
            Self.log.error("Could not draw the preview: \(Self.brief(error), privacy: .public)")
        }
        redraw.invalidate()
        if drawFailures.failed(at: .now) { openAgain() } else { changed() }
    }
}

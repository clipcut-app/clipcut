import AVFoundation
import ClipCutCore
import ClipCutRender
import CoreVideo
import Foundation
import Metal
import os

public struct ExportProgress: Hashable, Sendable {
    public var framesDone: Int
    public var frameCount: Int
    /// The video is complete and is being moved into place. That is not stopped, and takes
    /// as long as the disk needs.
    public var isMovingIntoPlace: Bool

    /// From 0 to 1.
    public var fraction: Double { frameCount > 0 ? Double(framesDone) / Double(frameCount) : 1 }

    public init(framesDone: Int, frameCount: Int, isMovingIntoPlace: Bool = false) {
        self.framesDone = framesDone
        self.frameCount = frameCount
        self.isMovingIntoPlace = isMovingIntoPlace
    }
}

/// The file an export saved.
public struct ExportResult: Hashable, Sendable {
    /// Where the file is, in the destination folder as it is named now.
    public var url: URL
    /// The file's name. It ends in a number when the name asked for was taken and the
    /// settings allow one.
    public var fileName: String
    /// In pixels.
    public var width: Int
    public var height: Int
    public var framesPerSecond: Int
    public var frameCount: Int
    /// The timeline's output duration. The file is this long to within one frame.
    public var duration: MediaTime
    public var bytes: Int
}

/// Saves a project as an MP4: H.264 video, no sound.
///
/// Every frame is drawn by `Compositor`, the renderer the preview uses, straight into the
/// encoder's buffer. The file is written under a hidden name and moved to its real name
/// when it is complete, so a failed or cancelled export leaves nothing, and an export
/// never replaces a file.
public enum Exporter {
    /// What an export of `project` would write, without writing it: for showing the saved
    /// size and checking free space first. Reads the recording's frame rate from its movie.
    public static func plan(
        _ project: Project, in package: URL, settings: ExportSettings = ExportSettings()
    ) async throws(ExportError) -> ExportPlan {
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalidProject(issues) }
        let movie = try await RecordingMovie.open(project, in: package)
        return try ExportPlan(project: project, recordingFramesPerSecond: movie.framesPerSecond, settings: settings)
    }

    /// Exports `project` to `name.mp4` in `folder`, or to `name-2.mp4` and so on if that
    /// name is taken.
    ///
    /// Cancel the task to stop: the export then throws `ExportError.cancelled` and leaves
    /// no file, unless the video was already complete and only being moved into place,
    /// which is not stopped. The project is a value, so edits made while the export runs
    /// do not reach it.
    ///
    /// An export that completes no frame for a minute, because this Mac's decoder or
    /// encoder has stopped answering, throws `ExportError.stalled` and leaves no file. A
    /// folder whose disk does not answer is as good as missing: that throws
    /// `ExportError.destinationUnavailable`. If the disk stops later, the unfinished file is
    /// removed once it answers, if ClipCut is still running.
    ///
    /// - Parameters:
    ///   - package: Where the project's package is now. Its movie is read from here.
    ///   - folder: An existing folder to save into.
    ///   - name: The file's name without `.mp4`.
    ///   - progress: Called from the export's own thread about once for each percent done,
    ///     and once more when the complete file starts to move into place.
    ///     It must return at once: the export does not go on until it has, and time spent
    ///     in it counts as time without a frame.
    public static func export(
        _ project: Project, in package: URL, toFolder folder: URL, name: String,
        settings: ExportSettings = ExportSettings(), progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async throws(ExportError) -> ExportResult {
        try await export(
            project, in: package, toFolder: folder, name: name, settings: settings, limits: ExportPulse.Limits(),
            progress: progress)
    }

    /// The export, with its limits, the call that opens the folder, the one that asks the
    /// writer to complete the file and the pictures it draws from, which tests replace.
    static func export(
        _ project: Project, in package: URL, toFolder folder: URL, name: String,
        settings: ExportSettings = ExportSettings(), limits: ExportPulse.Limits,
        open: @escaping OutputFile.Opening = { folder, name, numbers throws(ExportError) in
            try OutputFile(in: folder, name: name, numbersTakenNames: numbers)
        },
        finish: @escaping @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void = {
            $0.finishWriting(completionHandler: $1)
        },
        pictures: ExportPictures = ExportPictures(),
        progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async throws(ExportError) -> ExportResult {
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalidProject(issues) }
        guard OutputFile.isValid(name) else { throw .invalidFileName }
        let movie = try await RecordingMovie.open(project, in: package)
        let plan = try ExportPlan(
            project: project, recordingFramesPerSecond: movie.framesPerSecond, settings: settings)
        let file = try await OutputFile.opened(within: limits.opening) { () throws(ExportError) in
            let file = try open(folder, name, settings.numbersTakenNames)
            file.removeLeftoversSoon()
            return file
        }
        let session = ExportSession()
        let ended = await ExportPulse.watch(limits) { pulse -> Result<ExportResult, ExportError> in
            do throws(ExportError) {
                return .success(
                    try await session.run(
                        project: project, package: package, movie: movie, plan: plan, file: file, pulse: pulse,
                        finish: finish, pictures: pictures, savesWithoutArrow: settings.savesWithoutArrow,
                        progress: progress))
            } catch {
                return .failure(error)
            }
        }
        guard let ended else {
            // The session is stuck in a call that may never return, and is left there with
            // its writer, which cannot be cancelled from here: that call waits as well.
            // The file loses its name now, but its space on the disk is only free when the
            // session goes on or the app quits. If the session goes on, the pulse and its
            // cancelled task tell it to stop, and it saves nothing. It may be the disk that
            // does not answer, so removing the file is not waited for without end either.
            await file.discard(within: limits.removing)
            if Task.isCancelled { throw .cancelled }
            throw .stalled
        }
        // A session can learn that it was given up before the watch says so.
        if ended == .failure(.stalled), Task.isCancelled { throw .cancelled }
        return try ended.get()
    }

    /// Removes the unfinished files that crashed exports left in a folder. Every export into
    /// the folder does so in the background: call this before one that has no room, and
    /// look again. Returns after `limit` at the latest, however slow the drive is.
    public static func removeLeftovers(in folder: URL, limit: Duration = .seconds(3)) async {
        await OutputFile.removeLeftovers(in: folder, limit: limit)
    }

    /// The recording's pointer events, as export reads them. The editor's preview reads
    /// them through this too, so the saved video and the preview follow the same pointer.
    ///
    /// The events file is named by the project, a file anyone could have written, so its
    /// path may not leave the package, also through a link. A project that names no events
    /// file, or one whose file is outside the package, missing or unreadable, has no
    /// events: nothing is thrown, no cursor is drawn, and a zoom that follows the pointer
    /// stays on the middle of the picture, as `CompositionPlan` draws it without events.
    ///
    /// This reads and checks a file of up to `InputEventLog.maxSize` bytes. Call it once
    /// for a recording and keep the result, and never call it on the main actor.
    ///
    /// - Parameter package: Where the project's package is now.
    public static func loadPointerEvents(of project: Project, in package: URL) -> [InputEvent] {
        guard let path = project.recording.events else { return [] }
        do {
            return try InputEventLog.load(ProjectFile.resolve(path, in: package))
        } catch {
            // What went wrong can hold a path or a line of the file, so it stays private.
            exportLog.error("The pointer events could not be read: \(String(describing: error), privacy: .private)")
            return []
        }
    }
}

/// The pictures an export draws from, on their way to the GPU.
struct ExportPictures: Sendable {
    var arrow: @Sendable () async throws -> CursorBitmap = {
        try await CursorBitmap.systemArrow()
    }
    /// Called with each frame of the recording that is about to be drawn.
    var recorded: @Sendable (FrameReader.Frame) -> FrameReader.Frame = { $0 }
    /// Called with each buffer the GPU has drawn a frame into, and the frame's number.
    var drawn: @Sendable (Int, CVPixelBuffer) -> Void = { _, _ in }
    var cursor: @Sendable (CursorBitmap, RenderDevice) throws -> CursorPicture = { try CursorPicture($0, device: $1) }
}

private let exportLog = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "export")

/// One export's drawing and encoding.
///
/// Decoding, waiting for the GPU and handing frames to the encoder all block, so a session
/// runs on a queue of its own and never holds up the threads shared by every other task.
/// It notes each frame on `pulse`, and stops when the pulse says nobody is waiting any more.
actor ExportSession {
    private let queue = DispatchSerialQueue(label: "io.github.clipcut-app.export", qos: .userInitiated)

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func run(
        project: Project, package: URL, movie: RecordingMovie, plan: ExportPlan, file: OutputFile,
        pulse: ExportPulse, finish: @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void,
        pictures: ExportPictures, savesWithoutArrow: Bool, progress: (@Sendable (ExportProgress) -> Void)?
    ) async throws(ExportError) -> ExportResult {
        var encoder: Encoder?
        do throws(ExportError) {
            let times = ExportTimes()
            var start = ContinuousClock.now
            var stage = try await makeStage(
                project: project, package: package, movie: movie, plan: plan, pictures: pictures,
                savesWithoutArrow: savesWithoutArrow, times: times)
            let started = try Encoder(plan: plan, file: file)
            encoder = started
            times.add(.preparing, since: start)
            var reported = 0
            for index in 0..<plan.frameCount {
                guard !Task.isCancelled else { throw .cancelled }
                // Decoding and drawing leave autoreleased objects that hold frame buffers.
                // Nothing else empties them on this queue while the loop runs.
                let drawn: Result<CVPixelBuffer, ExportError> = autoreleasepool {
                    do throws(ExportError) {
                        let start = ContinuousClock.now
                        let buffer = try started.makeBuffer()
                        times.add(.encoding, since: start)
                        try stage.draw(frame: index, into: buffer)
                        return .success(buffer)
                    } catch {
                        return .failure(error)
                    }
                }
                try await append(drawn.get(), frame: index, to: started, times: times)
                guard pulse.beat() else { throw .stalled }
                // One report for each whole percent, so a long export does not flood its listener.
                let percent = (index + 1) * 100 / plan.frameCount
                if percent > reported {
                    reported = percent
                    progress?(ExportProgress(framesDone: index + 1, frameCount: plan.frameCount))
                }
            }
            guard !Task.isCancelled else { throw .cancelled }
            start = .now
            try await self.finish(started, by: finish)
            times.add(.finishing, since: start)
            // The writer may have taken until after the export was stopped or given up.
            guard !Task.isCancelled else { throw .cancelled }
            guard pulse.keep() else { throw .stalled }
            progress?(
                ExportProgress(framesDone: plan.frameCount, frameCount: plan.frameCount, isMovingIntoPlace: true))
            // Flushing the file to disk can take a second or more after a long export,
            // and as long as the disk needs, so the pulse no longer counts.
            // It blocks this session's own queue, like the rest of the export.
            start = .now
            let saved = try file.moveIntoPlace()
            times.add(.moving, since: start)
            let result = ExportResult(
                url: saved.url, fileName: saved.name, width: plan.width, height: plan.height,
                framesPerSecond: plan.framesPerSecond, frameCount: plan.frameCount, duration: plan.duration,
                bytes: saved.bytes)
            let recording = (project.recording.pixelWidth, project.recording.pixelHeight)
            let summary = times.summary(of: result, recording: recording, framesRead: stage.reader.decodedFrames)
            exportLog.notice("\(summary, privacy: .public)")
            return result
        } catch {
            encoder?.cancel()
            file.discard()
            throw error
        }
    }

    /// Hands frame `index` to the encoder, waiting until it can take it.
    private func append(
        _ buffer: CVPixelBuffer, frame index: Int, to encoder: Encoder, times: ExportTimes
    ) async throws(ExportError) {
        var start = ContinuousClock.now
        var hasWaited = false
        // The writer raises an exception for a frame it is not ready for, so this check
        // comes before every append.
        while !encoder.input.isReadyForMoreMediaData {
            guard encoder.writer.status == .writing else { throw .encoding(encoder.writer.error) }
            guard !Task.isCancelled else { throw .cancelled }
            hasWaited = true
            try? await Task.sleep(for: .milliseconds(1))
        }
        if hasWaited {
            times.addWait(since: start)
            start = .now
        }
        try encoder.append(buffer, frame: index)
        times.add(.encoding, since: start)
    }

    /// Reads the pointer events and the arrow and makes the stage from them. The events
    /// are only held here: the stage keeps what it made from them, so a long recording's
    /// events are gone before the first frame is drawn.
    func makeStage(
        project: Project, package: URL, movie: RecordingMovie, plan: ExportPlan,
        pictures: ExportPictures, savesWithoutArrow: Bool, times: ExportTimes = ExportTimes()
    ) async throws(ExportError) -> Stage {
        // The cursor is drawn from the events in every project, so they are always read.
        // Reading them blocks, which is fine here: this runs on the export's own queue.
        let events = Exporter.loadPointerEvents(of: project, in: package)
        var arrow: CursorBitmap?
        if !events.isEmpty {
            // AppKit is read on the main actor; the picture goes to the GPU on this queue.
            var failure = ""
            do {
                arrow = try await pictures.arrow()
            } catch {
                failure = String(describing: error)
                exportLog.error("The system's arrow could not be read: \(failure, privacy: .public)")
            }
            guard !Task.isCancelled else { throw .cancelled }
            // Without the cursor the video would look finished, and is not, unless the
            // pointer is over none of its frames.
            if arrow == nil, !savesWithoutArrow {
                let path = CursorPath(events: events, recording: project.recording)
                let isMissing = (0..<plan.frameCount).contains { frame in
                    plan.sourceTime(ofFrame: frame).flatMap { path.position(at: $0) } != nil
                }
                if isMissing { throw .renderFailed("the system's arrow could not be read: \(failure)") }
            }
        }
        return try Stage(
            project: project, events: events, arrow: arrow, movie: movie, plan: plan, pictures: pictures,
            times: times)
    }

    /// Ends the video after its last frame and waits until the file is complete.
    private func finish(
        _ encoder: Encoder, by finish: @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void
    ) async throws(ExportError) {
        try encoder.end()
        let writer = encoder.writer
        await withCheckedContinuation { done in
            finish(writer) { done.resume() }
        }
        guard writer.status == .completed else { throw .encoding(writer.error) }
    }
}

/// The renderer and the recording's frames for one export.
struct Stage {
    /// How often a frame that came out without its picture is drawn, in all.
    static let attempts = 3

    let plan: ExportPlan
    let composition: CompositionPlan
    let device: RenderDevice
    let compositor: Compositor
    /// The picture drawn where the pointer was. None for a recording without pointer events.
    let cursor: CursorPicture?
    let reader: FrameReader
    let pictures: ExportPictures
    let check: EmptyPixelCheck
    /// Makes render targets over the encoder's buffers.
    let targets: CVMetalTextureCache
    let times: ExportTimes
    /// When the video last showed the recording as black, and it was.
    private var lastBlack: MediaTime?

    init(
        project: Project, events: [InputEvent], arrow: CursorBitmap?, movie: RecordingMovie, plan: ExportPlan,
        pictures: ExportPictures, times: ExportTimes
    ) throws(ExportError) {
        self.plan = plan
        self.times = times
        self.pictures = pictures
        composition = CompositionPlan(project: project, events: events)
        do {
            device = try RenderDevice()
            compositor = try Compositor(device: device, pixelFormat: Compositor.videoPixelFormat)
            check = try EmptyPixelCheck(device: device)
        } catch {
            throw .renderFailed(String(describing: error))
        }
        if let arrow {
            do {
                cursor = try pictures.cursor(arrow, device)
            } catch {
                // The arrow is there, but not on the GPU. Nobody would notice that the cursor
                // is missing before the video is shared, and another try can work.
                throw .renderFailed(String(describing: error))
            }
        } else {
            cursor = nil
        }
        reader = try FrameReader(movie: movie, keptSegments: plan.keptSegments, device: device.device)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device.device, nil, &cache) == kCVReturnSuccess,
            let cache
        else { throw .renderFailed("could not make a texture cache") }
        targets = cache
    }

    /// Draws output frame `index` into one of the encoder's buffers and waits for the GPU,
    /// so the buffer holds the finished picture when this returns.
    ///
    /// Now and then the system's decoder gives a frame with nothing in it, without an error
    /// (1 in 11,475 on a virtual Intel Mac), and only the background is drawn. Such a frame
    /// is decoded and drawn again, and a frame that stays empty ends the export: the video
    /// is never saved with a picture missing.
    ///
    /// The same goes for a frame that is not in the buffer once the GPU is done, which an
    /// encoder saves as black. And where the recording turns black, that frame is decoded a
    /// second time, and is taken as black if it still is. Less than a second after a black
    /// frame it is not: decoding again starts at the key frame before, which would be slow for
    /// a dark screen with a blinking caret.
    mutating func draw(frame index: Int, into buffer: CVPixelBuffer) throws(ExportError) {
        guard let sourceTime = plan.sourceTime(ofFrame: index) else {
            throw .renderFailed("frame \(index) is outside the video")
        }
        CVMetalTextureCacheFlush(targets, 0)
        let usage = [kCVMetalTextureUsage as String: NSNumber(value: MTLTextureUsage.renderTarget.rawValue)]
        var backing: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, targets, buffer, usage as CFDictionary, Compositor.videoPixelFormat, plan.width,
            plan.height, 0, &backing)
        guard status == kCVReturnSuccess, let backing, let target = CVMetalTextureGetTexture(backing) else {
            throw .renderFailed("could not make a render target for a frame")
        }
        let time = plan.time(ofFrame: index)
        let wasJustBlack = lastBlack.map { time < $0 + .milliseconds(1000) } ?? false
        var start = ContinuousClock.now
        var frame = pictures.recorded(try reader.frame(at: sourceTime))
        times.add(.reading, since: start)
        var fault = ""
        var wasReadAsBlack = false
        var attempt = 1
        while attempt <= Self.attempts {
            start = .now
            try DrawnFrameCheck.mark(buffer)
            times.add(.checking, since: start)
            start = .now
            try draw(frame, at: time, into: target)
            times.add(.drawing, since: start)
            pictures.drawn(index, buffer)
            start = .now
            let isDrawn = try DrawnFrameCheck.isDrawn(buffer)
            times.add(.checking, since: start)
            // Over a see-through background an empty picture leaves an empty buffer as well,
            // so the picture is asked about first.
            if check.foundEmptyPixels {
                fault = "the recording's picture for frame \(index) was empty"
                exportLog.error("\(fault, privacy: .public), attempt \(attempt)")
                attempt += 1
            } else if !isDrawn {
                fault = "frame \(index) was not in its buffer once it was drawn"
                exportLog.error("\(fault, privacy: .public), attempt \(attempt)")
                attempt += 1
                // The picture is fine, so the same one is drawn again.
                continue
            } else if check.foundOnlyBlack, !wasJustBlack, !wasReadAsBlack {
                // Most likely it is black, so this is no failed attempt. It happens only once.
                wasReadAsBlack = true
            } else {
                if wasReadAsBlack, !check.foundOnlyBlack {
                    exportLog.error("The recording's picture for frame \(index) was black only once")
                }
                if check.foundOnlyBlack { lastBlack = time }
                return
            }
            if attempt <= Self.attempts {
                start = .now
                frame = pictures.recorded(try reader.frameDecodedAgain(at: sourceTime))
                times.add(.reading, since: start)
            }
        }
        throw .renderFailed("\(fault), and drawing it again did not help")
    }

    private func draw(
        _ frame: FrameReader.Frame, at time: MediaTime, into target: any MTLTexture
    ) throws(ExportError) {
        guard let commands = device.queue.makeCommandBuffer() else {
            throw .renderFailed("could not start drawing a frame")
        }
        check.clear()
        do {
            try compositor.encode(
                composition, frame: frame.texture, cursor: cursor, at: time, into: target, on: commands, check: check)
        } catch {
            throw .renderFailed(String(describing: error))
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else {
            throw .renderFailed(commands.error.map(ExportError.brief) ?? "the GPU did not finish a frame")
        }
        times.addGPU(seconds: commands.gpuEndTime - commands.gpuStartTime)
    }
}

/// The MP4 being written.
private struct Encoder {
    /// The longest stretch between key frames, in seconds, so seeking never decodes more than this.
    static let keyFrameInterval = 2.0

    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let plan: ExportPlan

    /// Starts the file at the output file's hidden name.
    init(plan: ExportPlan, file: OutputFile) throws(ExportError) {
        // The compositor writes sRGB values, and the video says so. Marked with the curve of
        // Rec. 709, macOS and Safari would show them lighter: a grey of 128 as 139. The frames
        // name the same colours in `makeBuffer`, or the writer would convert the values.
        let color = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitRate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoExpectedSourceFrameRateKey: plan.framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
        ]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression,
        ]
        let buffers: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: plan.width,
            kCVPixelBufferHeightKey as String: plan.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        do {
            writer = try AVAssetWriter(outputURL: file.temporaryURL, fileType: .mp4)
        } catch {
            throw .encoding(error)
        }
        // `shouldOptimizeForNetworkUse` stays off. With it the writer makes a second whole
        // copy of the video in a temporary folder, outside the folder this export holds open.
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw .encodeFailed("this Mac cannot encode H.264 at \(plan.width)x\(plan.height) pixels")
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        // Not live: the encoder takes each frame when it is ready, and none is dropped.
        input.expectsMediaDataInRealTime = false
        // A multiple of the frame rate, so frame times are exact in the file.
        input.mediaTimeScale = CMTimeScale(plan.framesPerSecond * 1000)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: buffers)
        self.plan = plan
        guard writer.canAdd(input) else { throw .encodeFailed("the file cannot hold H.264 video") }
        writer.add(input)
        guard writer.startWriting() else { throw .encoding(writer.error) }
        // The writer opened its file by path. If that file is not in the folder the export
        // holds open, it went somewhere else.
        guard file.temporary == .file else {
            writer.cancelWriting()
            throw .destinationChanged
        }
        file.markAsUnfinished()
        writer.startSession(atSourceTime: .zero)
    }

    /// A buffer from the encoder's own pool for the next frame to be drawn into.
    func makeBuffer() throws(ExportError) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer
        else {
            throw writer.status == .failed
                ? ExportError.encoding(writer.error) : ExportError.encodeFailed("no buffer for a frame")
        }
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        return buffer
    }

    /// Hands frame `index` to the encoder, which must be ready for it.
    func append(_ buffer: CVPixelBuffer, frame index: Int) throws(ExportError) {
        // Whole frames on a clock that counts in frames, so every frame lasts exactly as long.
        let time = CMTime(value: Int64(index), timescale: CMTimeScale(plan.framesPerSecond))
        guard adaptor.append(buffer, withPresentationTime: time) else { throw .encoding(writer.error) }
    }

    /// Ends the video one frame after the start of its last frame.
    func end() throws(ExportError) {
        guard writer.status == .writing else { throw .encoding(writer.error) }
        input.markAsFinished()
        writer.endSession(
            atSourceTime: CMTime(value: Int64(plan.frameCount), timescale: CMTimeScale(plan.framesPerSecond)))
    }

    /// Stops writing. The writer removes the file it made, which has a name only this export uses.
    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }
}

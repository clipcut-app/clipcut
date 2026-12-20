import AVFoundation
import ClipCutCore
import ClipCutRender
import CoreVideo
import Foundation
import Metal

public struct ExportProgress: Hashable, Sendable {
    public var framesDone: Int
    public var frameCount: Int

    /// From 0 to 1.
    public var fraction: Double { frameCount > 0 ? Double(framesDone) / Double(frameCount) : 1 }

    public init(framesDone: Int, frameCount: Int) {
        self.framesDone = framesDone
        self.frameCount = frameCount
    }
}

/// The file an export saved.
public struct ExportResult: Hashable, Sendable {
    /// Where the file is, in the destination folder as it is named now.
    public var url: URL
    /// The file's name. It ends in a number when the name asked for was taken.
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
    /// no file. The project is a value, so edits made while the export runs do not reach it.
    ///
    /// After the last frame the encoder has a minute to complete the file. If it does not,
    /// the export throws `ExportError.encodeFailed` and leaves no file.
    ///
    /// - Parameters:
    ///   - package: Where the project's package is now. Its movie is read from here.
    ///   - folder: An existing folder to save into.
    ///   - name: The file's name without `.mp4`.
    ///   - progress: Called from the export's own thread about once for each percent done.
    public static func export(
        _ project: Project, in package: URL, toFolder folder: URL, name: String,
        settings: ExportSettings = ExportSettings(), progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async throws(ExportError) -> ExportResult {
        try await export(
            project, in: package, toFolder: folder, name: name, settings: settings, finish: ExportFinish(),
            progress: progress)
    }

    /// The export, with the wait for the finished file as `finish` gives it.
    static func export(
        _ project: Project, in package: URL, toFolder folder: URL, name: String,
        settings: ExportSettings = ExportSettings(), finish: ExportFinish,
        progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async throws(ExportError) -> ExportResult {
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalidProject(issues) }
        guard OutputFile.isValid(name) else { throw .invalidFileName }
        let movie = try await RecordingMovie.open(project, in: package)
        let plan = try ExportPlan(
            project: project, recordingFramesPerSecond: movie.framesPerSecond, settings: settings)
        let file = try OutputFile(in: folder, name: name)
        return try await ExportSession().run(
            project: project, package: package, movie: movie, plan: plan, file: file, finish: finish,
            progress: progress)
    }

    /// The recording's pointer events, as export reads them. The editor's preview reads
    /// them through this too, so the saved video and the preview follow the same pointer.
    ///
    /// The events file is named by the project, a file anyone could have written, so its
    /// path may not leave the package, also through a link. A project that names no events
    /// file, or one whose file is outside the package, missing or unreadable, has no
    /// events: nothing is thrown, and a zoom that follows the pointer then stays on the
    /// middle of the picture, as `CompositionPlan` draws it without events.
    ///
    /// This reads and checks a file of up to `InputEventLog.maxSize` bytes. Call it once
    /// for a recording and keep the result, and never call it on the main actor.
    ///
    /// - Parameter package: Where the project's package is now.
    public static func loadPointerEvents(of project: Project, in package: URL) -> [InputEvent] {
        guard let path = project.recording.events, let url = try? ProjectFile.resolve(path, in: package) else {
            return []
        }
        return (try? InputEventLog.load(url)) ?? []
    }

    /// The pointer events one export needs: the recording's, if a zoom that follows the
    /// pointer will be drawn, and otherwise none, without reading the file.
    static func pointerEvents(of project: Project, in package: URL) -> [InputEvent] {
        guard project.zoom.isEnabled, project.zoom.regions.contains(where: { $0.focus == nil }) else { return [] }
        return loadPointerEvents(of: project, in: package)
    }
}

/// How an export waits for the encoder to complete the file after the last frame.
struct ExportFinish: Sendable {
    /// The longest wait. After the last frame the encoder has a few frames left to compress
    /// and the file's index to write, which takes well under a second on a healthy disk.
    /// A minute leaves room for a slow or busy disk, and is about as long as someone will
    /// watch a full progress bar before taking the export for stuck.
    var limit: Duration = .seconds(60)

    /// Asks the writer to finish and to call the function when it has. Tests replace it.
    var start: @Sendable (AVAssetWriter, @escaping @Sendable () -> Void) -> Void = {
        $0.finishWriting(completionHandler: $1)
    }
}

/// One export's drawing and encoding.
///
/// Decoding, waiting for the GPU and handing frames to the encoder all block, so a session
/// runs on a queue of its own and never holds up the threads shared by every other task.
private actor ExportSession {
    private let queue = DispatchSerialQueue(label: "io.github.clipcut-app.export", qos: .userInitiated)

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func run(
        project: Project, package: URL, movie: RecordingMovie, plan: ExportPlan, file: OutputFile,
        finish: ExportFinish, progress: (@Sendable (ExportProgress) -> Void)?
    ) async throws(ExportError) -> ExportResult {
        var encoder: Encoder?
        var waitingForWriter = false
        do throws(ExportError) {
            let stage = try Stage(project: project, package: package, movie: movie, plan: plan)
            let started = try Encoder(plan: plan, file: file)
            encoder = started
            var reported = 0
            for index in 0..<plan.frameCount {
                guard !Task.isCancelled else { throw .cancelled }
                // Decoding and drawing leave autoreleased objects that hold frame buffers.
                // Nothing else empties them on this queue while the loop runs.
                let drawn: Result<CVPixelBuffer, ExportError> = autoreleasepool {
                    do throws(ExportError) {
                        let buffer = try started.makeBuffer()
                        try stage.draw(frame: index, into: buffer)
                        return .success(buffer)
                    } catch {
                        return .failure(error)
                    }
                }
                try await append(drawn.get(), frame: index, to: started)
                // One report for each whole percent, so a long export does not flood its listener.
                let percent = (index + 1) * 100 / plan.frameCount
                if percent > reported {
                    reported = percent
                    progress?(ExportProgress(framesDone: index + 1, frameCount: plan.frameCount))
                }
            }
            guard !Task.isCancelled else { throw .cancelled }
            waitingForWriter = true
            try await self.finish(started, as: finish)
            waitingForWriter = false
            // Flushing the file to disk can take a second or more after a long export.
            // It blocks this session's own queue, like the rest of the export.
            let saved = try file.moveIntoPlace()
            return ExportResult(
                url: saved.url, fileName: saved.name, width: plan.width, height: plan.height,
                framesPerSecond: plan.framesPerSecond, frameCount: plan.frameCount, duration: plan.duration,
                bytes: saved.bytes)
        } catch {
            // Cancelling waits for the writer. One that did not finish the file in time may
            // never answer, so it is cancelled without waiting, and the file is removed by name.
            if waitingForWriter { encoder?.cancelWithoutWaiting() } else { encoder?.cancel() }
            file.discard()
            throw error
        }
    }

    /// Hands frame `index` to the encoder, waiting until it can take it.
    private func append(_ buffer: CVPixelBuffer, frame index: Int, to encoder: Encoder) async throws(ExportError) {
        // The writer raises an exception for a frame it is not ready for, so this check
        // comes before every append.
        while !encoder.input.isReadyForMoreMediaData {
            guard encoder.writer.status == .writing else { throw .encoding(encoder.writer.error) }
            guard !Task.isCancelled else { throw .cancelled }
            try? await Task.sleep(for: .milliseconds(1))
        }
        try encoder.append(buffer, frame: index)
    }

    /// Ends the video after its last frame and waits until the file is complete, for
    /// `finish.limit` at most. The wait also ends when the task is cancelled.
    private func finish(_ encoder: Encoder, as finish: ExportFinish) async throws(ExportError) {
        try encoder.end()
        let writer = encoder.writer
        switch await BoundedWait.wait(limit: finish.limit, start: { done in finish.start(writer, done) }) {
        case .finished: guard writer.status == .completed else { throw .encoding(writer.error) }
        case .timedOut: throw .encodeFailed("the encoder did not finish the file")
        case .cancelled: throw .cancelled
        }
    }
}

/// The renderer and the recording's frames for one export.
private struct Stage {
    let plan: ExportPlan
    let composition: CompositionPlan
    let device: RenderDevice
    let compositor: Compositor
    let reader: FrameReader
    /// Makes render targets over the encoder's buffers.
    let targets: CVMetalTextureCache

    init(project: Project, package: URL, movie: RecordingMovie, plan: ExportPlan) throws(ExportError) {
        self.plan = plan
        // Reading the events blocks, which is fine here: this runs on the export's own queue.
        composition = CompositionPlan(project: project, events: Exporter.pointerEvents(of: project, in: package))
        do {
            device = try RenderDevice()
            compositor = try Compositor(device: device, pixelFormat: .bgra8Unorm)
        } catch {
            throw .renderFailed(String(describing: error))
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
    func draw(frame index: Int, into buffer: CVPixelBuffer) throws(ExportError) {
        guard let sourceTime = plan.sourceTime(ofFrame: index) else {
            throw .renderFailed("frame \(index) is outside the video")
        }
        let frame = try reader.frame(at: sourceTime)
        CVMetalTextureCacheFlush(targets, 0)
        let usage = [kCVMetalTextureUsage as String: NSNumber(value: MTLTextureUsage.renderTarget.rawValue)]
        var backing: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, targets, buffer, usage as CFDictionary, .bgra8Unorm, plan.width, plan.height, 0,
            &backing)
        guard status == kCVReturnSuccess, let backing, let target = CVMetalTextureGetTexture(backing),
            let commands = device.queue.makeCommandBuffer()
        else { throw .renderFailed("could not make a render target for a frame") }
        do {
            try compositor.encode(
                composition, frame: frame.texture, at: plan.time(ofFrame: index), into: target, on: commands)
        } catch {
            throw .renderFailed(String(describing: error))
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else {
            throw .renderFailed(commands.error.map(ExportError.brief) ?? "the GPU did not finish a frame")
        }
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
        // The compositor writes sRGB values. Like other screen recordings, the video is
        // marked Rec. 709 and the values go in as they are.
        let color = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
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
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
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

    /// Stops writing on a thread the export does not need, for a writer that may never
    /// answer: `cancelWriting` returns only when the writer has stopped. Nothing may use
    /// the encoder after this.
    func cancelWithoutWaiting() {
        let handedOver = HandedOver(writer: writer)
        DispatchQueue.global(qos: .utility).async {
            if handedOver.writer.status == .writing { handedOver.writer.cancelWriting() }
        }
    }

    /// A writer on its way to the one thread that will use it from now on.
    private struct HandedOver: @unchecked Sendable {
        let writer: AVAssetWriter
    }
}

import AVFoundation
import ClipCutCore
import CoreVideo
import Foundation
import Synchronization

/// Encodes frames as HEVC into a QuickTime movie that is written in fragments.
///
/// The movie's header goes to disk with the first fragment and each later fragment is
/// complete on its own, so a file whose writer never finished still plays up to its last
/// whole fragment.
///
/// Setting up the encoder and handing it a frame can block, so the writer runs on a queue
/// of its own and never holds up the threads shared by every other task.
actor MovieWriter {
    /// Ticks per second for frame times in the file. Frame intervals of 1/24, 1/30, 1/60
    /// and 1/120 s are whole ticks; other times are off by at most 6 microseconds.
    static let timeScale: CMTimeScale = 90_000
    /// The longest stretch between key frames, in seconds, so seeking never decodes more than this.
    static let keyFrameInterval = 2.0

    nonisolated let width: Int
    nonisolated let height: Int
    private let folder: PackageFolder
    private let fragmentInterval: MediaTime
    private let waitsForEncoder: Bool
    private let whenMovieOpens: (@Sendable (_ opened: Bool) -> Void)?
    private let whenMovieFinishes: (@Sendable () -> Void)?
    private let holdsEncoderBusy: (@Sendable () -> Bool)?
    private let queue = DispatchSerialQueue(label: "io.github.clipcut-app.movie-writer", qos: .userInitiated)
    private var session: Session?
    /// Set when the recorder stops waiting for this writer.
    private let isGivenUp = Atomic(false)
    /// Whether this writer may have put a movie file in the folder.
    private var madeFile = false

    /// The file and encoder of a movie that has been started.
    private struct Session {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor

        var failure: RecordingError {
            .writeFailed("status \(writer.status.rawValue) " + (writer.error.map(Recorder.brief) ?? "the movie writer stopped"))
        }
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// A writer for the movie of a new package. The file is created with the first frame.
    init(
        folder: PackageFolder, width: Int, height: Int, settings: Recorder.Settings
    ) throws(RecordingError) {
        let sizes = 1...ProjectLimits.maxPixelDimension
        guard sizes.contains(width), sizes.contains(height) else {
            throw .writeFailed("frames are \(width)x\(height) pixels, and a project allows up to \(sizes.upperBound)")
        }
        self.folder = folder
        self.width = width
        self.height = height
        self.fragmentInterval = settings.fragmentInterval
        self.waitsForEncoder = !settings.dropsFramesWhenBusy
        self.whenMovieOpens = settings.whenMovieOpens
        self.whenMovieFinishes = settings.whenMovieFinishes
        self.holdsEncoderBusy = settings.holdsEncoderBusy
    }

    private func start() throws(RecordingError) -> Session {
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: RecordedColors.movieSettings,
            // Without reordering, frames are stored in the order they are shown, so each
            // fragment holds every frame up to its end.
            AVVideoCompressionPropertiesKey: [
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
            ] as [String: Any],
        ]
        // The writer opens the movie by path, so the path must still lead to the package's
        // own folders now, and the movie must be an ordinary file there once it is open.
        guard folder.isAtItsPath else { throw .packageMoved }
        whenMovieOpens?(false)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: folder.movieURL, fileType: .mov)
        } catch {
            throw .writeFailed(Recorder.brief(error))
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw .writeFailed("this Mac cannot encode HEVC at \(width)x\(height) pixels")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = !waitsForEncoder
        input.mediaTimeScale = Self.timeScale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.movieFragmentInterval = Self.time(fragmentInterval)
        writer.movieTimeScale = Self.timeScale
        guard writer.canAdd(input) else { throw .writeFailed("the movie cannot hold HEVC video") }
        writer.add(input)
        let session = Session(writer: writer, input: input, adaptor: adaptor)
        madeFile = true
        guard writer.startWriting() else { throw session.failure }
        whenMovieOpens?(true)
        // A movie that is not in the package's own media folder by now was opened somewhere else.
        guard folder.isAtItsPath, folder.movie == .file else {
            abandon(writer)
            throw .packageMoved
        }
        // The recording ended while the movie was being opened, and its files may have been
        // removed since, so nothing else would remove this one.
        guard !isGivenUp.load(ordering: .sequentiallyConsistent) else {
            discard(writer)
            throw .writeFailed("the recording has ended")
        }
        folder.makeMoviePrivate()
        writer.startSession(atSourceTime: .zero)
        self.session = session
        return session
    }

    /// Adds a frame. Its time must be after the frame before it, and its size the writer's.
    ///
    /// Returns `false` if the frame was left out because the encoder was still busy, which
    /// only happens when the writer does not wait for the encoder.
    func append(_ frame: CaptureFrame) async throws(RecordingError) -> Bool {
        let session = if let session { session } else { try start() }
        // The writer raises an exception for a frame it is not ready for, so this check
        // comes before every append.
        while !session.input.isReadyForMoreMediaData || holdsEncoderBusy?() == true {
            guard session.writer.status == .writing else { throw session.failure }
            guard waitsForEncoder, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard session.adaptor.append(frame.pixelBuffer, withPresentationTime: Self.time(frame.time)) else {
            throw session.failure
        }
        return true
    }

    /// Ends the movie at `end` and waits until the file is complete.
    func finish(at end: MediaTime) async throws(RecordingError) {
        guard let session else { throw .noFrames }
        guard session.writer.status == .writing else { throw session.failure }
        whenMovieFinishes?()
        session.input.markAsFinished()
        session.writer.endSession(atSourceTime: Self.time(end))
        await withCheckedContinuation { done in
            session.writer.finishWriting { done.resume() }
        }
        guard session.writer.status == .completed else { throw session.failure }
    }

    /// Called when a call into this writer has not returned in time. A movie it has not opened
    /// by then is removed as soon as it is, so call this before removing one that it has.
    nonisolated func giveUp() {
        isGivenUp.store(true, ordering: .sequentiallyConsistent)
    }

    /// Stops writing and removes the movie, if this writer made one.
    func discard() {
        if madeFile { discard(session?.writer) }
    }

    private func discard(_ writer: AVAssetWriter?) {
        if let writer { abandon(writer) }
        folder.removeMovie()
    }

    /// Stops a writer whose movie is not being kept.
    ///
    /// Cancelling removes whatever is at the writer's path. A writer whose path no longer
    /// leads to the package's own folders is left to be released instead, and its movie is
    /// removed through the folder.
    private func abandon(_ writer: AVAssetWriter) {
        if writer.status == .writing, folder.isAtItsPath { writer.cancelWriting() }
    }

    private static func time(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }
}

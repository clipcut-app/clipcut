import AVFoundation
import ClipCutCore
import CoreVideo
import Foundation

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
    private let url: URL
    private let fragmentInterval: MediaTime
    private let waitsForEncoder: Bool
    private let queue = DispatchSerialQueue(label: "io.github.clipcut-app.movie-writer", qos: .userInitiated)
    private var session: Session?

    /// The file and encoder of a movie that has been started.
    private struct Session {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor

        var failure: RecordingError {
            .writeFailed(writer.error.map(Recorder.brief) ?? "the movie writer stopped")
        }
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// A writer for a movie at `url`, which must not exist yet. The file is created with the first frame.
    init(
        url: URL, width: Int, height: Int, fragmentInterval: MediaTime, waitsForEncoder: Bool
    ) throws(RecordingError) {
        let sizes = 1...ProjectLimits.maxPixelDimension
        guard sizes.contains(width), sizes.contains(height) else {
            throw .writeFailed("frames are \(width)x\(height) pixels, and a project allows up to \(sizes.upperBound)")
        }
        self.url = url
        self.width = width
        self.height = height
        self.fragmentInterval = fragmentInterval
        self.waitsForEncoder = waitsForEncoder
    }

    private func start() throws(RecordingError) -> Session {
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            // Without reordering, frames are stored in the order they are shown, so each
            // fragment holds every frame up to its end.
            AVVideoCompressionPropertiesKey: [
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
            ] as [String: Any],
        ]
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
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
        guard writer.startWriting() else { throw session.failure }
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
        while !session.input.isReadyForMoreMediaData {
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
        session.input.markAsFinished()
        session.writer.endSession(atSourceTime: Self.time(end))
        await withCheckedContinuation { done in
            session.writer.finishWriting { done.resume() }
        }
        guard session.writer.status == .completed else { throw session.failure }
    }

    /// Stops writing and removes the file.
    func cancel() {
        if let session, session.writer.status == .writing { session.writer.cancelWriting() }
    }

    private static func time(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }
}

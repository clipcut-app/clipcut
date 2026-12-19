import AVFoundation
import ClipCutCore
import CoreVideo
import Foundation

/// Encodes frames as HEVC into a QuickTime movie that is written in fragments.
///
/// The movie's header goes to disk with the first fragment and each later fragment is
/// complete on its own, so a file whose writer never finished still plays up to its last
/// whole fragment.
final class MovieWriter {
    /// Ticks per second for frame times in the file. Frame intervals of 1/24, 1/30, 1/60
    /// and 1/120 s are whole ticks; other times are off by at most 6 microseconds.
    static let timeScale: CMTimeScale = 90_000
    /// The longest stretch between key frames, in seconds, so seeking never decodes more than this.
    static let keyFrameInterval = 2.0

    let width: Int
    let height: Int
    private let waitsForEncoder: Bool
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor

    /// Starts a movie at `url`, which must not exist yet.
    init(
        url: URL, width: Int, height: Int, fragmentInterval: MediaTime, waitsForEncoder: Bool
    ) throws(RecordingError) {
        let sizes = 1...ProjectLimits.maxPixelDimension
        guard sizes.contains(width), sizes.contains(height) else {
            throw .writeFailed("frames are \(width)x\(height) pixels, and a project allows up to \(sizes.upperBound)")
        }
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
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        } catch {
            throw .writeFailed(Recorder.brief(error))
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw .writeFailed("this Mac cannot encode HEVC at \(width)x\(height) pixels")
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = !waitsForEncoder
        input.mediaTimeScale = Self.timeScale
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        self.width = width
        self.height = height
        self.waitsForEncoder = waitsForEncoder
        writer.movieFragmentInterval = Self.time(fragmentInterval)
        writer.movieTimeScale = Self.timeScale
        guard writer.canAdd(input) else { throw .writeFailed("the movie cannot hold HEVC video") }
        writer.add(input)
        guard writer.startWriting() else { throw failure() }
        writer.startSession(atSourceTime: .zero)
    }

    /// Adds a frame. Its time must be after the frame before it.
    ///
    /// Returns `false` if the frame was left out because the encoder was still busy, which
    /// only happens when the writer does not wait for the encoder.
    func append(_ frame: CaptureFrame) async throws(RecordingError) -> Bool {
        // The writer raises an exception for a frame it is not ready for, so this check
        // comes before every append.
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw failure() }
            guard waitsForEncoder, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard adaptor.append(frame.pixelBuffer, withPresentationTime: Self.time(frame.time)) else { throw failure() }
        return true
    }

    /// Ends the movie at `end` and waits until the file is complete.
    func finish(at end: MediaTime) async throws(RecordingError) {
        guard writer.status == .writing else { throw failure() }
        input.markAsFinished()
        writer.endSession(atSourceTime: Self.time(end))
        await withCheckedContinuation { done in
            writer.finishWriting { done.resume() }
        }
        guard writer.status == .completed else { throw failure() }
    }

    /// Stops writing and removes the file.
    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }

    private func failure() -> RecordingError {
        .writeFailed(writer.error.map(Recorder.brief) ?? "the movie writer stopped")
    }

    private static func time(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }
}

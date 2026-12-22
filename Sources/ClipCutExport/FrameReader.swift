import AVFoundation
import ClipCutCore
import CoreVideo
import Metal

/// Gives the recording's picture at a source time, as a texture the compositor can read.
///
/// A screen recording has a frame only when the picture changed, so the frame showing at
/// a time is the last one at or before it. The reader decodes forward inside one kept span
/// of the timeline at a time and starts again at the next span, so cut spans are skipped
/// without being decoded.
///
/// Opening a span and reading a frame block while the decoder works. Use a reader from one
/// thread of its own, never from the threads Swift tasks share.
final class FrameReader {
    struct Frame {
        /// When the frame starts showing, in source time.
        let time: MediaTime
        /// sRGB-encoded BGRA that the GPU decodes when it samples. It shares memory with
        /// `pixelBuffer`; nothing is copied.
        let texture: any MTLTexture
        let pixelBuffer: CVPixelBuffer
        /// Keeps the texture valid. A frame must outlive every GPU command that reads it.
        let backing: CVMetalTexture

        /// Whether the decoded picture has a see-through pixel, which a recording never
        /// does. Reads all of it, so this is only for finding out why a frame was drawn empty.
        var isEmptyInMemory: Bool {
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return true }
            let row = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let width = CVPixelBufferGetWidth(pixelBuffer)
            return (0..<CVPixelBufferGetHeight(pixelBuffer)).contains { y in
                (0..<width).contains { base.load(fromByteOffset: y * row + $0 * 4 + 3, as: UInt8.self) != 255 }
            }
        }
    }

    /// Frame times in a movie are rounded to its clock, 90,000 ticks a second in a
    /// recording, so a frame can be stored a few microseconds after the time it was shown at.
    static let tolerance = MediaTime(nanoseconds: 20_000)

    private struct Decoded {
        let time: MediaTime
        let buffer: CVPixelBuffer
    }

    private let movie: RecordingMovie
    private let segments: [TimeRange]
    private let usesMovieIndex: Bool
    private let cache: CVMetalTextureCache
    private var segmentIndex: Int?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// The decoded frame showing at the last time asked for, and the one after it.
    private var current: Decoded?
    private var upcoming: Decoded?
    /// The frame last returned. Frames that are decoded and passed over get no texture.
    private var shown: Frame?
    /// Frames decoded so far, so tests can see that cut spans are skipped.
    private(set) var decodedFrames = 0

    /// - Parameters:
    ///   - keptSegments: The spans of source time the export shows, in order, as in
    ///     `ExportPlan.keptSegments`.
    ///   - usesMovieIndex: Tests pass `false` to read a movie as if it had no index of its
    ///     frames' times.
    init(
        movie: RecordingMovie, keptSegments: [TimeRange], device: any MTLDevice, usesMovieIndex: Bool = true
    ) throws(ExportError) {
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
            let cache
        else { throw .renderFailed("could not make a texture cache") }
        self.movie = movie
        self.cache = cache
        self.usesMovieIndex = usesMovieIndex
        segments = keptSegments.isEmpty ? [TimeRange(start: .zero, end: ProjectLimits.maxDuration)] : keptSegments
    }

    deinit {
        reader?.cancelReading()
    }

    /// The frame showing at `time`: the last frame at or before it, or the recording's
    /// first frame if there is none.
    ///
    /// Ask in increasing order of time. Each kept span is then decoded once, front to back.
    /// A time before the last one asked for works, but starts the span's decoding again.
    /// Keep the returned frame until the GPU is done with it: the reader does not hold on
    /// to a frame once it has returned the next one.
    func frame(at time: MediaTime) throws(ExportError) -> Frame {
        let index = segment(for: time)
        let wentBack = current.map { time + Self.tolerance < $0.time } ?? false
        if index != segmentIndex || wentBack { try open(index, at: time) }
        while let next = upcoming, next.time <= time + Self.tolerance {
            current = next
            upcoming = try read()
        }
        guard let decoded = current ?? upcoming else { throw .unreadableRecording("its movie has no frames") }
        if let shown, shown.pixelBuffer === decoded.buffer { return shown }
        let frame = try makeFrame(decoded)
        shown = frame
        return frame
    }

    /// The frame showing at `time`, decoded again into another buffer, for when the one
    /// `frame(at:)` gave turned out to be empty.
    func frameDecodedAgain(at time: MediaTime) throws(ExportError) -> Frame {
        segmentIndex = nil
        shown = nil
        return try frame(at: time)
    }

    /// The kept span `time` is in, or the nearest one before it. Spans are in order, and
    /// times mostly are too, so the search starts from the span in use.
    private func segment(for time: MediaTime) -> Int {
        var index = segmentIndex ?? 0
        if time < segments[index].start { index = 0 }
        while index + 1 < segments.count, time >= segments[index + 1].start { index += 1 }
        return index
    }

    /// Starts decoding span `index` so that the first frame read is the one showing at `time`.
    ///
    /// That frame can be much earlier than `time`, when the picture was still. The movie's
    /// index says when it started, and decoding starts exactly there, so no frame before it
    /// is decoded. Without an index, decoding starts at `time`. If the first frame then comes
    /// after `time`, decoding starts again from further back: one second, then four, then
    /// sixteen, until a frame at or before `time` turns up or the start of the recording
    /// is reached.
    private func open(_ index: Int, at time: MediaTime) throws(ExportError) {
        let segment = segments[index]
        let from = min(max(time, segment.start), segment.end)
        var start = startOfFrame(showingAt: from) ?? Self.time(from)
        var back: Int64 = 0
        while true {
            try startReading(from: start, to: max(segment.end, from))
            current = nil
            upcoming = try read()
            let found = upcoming.map { $0.time <= from + Self.tolerance } ?? false
            if found || start <= .zero { break }
            back = back == 0 ? 1_000_000_000 : back * 4
            start = Self.time(MediaTime(nanoseconds: max(0, from.nanoseconds - back)))
        }
        segmentIndex = index
    }

    /// When the frame showing at `time` started, read from the movie's index of frame times
    /// without decoding a frame. `nil` if the movie has no index or it gives no usable time.
    private func startOfFrame(showingAt time: MediaTime) -> CMTime? {
        let latest = Self.time(time + Self.tolerance)
        guard usesMovieIndex, let cursor = movie.track.makeSampleCursor(presentationTimeStamp: latest) else {
            return nil
        }
        let start = cursor.presentationTimeStamp
        guard start.isNumeric, start >= .zero, start <= latest else { return nil }
        return start
    }

    private func startReading(from start: CMTime, to end: MediaTime) throws(ExportError) {
        self.reader?.cancelReading()
        self.reader = nil
        self.output = nil
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: movie.asset)
        } catch {
            throw .unreadableRecording(ExportError.brief(error))
        }
        let output = AVAssetReaderTrackOutput(
            track: movie.track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        // The frames are only read, so the decoder's own buffers can be used as they are.
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw .unreadableRecording("its video cannot be decoded") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: start, end: max(Self.time(end), start))
        guard reader.startReading() else { throw Self.failure(of: reader) }
        self.reader = reader
        self.output = output
    }

    /// The next frame of the span being decoded, or `nil` at its end.
    private func read() throws(ExportError) -> Decoded? {
        guard let reader, let output else { return nil }
        while let sample = output.copyNextSampleBuffer() {
            // A sample can be a marker with no picture, or carry a time that is not a number.
            let stamp = CMTimeConvertScale(
                CMSampleBufferGetPresentationTimeStamp(sample), timescale: 1_000_000_000,
                method: .roundHalfAwayFromZero)
            guard let buffer = CMSampleBufferGetImageBuffer(sample), stamp.isNumeric else { continue }
            decodedFrames += 1
            return Decoded(time: MediaTime(nanoseconds: stamp.value), buffer: buffer)
        }
        guard reader.status != .failed else { throw Self.failure(of: reader) }
        return nil
    }

    private func makeFrame(_ decoded: Decoded) throws(ExportError) -> Frame {
        let buffer = decoded.buffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let sizes = 1...ProjectLimits.maxPixelDimension
        guard sizes.contains(width), sizes.contains(height),
            CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA
        else { throw .unreadableRecording("a frame has a size or format that cannot be drawn") }
        // The texture of the frame returned before this one goes back to the cache here.
        shown = nil
        CVMetalTextureCacheFlush(cache, 0)
        var backing: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm_srgb, width, height, 0, &backing)
        guard status == kCVReturnSuccess, let backing, let texture = CVMetalTextureGetTexture(backing) else {
            throw .renderFailed("could not make a texture for a frame")
        }
        return Frame(time: decoded.time, texture: texture, pixelBuffer: buffer, backing: backing)
    }

    private static func time(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }

    private static func failure(of reader: AVAssetReader) -> ExportError {
        .unreadableRecording(reader.error.map(ExportError.brief) ?? "its video could not be decoded")
    }
}

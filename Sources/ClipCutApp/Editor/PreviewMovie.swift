import AVFoundation
import ClipCutCore
import CoreVideo

/// The recording as the finished video plays it: the kept spans of the movie joined end to
/// end, so playback skips trimmed ends and cut spans with no pause at a splice.
///
/// AVFoundation decodes, buffers and seeks (from the nearest keyframe). The preview's
/// playhead stays in charge: this follows it, and hands over the frame for each refresh.
@MainActor
final class PreviewMovie {
    /// The movie's own frame rate: one over the shortest time between two of its frames.
    /// Zero if the movie does not say.
    let framesPerSecond: Double

    /// Held for as long as the track is used: a track does not keep its asset, and
    /// inserting from a track whose asset is gone fails.
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    /// The part of the recording the movie holds. Kept spans are clipped to it, since a
    /// movie can end a little before the length the project gives.
    private let trackRange: TimeRange
    private let player = AVPlayer()
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ])
    private var segments: [PlacedSpan]?
    /// How long the joined video is: the finished video's length, or a little less.
    private(set) var duration: MediaTime = .zero
    /// The frame last handed over, and its time in the finished video. Kept for refreshes
    /// that bring no new one.
    private(set) var frame: (buffer: CVPixelBuffer, time: MediaTime)?
    /// Counts seeks, so a finished seek can tell whether a later one replaced it.
    private var seeks = 0

    /// Fails if the movie has no video track AVFoundation can read.
    init(url: URL) async throws {
        let asset = Self.asset(at: url)
        let track = try await Self.videoTrack(of: asset)
        let (shortest, range) = try await track.load(.minFrameDuration, .timeRange)
        self.asset = asset
        self.track = track
        trackRange = TimeRange(start: Self.mediaTime(range.start), end: Self.mediaTime(range.end))
        framesPerSecond = shortest.isValid && shortest.seconds > 0 ? 1 / shortest.seconds : 0
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// The project's movie file. Refuses a path that leads out of the package, links
    /// included, and anything but a plain file: a folder, a device or a pipe could block
    /// the read.
    static func file(_ video: String, in package: URL) throws -> URL {
        let url = try ProjectFile.resolve(video, in: package)
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return url
    }

    /// The movie's first video track, the only one read. A reference movie lists frames
    /// kept in another file, and reading follows that list to local files even with
    /// references forbidden, so only a track with its own frames opens, in a size the
    /// renderer takes.
    static func videoTrack(of asset: AVURLAsset) async throws -> AVAssetTrack {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (isSelfContained, size) = try await track.load(.isSelfContained, .naturalSize)
        guard isSelfContained, PreviewMovieRules.isReadable(size: size) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return track
    }

    /// The movie at `url`, kept to its own file: a movie can name media in other files, and
    /// none of those are followed.
    static func asset(at url: URL) -> AVURLAsset {
        AVURLAsset(
            url: url,
            options: [
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
    }

    /// Joins the kept spans of `timeline` into the video to play, and shows the frame at
    /// `time`; `done` runs once it is decoded. Returns `false`, doing nothing, when the
    /// spans are unchanged, so style edits cost nothing here.
    @discardableResult
    func show(_ timeline: Timeline, at time: MediaTime, then done: @escaping @MainActor () -> Void) throws -> Bool {
        let placed = PreviewMovieRules.place(timeline.keptSegments, track: trackRange)
        guard placed != segments else { return false }
        let composition = AVMutableComposition()
        guard
            let joined = composition.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        for span in placed {
            let at = Self.cmTime(span.at)
            let end = joined.timeRange.end
            if end.isValid, at > end { joined.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) }
            let range = CMTimeRange(start: Self.cmTime(span.source.start), duration: Self.cmTime(span.source.duration))
            try joined.insertTimeRange(range, of: track, at: at)
        }
        let item = AVPlayerItem(asset: composition)
        // One output can only belong to one item at a time.
        player.currentItem?.remove(output)
        item.add(output)
        player.replaceCurrentItem(with: item)
        segments = placed
        duration = Self.mediaTime(composition.duration)
        frame = nil
        seek(to: time, then: done)
        return true
    }

    var isPlaying: Bool { player.rate != 0 }

    /// Seeks to `time`, then plays. `started` runs once it is playing, unless another seek
    /// came first.
    func play(from time: MediaTime, started: @escaping @MainActor () -> Void) {
        seek(to: time) { [weak self] in
            self?.player.rate = 1
            started()
        }
    }

    func pause() {
        player.rate = 0
    }

    /// Shows the frame at `time` in the finished video, decoded from the keyframe before it.
    /// `done` runs when the seek has finished, unless another seek came first.
    func seek(to time: MediaTime, then done: @escaping @MainActor () -> Void) {
        player.rate = 0
        seeks += 1
        let number = seeks
        player.seek(to: Self.cmTime(time), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self, self.seeks == number else { return }
                done()
            }
        }
    }

    /// Where the finished video is at `hostTime`, the time of the refresh being drawn.
    func time(forHostTime hostTime: CFTimeInterval) -> MediaTime {
        let itemTime = output.itemTime(forHostTime: hostTime)
        return itemTime.isNumeric ? Self.mediaTime(itemTime) : Self.mediaTime(player.currentTime())
    }

    /// The frame for `hostTime` if a new one is ready, else the last one handed over.
    func frame(forHostTime hostTime: CFTimeInterval) -> (buffer: CVPixelBuffer, time: MediaTime)? {
        let itemTime = output.itemTime(forHostTime: hostTime)
        let wanted = itemTime.isNumeric ? itemTime : player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: wanted) {
            var shownAt = CMTime.invalid
            if let buffer = output.copyPixelBuffer(forItemTime: wanted, itemTimeForDisplay: &shownAt) {
                frame = (buffer, Self.mediaTime(shownAt.isNumeric ? shownAt : wanted))
            }
        }
        return frame
    }

    static func cmTime(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }

    static func mediaTime(_ time: CMTime) -> MediaTime {
        guard time.isNumeric else { return .zero }
        return MediaTime(
            nanoseconds: CMTimeConvertScale(time, timescale: 1_000_000_000, method: .roundTowardZero).value)
    }
}

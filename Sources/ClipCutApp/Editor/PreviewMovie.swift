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
    /// Frames the paused movie showed lately, so scrubbing back over them needs no seek.
    /// A frame of a 5K recording is 59 MB, so a few of those fill it; most are far smaller.
    private var recent = RecentFrames<CVPixelBuffer>(budget: 128 << 20, most: 32)
    /// The frame on show came from `recent`, not the player, whose own place is stale:
    /// nothing it hands over is shown until the next seek or play.
    private var isKeptFrame = false
    /// The last seek that finished while paused, and the time it was for. Only a frame
    /// handed over after that is known to be the one for that time: one handed over sooner
    /// may still be from an earlier seek, so it is shown but not kept.
    private var settled: (number: Int, time: MediaTime)?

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
        // Times in the finished video now point at other frames.
        recent.removeAll()
        isKeptFrame = false
        settled = nil
        seek(to: time, then: done)
        return true
    }

    var isPlaying: Bool { player.rate != 0 }

    /// Seeks to `time`, then plays. `started` runs once it is playing, unless another seek
    /// came first.
    func play(from time: MediaTime, started: @escaping @MainActor () -> Void) {
        _ = seek(to: time, keeping: false) { [weak self] in
            self?.player.rate = 1
            started()
        }
    }

    func pause() {
        player.rate = 0
    }

    /// Shows the frame at `time` in the finished video: one shown lately, at once, or else
    /// one decoded from the keyframe before it. `done` runs when it is ready, unless another
    /// seek came first. Returns true for a frame shown lately.
    @discardableResult
    func seek(to time: MediaTime, then done: @escaping @MainActor () -> Void) -> Bool {
        seek(to: time, keeping: true, then: done)
    }

    private func seek(to time: MediaTime, keeping: Bool, then done: @escaping @MainActor () -> Void) -> Bool {
        player.rate = 0
        seeks += 1
        let number = seeks
        settled = nil
        if keeping, let kept = recent.frame(at: time) {
            player.currentItem?.cancelPendingSeeks()
            frame = (kept.picture, kept.time)
            isKeptFrame = true
            Task { @MainActor [weak self] in
                guard let self, self.seeks == number else { return }
                done()
            }
            return true
        }
        isKeptFrame = false
        dropWaitingFrames()
        player.seek(to: Self.cmTime(time), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self, self.seeks == number else { return }
                if keeping {
                    self.settled = (number, time)
                    // Take the sought frame now if it is waiting, rather than at the next refresh.
                    self.takeFrame(for: Self.cmTime(time))
                }
                done()
            }
        }
        return false
    }

    /// Frames decoded for an earlier place, still waiting in the output (after a frame shown
    /// lately stood in, nothing took them), are let go before a new seek.
    private func dropWaitingFrames() {
        let end = Self.cmTime(duration)
        if output.hasNewPixelBuffer(forItemTime: end) {
            _ = output.copyPixelBuffer(forItemTime: end, itemTimeForDisplay: nil)
        }
    }

    /// Hands over the frame for `itemTime` if a new one is ready. The first one after a
    /// finished seek is kept for scrubbing back.
    private func takeFrame(for itemTime: CMTime) {
        guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var shownAt = CMTime.invalid
        guard let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shownAt) else { return }
        let time = Self.mediaTime(shownAt.isNumeric ? shownAt : itemTime)
        frame = (buffer, time)
        guard let settled, settled.number == seeks, player.rate == 0 else { return }
        recent.keep(buffer, shownAt: time, askedFor: settled.time, bytes: Self.bytes(of: buffer))
        self.settled = nil
    }

    /// The memory a frame holds. `CVPixelBufferGetDataSize` can say 0 for a frame held in
    /// an IOSurface, so it is counted from the rows.
    static func bytes(of buffer: CVPixelBuffer) -> Int {
        guard CVPixelBufferIsPlanar(buffer) else {
            let rows = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
            return max(rows, CVPixelBufferGetDataSize(buffer))
        }
        let planes = (0..<CVPixelBufferGetPlaneCount(buffer)).reduce(0) {
            $0 + CVPixelBufferGetBytesPerRowOfPlane(buffer, $1) * CVPixelBufferGetHeightOfPlane(buffer, $1)
        }
        return max(planes, CVPixelBufferGetDataSize(buffer))
    }

    /// How many frames are kept for scrubbing.
    var keptFrames: Int { recent.count }

    /// Where the finished video is at `hostTime`, the time of the refresh being drawn.
    func time(forHostTime hostTime: CFTimeInterval) -> MediaTime {
        let itemTime = output.itemTime(forHostTime: hostTime)
        return itemTime.isNumeric ? Self.mediaTime(itemTime) : Self.mediaTime(player.currentTime())
    }

    /// The frame for `hostTime` if a new one is ready, else the last one handed over.
    func frame(forHostTime hostTime: CFTimeInterval) -> (buffer: CVPixelBuffer, time: MediaTime)? {
        guard !isKeptFrame else { return frame }
        let itemTime = output.itemTime(forHostTime: hostTime)
        takeFrame(for: itemTime.isNumeric ? itemTime : player.currentTime())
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

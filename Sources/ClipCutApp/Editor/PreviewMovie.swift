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
    /// The last frame the player gave, which it may not give again when a seek ends on it.
    private var given: (buffer: CVPixelBuffer, time: MediaTime)?
    /// Counts seeks, so a finished seek can tell whether a later one replaced it.
    private var seeks = 0
    /// Frames the paused movie showed lately, so scrubbing back over them needs no seek.
    /// A frame of a 5K recording is 59 MB, so a few of those fill it; most are far smaller.
    private var recent = RecentFrames<CVPixelBuffer>(budget: 128 << 20, most: 32)
    /// The frame on show came from `recent`, not the player, whose own place is stale:
    /// nothing it hands over is shown until the next seek or play.
    private var isKeptFrame = false
    /// The places the paused player was at or was sent to, from the last seek but one that
    /// finished. A frame it hands over is the one for one of them. Nil once it has played: a
    /// late frame can then be from anywhere, so none is kept until the seek after the next.
    private var asked: [MediaTime]? = []
    /// The last seek has finished, and the place it was for.
    private var settled: MediaTime?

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
        // Times in the finished video now point at other frames, and one still waiting from
        // before is let go.
        asked = nil
        takeFrame(for: Self.cmTime(duration))
        (frame, given) = (nil, nil)
        recent.removeAll()
        isKeptFrame = false
        (asked, settled) = ([], nil)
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
    /// one decoded from the keyframe before it. `done` runs when it is ready, and again if
    /// another frame has to be drawn after that, unless another seek came first. Returns
    /// true for a frame shown lately.
    @discardableResult
    func seek(to time: MediaTime, then done: @escaping @MainActor () -> Void) -> Bool {
        seek(to: time, keeping: true, then: done)
    }

    private func seek(to time: MediaTime, keeping: Bool, then done: @escaping @MainActor () -> Void) -> Bool {
        player.rate = 0
        seeks += 1
        let number = seeks
        takeWaitingFrame()
        if let settled { asked = [settled] }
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
        let place = Self.mediaTime(player.currentTime())
        // The player's own last frame lasts at least up to where the player is. It may not
        // give it again, so after a frame shown lately has stood in it is put back here.
        if isKeptFrame, let given, given.time <= time, time <= place { frame = given }
        isKeptFrame = false
        asked = keeping ? asked.map { $0 + [place, time] } : nil
        player.seek(to: Self.cmTime(time), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self, self.seeks == number else { return }
                if keeping { self.settled = time }
                // Take the sought frame now if it is waiting, rather than at the next refresh.
                let isNew = keeping && self.takeFrame(for: Self.cmTime(time))
                done()
                guard keeping, !isNew, let given = self.given, given.buffer !== self.frame?.buffer else { return }
                // A frame shown lately is still on show. If the player gives no other in half
                // a second, its last one lasts up to here too, as on a still screen.
                try? await Task.sleep(for: .milliseconds(500))
                guard self.seeks == number, self.given?.buffer === given.buffer, given.time <= time else { return }
                self.frame = given
                done()
            }
        }
        return false
    }

    /// A frame still waiting in the output is shown before a new seek, so a steady drag shows
    /// each one that is decoded. After a frame shown lately has stood in, it is for a place
    /// left long ago, and is let go.
    private func takeWaitingFrame() {
        guard isKeptFrame else {
            takeFrame(for: player.currentTime())
            return
        }
        let shown = frame
        takeFrame(for: Self.cmTime(duration))
        frame = shown
    }

    /// Hands over the frame for `itemTime` if a new one is ready, and keeps it for scrubbing
    /// back. False if there is none.
    @discardableResult
    private func takeFrame(for itemTime: CMTime) -> Bool {
        guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return false }
        var shownAt = CMTime.invalid
        guard let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shownAt) else {
            return false
        }
        let time = Self.mediaTime(shownAt.isNumeric ? shownAt : itemTime)
        (frame, given) = ((buffer, time), (buffer, time))
        // Up to a whole nanosecond: the one a frame starts within still shows the frame before.
        let start = MediaTime(
            nanoseconds: CMTimeConvertScale(shownAt, timescale: 1_000_000_000, method: .roundTowardPositiveInfinity)
                .value)
        if let asked, shownAt.isNumeric,
            let last = PreviewMovieRules.lastKnownTime(
                shownAt: start, asked: asked, spans: segments?.map(\.at) ?? [])
        {
            recent.keep(buffer, shownAt: start, askedFor: last, bytes: Self.bytes(of: buffer))
        }
        return true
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

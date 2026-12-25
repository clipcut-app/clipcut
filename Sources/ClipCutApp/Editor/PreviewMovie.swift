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
    /// The last frame the player gave without its picture, until another one is taken. The
    /// player may not give it again either.
    private var passedOver: Handover?
    /// The last frame taken while playing, which nobody has looked at yet.
    private var played: Handover?
    /// The seek and the frame that is being decoded again, and how many frames were taken.
    private var decodingAgain: (seek: Int, at: CMTime)?
    private var taken = 0
    /// The place the paused movie was sent to, once it is there.
    private var sought: MediaTime?
    /// Sends a seek to the player, whose answer says whether it finished. Tests hold one here,
    /// as a slow decoder would.
    var sendSeek: @MainActor (AVPlayer, CMTime, @escaping @Sendable (Bool) -> Void) -> Void = { player, time, ended in
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: ended)
    }
    /// Says whether a frame came without its picture. Tests answer for a decoder that fails.
    var isEmpty: @MainActor (CVPixelBuffer) -> Bool = { PreviewMovie.isEmpty($0) }
    /// Runs when a frame that was decoded again is ready, which can be after its seek ended.
    var frameCameLate: @MainActor () -> Void = {}
    /// Runs when the player gives up. It plays nothing more: the movie has to be opened again.
    var gaveUp: @MainActor ((any Error)?) -> Void = { _ in }
    private var watch: PlayerWatch?
    /// What the player plays.
    var item: AVPlayerItem? { player.currentItem }
    /// The last seek, until the player says that it has ended.
    private var unanswered: UnansweredSeek?
    /// How long the player can be at the place of a seek, with its picture there, without saying
    /// that it has ended. Tests that hold an answer back give it longer.
    var answerLimit = Duration.milliseconds(500)
    /// Counts seeks, so a finished seek can tell whether a later one replaced it.
    private var seeks = 0
    /// The place the paused movie's picture on show was asked for. In a drag, which sends a
    /// seek at each refresh, that is behind the place it was last sent to. Nil from the start
    /// of play until the next picture is there.
    var shownFor: MediaTime? { shownSeek?.time }
    private var shownSeek: SentSeek?
    /// The last seek sent to the player, and the one before it.
    private var sent: (last: SentSeek?, before: SentSeek?)

    private struct UnansweredSeek {
        let time: MediaTime
        /// When the player was first seen at `time`. It says it is there before it has the
        /// picture, which in a large recording can take over half a second more.
        var arrived: ContinuousClock.Instant?
        /// When the picture for `time` starts, looked up once the answer is late.
        var starts: [MediaTime]?
        var isLookingUp = false
        /// Ends it. Takes whether the player said so.
        let end: @MainActor (Bool) -> Void
    }

    private struct SentSeek {
        let number: Int
        let time: MediaTime
    }
    /// Frames the paused movie showed lately, so scrubbing back over them needs no seek.
    /// A frame of a 5K recording is 59 MB, so a few of those fill it; most are far smaller.
    private var recent = RecentFrames<CVPixelBuffer>(budget: 128 << 20, most: 32)
    /// The frame on show came from `recent`, not the player, whose own place is stale:
    /// nothing it hands over is shown until the next seek or play.
    private var isKeptFrame = false
    /// Where the paused player was lately. A frame it hands over is for one of these places.
    private var asked = AskedPlaces()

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
        watch = PlayerWatch(player, item, ending: AVPlayerItem.failedToPlayToEndTimeNotification) { [weak self] in
            Task { @MainActor [weak self] in
                // The one before this is of no interest any more.
                guard let self, self.item === item else { return }
                gaveUp(item.error ?? player.error)
            }
        }
        segments = placed
        duration = Self.mediaTime(composition.duration)
        // Times in the finished video now point at other frames, and one still waiting from
        // before is let go.
        takeFrame(for: Self.cmTime(duration))
        (frame, given, passedOver, played) = (nil, nil, nil, nil)
        recent.removeAll()
        isKeptFrame = false
        asked = AskedPlaces()
        (shownSeek, sent) = (nil, (nil, nil))
        seek(to: time, then: done)
        return true
    }

    var isPlaying: Bool { player.rate != 0 }

    /// Whether the player has stopped at the end. It also stops where it runs out of frames or
    /// fails.
    var hasEnded: Bool {
        !isPlaying && PreviewMovieRules.isEnd(Self.mediaTime(player.currentTime()), of: duration)
    }

    /// Seeks to `time`, then plays. `started` runs once it is playing, unless another seek
    /// came first. The frames kept for scrubbing are the output's own buffers, so they are
    /// given back first.
    func play(from time: MediaTime, started: @escaping @MainActor () -> Void) {
        _ = seek(to: time, keeping: false) { [weak self] in
            self?.player.rate = 1
            started()
        }
        letGoOfKeptFrames()
    }

    /// Frees the frames kept for scrubbing. The one on show stays.
    func letGoOfKeptFrames() {
        recent.removeAll()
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
        checkPlayedFrame()
        takeWaitingFrame()
        if keeping, let kept = recent.frame(at: time) {
            player.currentItem?.cancelPendingSeeks()
            unanswered = nil
            frame = (kept.picture, kept.time)
            isKeptFrame = true
            shownSeek = SentSeek(number: number, time: time)
            Task { @MainActor [weak self] in
                guard let self, self.seeks == number else { return }
                done()
            }
            return true
        }
        // The player may not give its last frame again when the seek ends on it, so while a
        // frame shown lately is still on show, it is put back if it can be the one for `time`.
        if let given, PreviewMovieRules.isNearer(given.time, than: frame?.time, to: time) { frame = given }
        isKeptFrame = false
        sought = nil
        let seek = SentSeek(number: number, time: time)
        if keeping {
            asked.sent(to: time, from: Self.mediaTime(player.currentTime()))
            sent = (seek, sent.last)
        } else {
            asked.played()
            (shownSeek, sent) = (nil, (nil, nil))
        }
        let item = item
        let end: @MainActor (Bool) -> Void = { [weak self] isAnswer in
            guard let self, self.item === item else { return }
            // It may have ended after a later one was sent.
            if keeping { shows(seek) }
            guard seeks == number else { return }
            let hadEnded = unanswered == nil
            unanswered = nil
            if keeping {
                if isAnswer { asked.finished() }
                sought = time
                // Take the sought frame now if it is waiting, rather than at the next refresh.
                takeFrame(for: Self.cmTime(time))
                decodePassedOver(for: time)
            } else if hadEnded {
                // It plays already, or was paused since.
                return
            }
            done()
        }
        unanswered = UnansweredSeek(time: time, end: end)
        sendSeek(player, Self.cmTime(time)) { finished in
            guard finished else { return }
            Task { @MainActor in end(true) }
        }
        return false
    }

    /// Ends a seek that the player has made, picture and all, but says nothing about. That
    /// happens about once in a thousand seeks, when one is sent just as the one before
    /// it ends. Without this the preview would wait until the next seek, and play would not start.
    private func endUnansweredSeek() {
        guard let seek = unanswered else { return }
        // The movie can end before the project does, and the player may go no further.
        let place = player.currentTime()
        let isThere = [seek.time, min(seek.time, duration)].contains {
            abs((place - Self.cmTime($0)).seconds) < 0.001
        }
        guard isThere else {
            unanswered?.arrived = nil
            return
        }
        let now = ContinuousClock.now
        guard let arrived = seek.arrived else {
            unanswered?.arrived = now
            return
        }
        guard now - arrived >= answerLimit, let last = passedOver.map({ Self.mediaTime($0.shownAt) }) ?? given?.time
        else { return }
        guard let starts = seek.starts else {
            if !seek.isLookingUp { lookUpPictureStarts(at: seek.time) }
            return
        }
        if starts.contains(where: { max($0, last) - min($0, last) <= Self.clockTolerance }) { seek.end(false) }
    }

    /// Looks up when the picture for the last seek starts, for a later refresh to use. In the
    /// background, since a disk that has stopped answering can be why the picture is late.
    private func lookUpPictureStarts(at time: MediaTime) {
        guard let span = PreviewMovieRules.span(at: time, in: segments ?? []) else { return }
        unanswered?.isLookingUp = true
        let (number, recording) = (seeks, Recorded(asset: asset, track: track))
        Task { @MainActor [weak self] in
            let starts = await Self.inBackground { Self.pictureStarts(recording, at: time, in: span) }
            guard let self, seeks == number else { return }
            unanswered?.starts = starts
        }
    }

    /// When the picture for `time` starts, as the player can give it: rounded to the movie's
    /// clock, and before the splice if a cut left only its end.
    nonisolated private static func pictureStarts(
        _ recording: Recorded, at time: MediaTime, in span: PlacedSpan
    ) -> [MediaTime] {
        let source = PreviewMovieRules.sourceTime(at: time, in: span)
        return [source, source + clockTolerance].flatMap { place -> [MediaTime] in
            guard let start = frameStart(in: recording.track, at: place) else { return [] }
            let recorded = roundedUp(start)
            return [PreviewMovieRules.shownAt(recorded, in: span), span.at + (recorded - span.source.start)]
        }
    }

    /// A frame still waiting in the output is shown before a new seek, so a steady drag shows
    /// each one that is decoded. After a frame shown lately has stood in, it is for a place
    /// left long ago, and is let go.
    private func takeWaitingFrame() {
        guard isKeptFrame else {
            let before = taken
            takeFrame(for: player.currentTime())
            if taken > before { shows(sent.last) }
            return
        }
        let shown = frame
        takeFrame(for: Self.cmTime(duration))
        frame = shown
    }

    /// The picture on show is for `seek`, unless it is already for a later one.
    private func shows(_ seek: SentSeek?) {
        guard let seek, seek.number > shownSeek?.number ?? 0 else { return }
        shownSeek = seek
    }

    /// The movie has stopped on a frame taken while playing. If that has no picture, it is
    /// passed over like any other.
    private func checkPlayedFrame() {
        guard let last = played else { return }
        played = nil
        guard isEmpty(last.buffer) else { return }
        (frame, given, passedOver) = (nil, nil, last)
    }

    /// Hands over the frame for `itemTime` if a new one is ready, and keeps it for scrubbing
    /// back. One without its picture is passed over, so the frame before it stays on show.
    ///
    /// While playing, a frame is shown without a look at its pixels: that can copy all of
    /// them from the GPU's memory, and the next frame is there in a moment.
    private func takeFrame(for itemTime: CMTime) {
        guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var shownAt = CMTime.invalid
        guard let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &shownAt) else { return }
        let handover = Handover(buffer: buffer, shownAt: shownAt)
        let playing = isPlaying
        guard playing || !isEmpty(buffer) else {
            if shownAt.isNumeric { passedOver = handover }
            return
        }
        take(buffer, for: itemTime, shownAt: shownAt)
        if playing, shownAt.isNumeric { played = handover }
    }

    private func take(_ buffer: CVPixelBuffer, for itemTime: CMTime, shownAt: CMTime) {
        taken += 1
        (passedOver, played) = (nil, nil)
        let time = Self.mediaTime(shownAt.isNumeric ? shownAt : itemTime)
        (frame, given) = ((buffer, time), (buffer, time))
        // Up to a whole nanosecond: the one a frame starts within still shows the frame before.
        let start = Self.roundedUp(shownAt)
        if let asked = asked.times, shownAt.isNumeric,
            let last = PreviewMovieRules.lastKnownTime(
                shownAt: start, asked: asked, spans: segments?.map(\.at) ?? [])
        {
            recent.keep(buffer, shownAt: start, askedFor: last, bytes: Self.bytes(of: buffer))
        }
    }

    private struct Handover {
        let buffer: CVPixelBuffer
        let shownAt: CMTime
    }

    /// Once the paused movie has reached `time`: if the last frame it gave was passed over,
    /// reads the one for `time` from the recording, up to twice, and shows it unless the
    /// movie has moved on or given another frame. One that has no picture then either is
    /// shown as it is.
    private func decodePassedOver(for time: MediaTime) {
        guard let empty = passedOver, let span = PreviewMovieRules.span(at: time, in: segments ?? []) else { return }
        if let now = decodingAgain, now.seek == seeks, now.at == empty.shownAt { return }
        decodingAgain = (seeks, empty.shownAt)
        let (seek, before) = (seeks, taken)
        let recording = Recorded(asset: asset, track: track)
        Task { @MainActor [weak self] in
            var last = (buffer: empty.buffer, time: Self.mediaTime(empty.shownAt))
            for _ in 0..<2 {
                let found = await Self.decode(
                    recording, showing: time, in: span, givenAt: Self.mediaTime(empty.shownAt))
                guard let self, self.seeks == seek, self.taken == before, !self.isPlaying else { return }
                guard let found else { continue }
                last = (found.buffer, found.shownAt)
                guard !self.isEmpty(found.buffer) else { continue }
                self.take(found.buffer, for: Self.cmTime(time), shownAt: Self.cmTime(found.shownAt))
                self.frameCameLate()
                return
            }
            guard let self else { return }
            (self.frame, self.given, self.passedOver) = (last, last, nil)
            self.frameCameLate()
        }
    }

    private struct Decoded: @unchecked Sendable {
        let buffer: CVPixelBuffer
        /// When it starts showing in the finished video.
        let shownAt: MediaTime
    }

    /// The recording's movie, for reading on another thread. Neither part changes.
    private struct Recorded: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
    }

    /// The frame the finished video shows at `time`, which is in `span`, from a decoder of
    /// its own. The player said the frame starts at `givenAt`.
    private static func decode(
        _ recording: Recorded, showing time: MediaTime, in span: PlacedSpan, givenAt: MediaTime
    ) async -> Decoded? {
        await inBackground { read(recording, showing: time, in: span, givenAt: givenAt) }
    }

    /// Reads the recording's file. The wait is on a queue, not on a thread that Swift tasks share.
    private static func inBackground<Found: Sendable>(_ read: @escaping @Sendable () -> Found) async -> Found {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: read()) }
        }
    }

    /// A movie's clock rounds the times of its frames, so the player can already give one that
    /// the index has starting this much after the time asked for.
    nonisolated private static let clockTolerance = MediaTime(nanoseconds: 20_000)

    /// When the frame showing at a time in the recording starts, from the movie's index.
    nonisolated private static func frameStart(in track: AVAssetTrack, at source: MediaTime) -> CMTime? {
        let cursor = track.makeSampleCursor(presentationTimeStamp: cmTime(source))
        guard let start = cursor?.presentationTimeStamp, start.isNumeric, start >= .zero else { return nil }
        return start
    }

    /// In whole nanoseconds. Up: a frame that starts within one is not on show at its start.
    nonisolated private static func roundedUp(_ start: CMTime) -> MediaTime {
        MediaTime(
            nanoseconds: CMTimeConvertScale(start, timescale: 1_000_000_000, method: .roundTowardPositiveInfinity)
                .value)
    }

    /// Reads the recording itself, not the joined video: there, a frame that a cut left only
    /// the end of starts before its splice, in other footage.
    nonisolated private static func read(
        _ recording: Recorded, showing time: MediaTime, in span: PlacedSpan, givenAt: MediaTime
    ) -> Decoded? {
        /// The frame showing at a time in the recording, from the movie's index of frames.
        func frame(at source: MediaTime) -> (start: CMTime, shownAt: MediaTime)? {
            guard let start = frameStart(in: recording.track, at: source) else { return nil }
            return (start, PreviewMovieRules.shownAt(roundedUp(start), in: span))
        }
        let tolerance = clockTolerance
        let source = PreviewMovieRules.sourceTime(at: time, in: span)
        var showing = frame(at: source)
        if let next = frame(at: source + tolerance), next.shownAt > time,
            next.shownAt <= givenAt + tolerance, givenAt <= next.shownAt + tolerance
        {
            showing = (next.start, time)
        }
        guard let found = showing, let reader = try? AVAssetReader(asset: recording.asset) else { return nil }
        let output = AVAssetReaderTrackOutput(
            track: recording.track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: found.start, duration: .positiveInfinity)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            // A sample can be a marker with no picture.
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            // Another frame would be another picture.
            let away = (CMSampleBufferGetPresentationTimeStamp(sample) - found.start).seconds
            return abs(away) < tolerance.seconds ? Decoded(buffer: buffer, shownAt: found.shownAt) : nil
        }
        return nil
    }

    /// Whether a decoded BGRA frame has no picture. Now and then the system's decoder gives
    /// one that is zero in every byte, with no error. A recording has no transparency, so the
    /// first pixel of any other frame settles it.
    static func isEmpty(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        return (0..<CVPixelBufferGetHeight(buffer)).allSatisfy { y in
            (0..<width).allSatisfy { base.load(fromByteOffset: y * row + $0 * 4 + 3, as: UInt8.self) == 0 }
        }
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
        let before = taken
        takeFrame(for: itemTime.isNumeric ? itemTime : player.currentTime())
        // Nothing says which seek a picture is from. Until the last one ends, it is taken to be
        // from the one before, so what is drawn over it is never ahead of it.
        if taken > before, !isPlaying { shows(sent.before) }
        endUnansweredSeek()
        if let sought, !isPlaying { decodePassedOver(for: sought) }
        return frame
    }

    nonisolated static func cmTime(_ time: MediaTime) -> CMTime {
        CMTime(value: time.nanoseconds, timescale: 1_000_000_000)
    }

    static func mediaTime(_ time: CMTime) -> MediaTime {
        guard time.isNumeric else { return .zero }
        return MediaTime(
            nanoseconds: CMTimeConvertScale(time, timescale: 1_000_000_000, method: .roundTowardZero).value)
    }
}

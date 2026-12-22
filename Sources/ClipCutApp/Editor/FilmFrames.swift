import AVFoundation
import ClipCutCore
import Observation

/// A frame read for the film.
struct FilmPicture {
    let image: CGImage
    /// The moment of the recording it was taken from.
    let from: MediaTime
    /// The earliest moment that was allowed when it was read.
    let earliest: MediaTime

    /// The picture, of those read by the moment each was asked for, that shows at `place`:
    /// its own, or one read for a moment nearby, so the frames stay while the film slides or
    /// is scrolled. `inOrder` keeps the moments in order from one place to the next.
    static func shown(
        at place: FilmFramePlace, of pictures: [MediaTime: FilmPicture], inOrder: inout [MediaTime]?
    ) -> FilmPicture? {
        func canShow(_ moment: MediaTime) -> Bool {
            pictures[moment].map { place.canShow(from: $0.from, earliest: $0.earliest) } ?? false
        }
        if canShow(place.moment) { return pictures[place.moment] }
        let moments = inOrder ?? pictures.keys.sorted()
        inOrder = moments
        return FilmFrameLayout.standIn(for: place, among: moments, where: canShow).flatMap { pictures[$0] }
    }
}

/// Frames from the recording for the film: small pictures, read as their places come into
/// view and kept, so scrolling back costs nothing.
@MainActor @Observable
final class FilmFrames {
    /// The pictures read so far, by the moment each was asked for.
    private(set) var pictures: [MediaTime: FilmPicture] = [:]
    /// What could not be read, by its moment and the earliest one allowed: what failed while
    /// the video played has new tries once it is paused. Nil is a movie that did not open.
    @ObservationIgnored private var tries = FilmFrameTries<[MediaTime]?>()
    /// Runs until what failed is tried again.
    @ObservationIgnored private(set) var pausing: Task<Void, Never>?
    /// The places in view, as last told.
    @ObservationIgnored private var wanted: [FilmFramePlace] = []
    /// The one read that runs at a time. It ends when every place in view has its frame.
    @ObservationIgnored private(set) var reading: Task<Void, Never>?
    @ObservationIgnored private var generator: AVAssetImageGenerator?
    /// Gives the movie's file, as last told.
    @ObservationIgnored private var file: @MainActor () throws -> URL = { throw CocoaError(.fileNoSuchFile) }
    /// Holds the movie for as long as its track is read: a track does not keep its asset.
    @ObservationIgnored private var asset: AVURLAsset?
    /// How many bytes the pictures take, and the most they may. A view's worth is a few
    /// megabytes at the most.
    @ObservationIgnored private var bytes = 0
    private let budget: Int
    private let pause: Duration
    private let read: Reader

    typealias Reader = @MainActor (CMTime, AVAssetImageGenerator) async -> Read?

    init(budget: Int = 24 << 20, pause: Duration = .seconds(1), read: @escaping Reader = FilmFrames.read) {
        self.budget = budget
        self.pause = pause
        self.read = read
    }

    /// Reads the frames `places` lack, from left to right. A view that changes before its
    /// frames are read gives way to the new one after the frame being read: frames are
    /// read one at a time and always for the newest view. `file` gives the movie until it
    /// has opened.
    func show(_ places: [FilmFramePlace], file: @escaping @MainActor () throws -> URL) {
        wanted = places
        self.file = file
        start()
    }

    private func start() {
        guard reading == nil else { return }
        guard next() != nil, generator != nil || tries.canTry(nil) else { return tryAgainLater() }
        // Held for one frame at a time, so a window that closes stops the reading.
        reading = Task { [weak self] in while await self?.readNext() == true {} }
    }

    /// After a pause, tries what failed again, if there is any in view with tries left.
    private func tryAgainLater() {
        guard pausing == nil, tries.isWaiting(nil) || wanted.contains(where: { tries.isWaiting(Self.key($0)) }) else {
            return
        }
        pausing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard let self else { return }
            pausing = nil
            tries.startRound()
            start()
        }
    }

    /// The first place in view whose frame is still to read. A picture read when an
    /// earlier frame could stand for its moment is read again once the film is zoomed
    /// in, unless it is late enough as it is.
    private func next() -> FilmFramePlace? {
        wanted.first { place in
            guard tries.canTry(Self.key(place)) else { return false }
            guard let had = pictures[place.moment] else { return true }
            return had.from < place.earliest && had.earliest < place.earliest
        }
    }

    /// Reads one frame, and says whether to go on. The movie is opened first if it is not yet.
    private func readNext() async -> Bool {
        if generator == nil {
            let opened = try? await Self.open(file)
            (generator, asset) = (opened?.generator, opened?.asset)
            if opened == nil { tries.failed(nil) }
        }
        guard let generator, hasRoom(), let place = next() else {
            // Cleared in the same step as the last look for a place, so a view told of
            // after it starts a new read.
            reading = nil
            tryAgainLater()
            return false
        }
        generator.requestedTimeToleranceBefore = PreviewMovie.cmTime(place.moment - place.earliest)
        let got = await read(PreviewMovie.cmTime(place.moment), generator)
        guard let got, !Self.isEmpty(got.image) else {
            // The picture it had stays. It shows only where it can't be of cut footage.
            tries.failed(Self.key(place))
            return true
        }
        tries.succeeded(Self.key(place))
        bytes += Self.bytes(of: got.image) - (pictures[place.moment].map { Self.bytes(of: $0.image) } ?? 0)
        pictures[place.moment] = FilmPicture(
            image: got.image, from: PreviewMovie.mediaTime(got.from), earliest: place.earliest)
        return true
    }

    private static func key(_ place: FilmFramePlace) -> [MediaTime] { [place.moment, place.earliest] }

    /// Whether another picture can be kept. Over the budget, those not in view go first.
    private func hasRoom() -> Bool {
        guard bytes >= budget else { return true }
        let shown = Set(wanted.map(\.moment))
        pictures = pictures.filter { shown.contains($0.key) }
        bytes = pictures.values.reduce(0) { $0 + Self.bytes(of: $1.image) }
        return bytes < budget
    }

    /// Whether every pixel is see-through: a frame the system's decoder gave without its
    /// picture, which it does now and then with no error. A recording has no transparency.
    static func isEmpty(_ image: CGImage) -> Bool {
        guard image.bitsPerPixel == 32, let pixels = image.dataProvider?.data as Data? else { return false }
        let alpha: Int
        let isLittle = image.bitmapInfo.contains(.byteOrder32Little)
        switch image.alphaInfo {
        case .premultipliedFirst, .first: alpha = isLittle ? 3 : 0
        case .premultipliedLast, .last: alpha = isLittle ? 0 : 3
        default: return false
        }
        guard pixels.count >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return false }
        return (0..<image.height).allSatisfy { y in
            (0..<image.width).allSatisfy { pixels[y * image.bytesPerRow + $0 * 4 + alpha] == 0 }
        }
    }

    private static func bytes(of image: CGImage) -> Int { image.bytesPerRow * image.height }

    /// The movie's frames as pictures for a place at 2x, on any display: the window can move
    /// to a sharper one, and a view's worth is small either way. The file and its track
    /// pass the same checks as the preview's movie, and only that track is read: a reader
    /// given the whole movie would draw every video track in it.
    private static func open(_ file: @MainActor () throws -> URL) async throws
        -> (generator: AVAssetImageGenerator, asset: AVURLAsset)
    {
        let asset = PreviewMovie.asset(at: try file())
        let track = try await PreviewMovie.videoTrack(of: asset)
        let range = try await track.load(.timeRange)
        guard range.start.isNumeric, range.duration.isNumeric else { throw CocoaError(.fileReadCorruptFile) }
        let movie = AVMutableComposition()
        guard
            let only = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        // At the same times as in the movie, so a moment of the recording is a moment here.
        // A track that starts late keeps its gap, as in the preview.
        if range.start > .zero { only.insertEmptyTimeRange(CMTimeRange(start: .zero, end: range.start)) }
        try only.insertTimeRange(range, of: track, at: range.start)
        let generator = AVAssetImageGenerator(asset: movie)
        generator.requestedTimeToleranceAfter = .zero
        let height = 2 * FilmFrameLayout.height
        // A place is at most four times as wide as it is tall.
        generator.maximumSize = CGSize(width: 4 * height, height: height)
        return (generator, asset)
    }

    struct Read: @unchecked Sendable {
        let image: CGImage
        let from: CMTime
    }

    static func read(_ time: CMTime, with generator: AVAssetImageGenerator) async -> Read? {
        await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { @Sendable image, from, _ in
                continuation.resume(returning: image.map { Read(image: $0, from: from) })
            }
        }
    }
}

import AVFoundation
import ClipCutCore
import Observation

/// Frames from the recording for the film: small pictures, read as their places come into
/// view and kept, so scrolling back costs nothing.
@MainActor @Observable
final class FilmFrames {
    /// The pictures read so far, by the moment each was asked for.
    private(set) var images: [MediaTime: CGImage] = [:]
    /// For each picture, the moment of the recording it was taken from, and the earliest
    /// moment that was allowed when it was read.
    @ObservationIgnored private var taken: [MediaTime: (from: MediaTime, earliest: MediaTime)] = [:]
    /// Moments that could not be read. They are not tried again.
    @ObservationIgnored private var failed: Set<MediaTime> = []
    /// The places in view, as last told.
    @ObservationIgnored private var wanted: [FilmFramePlace] = []
    /// The one read that runs at a time. It ends when every place in view has its frame.
    @ObservationIgnored private(set) var reading: Task<Void, Never>?
    @ObservationIgnored private var generator: AVAssetImageGenerator?
    /// The movie is opened once. One that does not open leaves the places empty.
    @ObservationIgnored private var isOpened = false
    /// Holds the movie for as long as its track is read: a track does not keep its asset.
    @ObservationIgnored private var asset: AVURLAsset?
    /// How many bytes the pictures take, and the most they may. A view's worth is a few
    /// megabytes at the most.
    @ObservationIgnored private var bytes = 0
    private let budget: Int

    init(budget: Int = 24 << 20) {
        self.budget = budget
    }

    /// Reads the frames `places` lack, from left to right. A view that changes before its
    /// frames are read gives way to the new one after the frame being read: frames are
    /// read one at a time and always for the newest view. `file` gives the movie the
    /// first time, and `pixelHeight` is how tall a frame is drawn.
    func show(_ places: [FilmFramePlace], pixelHeight: Double, file: @escaping @MainActor () throws -> URL) {
        wanted = places
        guard reading == nil, generator != nil || !isOpened, next() != nil else { return }
        reading = Task { [weak self] in await self?.readWanted(pixelHeight: pixelHeight, file: file) }
    }

    /// The first place in view whose frame is still to read. A picture read when an
    /// earlier frame could stand for its moment is read again once the film is zoomed
    /// in, unless it is late enough as it is.
    private func next() -> FilmFramePlace? {
        wanted.first { place in
            guard !failed.contains(place.moment) else { return false }
            guard let had = taken[place.moment] else { return true }
            return had.from < place.earliest && had.earliest < place.earliest
        }
    }

    private func readWanted(pixelHeight: Double, file: @MainActor () throws -> URL) async {
        // Cleared in the same step as the last look for a place, so a view told of after
        // it starts a new read.
        defer { reading = nil }
        if !isOpened {
            isOpened = true
            let opened = try? await Self.open(file, pixelHeight: pixelHeight)
            (generator, asset) = (opened?.generator, opened?.asset)
        }
        guard let generator else { return }
        while hasRoom(), let place = next() {
            generator.requestedTimeToleranceBefore = PreviewMovie.cmTime(place.moment - place.earliest)
            guard let got = await Self.read(PreviewMovie.cmTime(place.moment), with: generator) else {
                if failed.count >= 4096 { failed.removeAll() }
                failed.insert(place.moment)
                continue
            }
            bytes += Self.bytes(of: got.image) - (images[place.moment].map(Self.bytes) ?? 0)
            images[place.moment] = got.image
            taken[place.moment] = (PreviewMovie.mediaTime(got.from), place.earliest)
        }
    }

    /// Whether another picture can be kept. Over the budget, those not in view go first.
    private func hasRoom() -> Bool {
        guard bytes >= budget else { return true }
        let shown = Set(wanted.map(\.moment))
        images = images.filter { shown.contains($0.key) }
        taken = taken.filter { shown.contains($0.key) }
        bytes = images.values.reduce(0) { $0 + Self.bytes(of: $1) }
        return bytes < budget
    }

    private static func bytes(of image: CGImage) -> Int { image.bytesPerRow * image.height }

    /// The movie's frames as pictures no taller than `pixelHeight`. The file and its track
    /// pass the same checks as the preview's movie, and only that track is read: a reader
    /// given the whole movie would draw every video track in it.
    private static func open(_ file: @MainActor () throws -> URL, pixelHeight: Double) async throws
        -> (generator: AVAssetImageGenerator, asset: AVURLAsset)
    {
        let asset = PreviewMovie.asset(at: try file())
        let track = try await PreviewMovie.videoTrack(of: asset)
        let (range, transform) = try await track.load(.timeRange, .preferredTransform)
        let movie = AVMutableComposition()
        guard
            let only = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadUnknown) }
        // At the same times as in the movie, so a moment of the recording is a moment here.
        // A track that starts late keeps its gap, as in the preview.
        if range.start > .zero { only.insertEmptyTimeRange(CMTimeRange(start: .zero, end: range.start)) }
        try only.insertTimeRange(range, of: track, at: range.start)
        only.preferredTransform = transform
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = .zero
        let drawn = pixelHeight.isFinite ? pixelHeight : 0
        let height = min(max(drawn, FilmFrameLayout.height), 4 * FilmFrameLayout.height)
        // A place is at most four times as wide as it is tall.
        generator.maximumSize = CGSize(width: 4 * height, height: height)
        return (generator, asset)
    }

    private struct Read: @unchecked Sendable {
        let image: CGImage
        let from: CMTime
    }

    private static func read(_ time: CMTime, with generator: AVAssetImageGenerator) async -> Read? {
        await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { @Sendable image, from, _ in
                continuation.resume(returning: image.map { Read(image: $0, from: from) })
            }
        }
    }
}

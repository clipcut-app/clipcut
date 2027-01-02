import AVFoundation
import Foundation
import SymlCapture
import SymlCore

/// A recording that was cut short, by a crash or a full disk: a package with its movie and
/// no project. This only looks. `RecordingRecovery` makes the project, once the person who
/// opened it says so: a package without a project can also be a recording that was
/// discarded just before Syml quit.
enum CutShortRecording {
    enum State: Equatable, Sendable {
        /// The movie plays for `length`, up to where it was cut short.
        case recoverable(length: MediaTime)
        /// Its files changed a moment ago, or while the question was on screen. On a shared
        /// drive another Mac may still be recording into the package.
        case mayBeRecording
        /// This run of Syml is recording into the package, or gave up on its movie and may
        /// still write to it.
        case beingWritten
        /// It was cut short before any of its movie could be played.
        case empty
        /// A recovery could not write the project. The disk may still be full.
        case notWritten
        /// It could not be moved to the Trash. Not every volume has one.
        case notTrashed
    }

    /// How long a recording's files must have been left alone. A recording under way
    /// writes some of its movie, or a pointer event, more often than this.
    static let quietTime: TimeInterval = 60

    /// What the package at `url` holds. Nil if it is not a recording that was cut short, or
    /// its movie can't be read. Changes nothing.
    static func state(of url: URL, now: Date = Date()) async -> State? {
        // Only what a recovery takes: a package by its own name, with no links inside.
        let package = url.resolvingSymlinksInPath()
        let movie = package.appendingPathComponent(Recorder.videoPath)
        let media = movie.deletingLastPathComponent()
        guard ProjectFile.readableExtensions.contains(package.pathExtension.lowercased()), hasNoProject(package),
            info(of: media).kind == S_IFDIR
        else { return nil }
        if RecordingRecovery.isBeingWritten(package) { return .beingWritten }

        // A recording makes the folders first, and the movie with its first frame.
        let hasNoMovie = info(of: movie).isMissing
        let written = hasNoMovie ? [package, media] : [movie]
        // The clock of a shared drive can be ahead of this Mac's, so a time just to come is
        // recent too.
        let isRecent = (written + [package.appendingPathComponent(Recorder.eventsPath)])
            .compactMap { info(of: $0).modified }
            .contains { abs(now.timeIntervalSince($0)) < quietTime }
        if isRecent { return .mayBeRecording }
        if hasNoMovie { return .empty }

        guard info(of: movie).kind == S_IFREG else { return nil }
        // Only a movie that surely holds nothing is called empty.
        guard let length = try? await Self.length(of: movie) else { return hasNoIndex(movie) ? .empty : nil }
        return length > .zero ? .recoverable(length: length) : .empty
    }

    /// Whether nothing is in the project's place. A link there counts as something, also one that
    /// leads nowhere.
    private static func hasNoProject(_ package: URL) -> Bool {
        info(of: package.appendingPathComponent(ProjectFile.fileName)).isMissing
    }

    /// Whether the package at `url` has a project by now. Reads the disk, off the main actor.
    @concurrent static func hasProject(_ url: URL) async -> Bool { !hasNoProject(url.resolvingSymlinksInPath()) }

    /// How much of the movie plays, read as the preview reads it. Zero if there is nothing.
    @MainActor private static func length(of movie: URL) async throws -> MediaTime {
        let asset = PreviewMovie.asset(at: movie)
        _ = try await PreviewMovie.videoTrack(of: asset)
        return max(.zero, PreviewMovie.mediaTime(try await asset.load(.duration)))
    }

    /// Which package it is, the size of its movie and when that was last written to. These
    /// change every few seconds while something records, whatever the clocks say.
    static func stamp(of url: URL) -> Stamp {
        let package = url.resolvingSymlinksInPath()
        let movie = info(of: package.appendingPathComponent(Recorder.videoPath))
        return Stamp(package: .init(of: package), size: movie.size, modified: movie.modified)
    }

    struct Stamp: Equatable {
        var package: EditorPackage.Identity?
        var size: Int64
        var modified: Date?
    }

    /// What is at a path, without following a link there.
    private struct Info {
        var isMissing = false
        var kind: mode_t?
        var size: Int64 = 0
        var modified: Date?
    }

    private static func info(of url: URL) -> Info {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return Info(isMissing: errno == ENOENT) }
        let time = info.st_mtimespec
        return Info(
            kind: info.st_mode & S_IFMT, size: Int64(info.st_size),
            modified: Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9))
    }

    /// Whether the movie surely has nothing to play: the index that players need, its `moov`
    /// atom, is nowhere in it. It is written with the first fragment, so a movie cut short
    /// before that has frames nothing can find. A movie that has one, or is too long to look
    /// through, may only have failed to load.
    private static func hasNoIndex(_ movie: URL) -> Bool {
        guard let bytes = try? BoundedFile.contents(of: movie, limit: longestWithoutIndex) else { return false }
        guard !bytes.isEmpty else { return true }
        return bytes.dropFirst(4).starts(with: Data("ftyp".utf8)) && bytes.range(of: Data("moov".utf8)) == nil
    }

    /// Far more than the two seconds before a recording's first fragment.
    private static let longestWithoutIndex = 64 * 1024 * 1024
}

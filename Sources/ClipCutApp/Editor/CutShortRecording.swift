import AVFoundation
import ClipCutCapture
import ClipCutCore
import Foundation

/// A recording that was cut short, by a crash or a full disk: a package with its movie and
/// no project. This only looks. `RecordingRecovery` makes the project, once the person who
/// opened it says so: a package without a project can also be a recording that was
/// discarded just before ClipCut quit.
enum CutShortRecording {
    enum State: Equatable, Sendable {
        /// The movie plays for `length`, up to where it was cut short.
        case recoverable(length: MediaTime)
        /// Its files changed a moment ago, or while the question was on screen. On a shared
        /// drive another Mac may still be recording into the package.
        case mayBeRecording
        /// This run of ClipCut is recording into the package, or gave up on its movie and may
        /// still write to it. Only a recovery finds this out.
        case beingWritten
        /// It was cut short before any of its movie could be played.
        case empty
        /// A recovery could not write the project. The disk may still be full.
        case notWritten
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
        // Anything in the project's place counts, also a link that leads nowhere.
        guard package.pathExtension == ProjectFile.packageExtension,
            info(of: package.appendingPathComponent(ProjectFile.fileName)).isMissing,
            info(of: media).kind == S_IFDIR
        else { return nil }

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

        guard info(of: movie).kind == S_IFREG, let isPlayable = hasIndex(movie) else { return nil }
        guard isPlayable else { return .empty }
        guard let length = try? await Self.length(of: movie) else { return nil }
        return length > .zero ? .recoverable(length: length) : .empty
    }

    /// How much of the movie plays, read as the preview reads it. Zero if there is nothing.
    @MainActor private static func length(of movie: URL) async throws -> MediaTime {
        let asset = PreviewMovie.asset(at: movie)
        _ = try await PreviewMovie.videoTrack(of: asset)
        return max(.zero, PreviewMovie.mediaTime(try await asset.load(.duration)))
    }

    /// The size of the movie and when it was last written to. It changes every few seconds
    /// while something records, whatever the clocks say.
    static func stamp(of url: URL) -> Stamp {
        let movie = info(of: url.resolvingSymlinksInPath().appendingPathComponent(Recorder.videoPath))
        return Stamp(size: movie.size, modified: movie.modified)
    }

    struct Stamp: Equatable {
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

    /// Whether the movie has the index that players need (its `moov` atom), whole. It is
    /// written with the first fragment, so a movie cut short before that has frames nothing
    /// can find. Nil if the file is not a movie.
    private static func hasIndex(_ movie: URL) -> Bool? {
        guard let file = try? FileHandle(forReadingFrom: movie) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        if size == 0 { return false }
        var offset: UInt64 = 0
        // The index is among the first few atoms. A file with more before it is left to AVFoundation.
        for _ in 0..<64 {
            guard (try? file.seek(toOffset: offset)) != nil else { return nil }
            let header = [UInt8]((try? file.read(upToCount: 16)) ?? Data())
            let kind = header.dropFirst(4).prefix(4)
            if offset == 0, !kind.elementsEqual("ftyp".utf8) { return nil }
            guard header.count >= 8 else { return false }
            var length = number(header[0..<4])
            if length == 1, header.count == 16 { length = number(header[8..<16]) }
            // An atom still being written has no length yet, or one that passes the end.
            guard length >= 8, length <= size - offset else { return false }
            if kind.elementsEqual("moov".utf8) { return true }
            offset += length
        }
        return true
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }
}

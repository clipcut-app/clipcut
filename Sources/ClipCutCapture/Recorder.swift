import ClipCutCore
import CoreVideo
import Foundation

public enum RecordingError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Something is already at the destination. A recording never replaces anything.
    case destinationExists
    case cannotCreatePackage(String)
    /// Capture could not start, or failed before its first frame.
    case capture(CaptureError)
    /// Capture ended before its first frame.
    case noFrames
    /// The movie or the project could not be written, for example because the disk is full.
    case writeFailed(String)

    public var description: String {
        switch self {
        case .destinationExists: "there is already something at the recording's destination"
        case .cannotCreatePackage(let detail): "could not create the project: \(detail)"
        case .capture(let error): error.description
        case .noFrames: "the recording ended before its first frame"
        case .writeFailed(let detail): "could not write the recording: \(detail)"
        }
    }
}

/// Records a capture source into a new project package.
///
/// The package gets `media/screen.mov` while recording and `project.json` when the
/// recording ends. The movie is written a fragment at a time, so a recording that is cut
/// short, by a crash or a full disk, leaves a movie that plays up to its last fragment in
/// a package without a `project.json`.
///
/// Pointer events are not written yet.
public enum Recorder {
    public static let videoPath = "media/screen.mov"

    public struct Settings: Sendable {
        /// `true` for a live recording: a frame that arrives while the encoder is busy is
        /// left out. `false` waits for the encoder, for a source that is not tied to the clock.
        public var dropsFramesWhenBusy: Bool
        /// How much video goes to disk at a time. A crash loses at most about this much.
        var fragmentInterval = MediaTime.milliseconds(2000)
        /// Shorter in tests.
        var maxDuration = ProjectLimits.maxDuration

        public init(dropsFramesWhenBusy: Bool = true) {
            self.dropsFramesWhenBusy = dropsFramesWhenBusy
        }
    }

    public struct Outcome: Sendable {
        public var project: Project
        public var writtenFrames: Int
        /// Frames left out because the encoder was busy, or because they were out of time
        /// order or a different size from the first frame.
        public var droppedFrames: Int
        /// Why capture ended, if it failed rather than stopped. The recording up to then is kept.
        public var captureError: CaptureError?
    }

    /// Starts `source` and writes its frames into a new package at `package`, until the
    /// source is stopped, runs out or fails, or the recording reaches the longest a project
    /// allows. Then finishes the movie and saves the project.
    ///
    /// To end the recording, call `stop()` on the source or cancel the task. Both keep it.
    /// Throws if the package cannot be created, if there was no frame to write, or if
    /// writing fails. Nothing is left on disk unless at least one frame was written.
    public static func record<Source: CaptureSource>(
        _ source: Source, to package: URL, settings: Settings = Settings()
    ) async throws(RecordingError) -> Outcome {
        try createPackage(at: package)
        let samples: Source.Samples
        do throws(CaptureError) {
            samples = try await source.start()
        } catch {
            // Not stopped here: if the source was already running, that recording is someone else's.
            removeEmptyPackage(package)
            throw .capture(error)
        }
        var take = Take(movieURL: package.appendingPathComponent(videoPath), settings: settings)
        do throws(RecordingError) {
            let captureError = try await take.write(samples)
            if !take.sourceEnded {
                await source.stop()
                take.sourceEnded = true
            }
            guard let movie = take.movie, let last = take.lastTime else {
                throw captureError.map { .capture($0) } ?? .noFrames
            }
            let end = min(last + take.frameInterval, settings.maxDuration)
            try await movie.finish(at: end)
            let project = Project(
                recording: Recording(video: videoPath, pixelWidth: movie.width, pixelHeight: movie.height),
                duration: end)
            do { try ProjectFile.save(project, package: package) } catch { throw .writeFailed(brief(error)) }
            return Outcome(
                project: project, writtenFrames: take.written, droppedFrames: take.dropped, captureError: captureError)
        } catch {
            if !take.sourceEnded { await source.stop() }
            if take.written == 0 {
                await take.movie?.cancel()
                removeEmptyPackage(package)
            }
            throw error
        }
    }

    /// One recording's progress.
    private struct Take {
        let movieURL: URL
        let settings: Settings
        var movie: MovieWriter?
        var lastTime: MediaTime?
        /// How long the last frame is shown: the shortest time between two frames written, or
        /// one frame at 60 a second if there was only one. The shortest, because dropped
        /// frames and a screen that stopped changing leave longer gaps.
        var frameInterval = MediaTime(nanoseconds: 1_000_000_000 / 60)
        var written = 0
        var dropped = 0
        /// Whether the samples ended or the recorder stopped the source. The source is stopped
        /// only while this is false: one that has ended may already be recording for someone else.
        var sourceEnded = false

        /// Writes frames until the samples end or the recording is as long as a project
        /// allows. Returns the error the samples ended with, if any.
        mutating func write<Samples: AsyncSequence<CaptureSample, CaptureError>>(
            _ samples: Samples
        ) async throws(RecordingError) -> CaptureError? {
            var iterator = samples.makeAsyncIterator()
            while true {
                let sample: CaptureSample?
                do throws(CaptureError) {
                    sample = try await iterator.next(isolation: #isolation)
                } catch {
                    sourceEnded = true
                    return error
                }
                guard let sample else {
                    sourceEnded = true
                    return nil
                }
                guard case .frame(let frame) = sample else { continue }
                guard frame.time < settings.maxDuration else { return nil }
                if try await append(frame) {
                    if let lastTime {
                        let interval = frame.time - lastTime
                        frameInterval = written == 1 ? interval : min(frameInterval, interval)
                    }
                    lastTime = frame.time
                    written += 1
                } else {
                    dropped += 1
                }
            }
        }

        /// The movie takes its size from the first frame. A frame of another size, or one
        /// that is not later than the frame before it, would stop the encoder, so it is left out.
        private mutating func append(_ frame: CaptureFrame) async throws(RecordingError) -> Bool {
            let width = CVPixelBufferGetWidth(frame.pixelBuffer)
            let height = CVPixelBufferGetHeight(frame.pixelBuffer)
            if movie == nil {
                movie = try MovieWriter(
                    url: movieURL, width: width, height: height, fragmentInterval: settings.fragmentInterval,
                    waitsForEncoder: !settings.dropsFramesWhenBusy)
            }
            guard let movie, movie.width == width, movie.height == height, frame.time >= .zero,
                lastTime.map({ frame.time > $0 }) ?? true
            else { return false }
            return try await movie.append(frame)
        }
    }

    /// Creates the package folder and its media folder.
    ///
    /// `mkdir` fails if anything is at the path, a symbolic link included, so a recording
    /// never follows a link or writes into a folder that was already there. A recording can
    /// show anything that was on screen, so only the user who made it can open the package.
    private static func createPackage(at package: URL) throws(RecordingError) {
        guard package.isFileURL, package.pathExtension == ProjectFile.packageExtension else {
            throw .cannotCreatePackage("the destination must be a folder ending in .\(ProjectFile.packageExtension)")
        }
        guard mkdir(package.path, 0o700) == 0 else {
            let code = errno
            throw code == EEXIST ? .destinationExists : .cannotCreatePackage(String(cString: strerror(code)))
        }
        let media = package.appendingPathComponent(videoPath).deletingLastPathComponent()
        guard mkdir(media.path, 0o700) == 0 else {
            let code = errno
            rmdir(package.path)
            throw .cannotCreatePackage(String(cString: strerror(code)))
        }
    }

    /// Removes a package that holds no frames: the movie file if one was started, then the
    /// two folders `createPackage` made. Never removes anything else.
    private static func removeEmptyPackage(_ package: URL) {
        let movie = package.appendingPathComponent(videoPath)
        unlink(movie.path)
        rmdir(movie.deletingLastPathComponent().path)
        rmdir(package.path)
    }

    /// An error's domain and code. Its description can hold a file path, which must not reach logs.
    static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) error \(error.code)"
    }
}

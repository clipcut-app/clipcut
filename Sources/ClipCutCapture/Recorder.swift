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
    /// The package's path stopped leading to the folder the recording made before the movie
    /// was started, or the movie was replaced by something that is not a file.
    case packageMoved

    public var description: String {
        switch self {
        case .destinationExists: "there is already something at the recording's destination"
        case .cannotCreatePackage(let detail): "could not create the project: \(detail)"
        case .capture(let error): error.description
        case .noFrames: "the recording ended before its first frame"
        case .writeFailed(let detail): "could not write the recording: \(detail)"
        case .packageMoved: "the project was moved or replaced while it was being recorded"
        }
    }
}

/// Records a capture source into a new project package.
///
/// The package gets `media/screen.mov` while recording, `events.jsonl` from the first
/// pointer event, and `project.json` when the recording ends. The movie is written a
/// fragment at a time and the events about every two seconds, so a recording that is cut
/// short, by a crash or a full disk, leaves a movie that plays up to its last fragment and
/// events that load up to their last whole line, in a package without a `project.json`.
/// Pointer events that cannot be written are left out; the recording goes on without them.
/// When it ends, zooms are planned from the presses in the events file with
/// `ZoomPlanner`, and saved with zoom turned off.
///
/// The package's folders are held open while recording. Renaming the package after its
/// movie has started is harmless: the recording finishes inside the renamed package.
public enum Recorder {
    public static let videoPath = "\(PackageFolder.mediaName)/\(PackageFolder.movieName)"
    public static let eventsPath = PackageFolder.eventsName
    /// The least time between two frames written. Well under a frame at 240 a second, and
    /// many ticks of the movie's clock.
    static let shortestFrameGap = MediaTime.milliseconds(1)

    public struct Settings: Sendable {
        /// `true` for a live recording: a frame that arrives while the encoder is busy is
        /// left out. `false` waits for the encoder, for a source that is not tied to the clock.
        public var dropsFramesWhenBusy: Bool
        /// How much video goes to disk at a time. A crash loses at most about this much.
        var fragmentInterval = MediaTime.milliseconds(2000)
        /// Shorter in tests.
        var maxDuration = ProjectLimits.maxDuration
        /// Called just before and just after the writer opens the movie, so a test can change
        /// what the package's path means in between.
        var whenMovieOpens: (@Sendable (_ opened: Bool) -> Void)?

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
        /// Pointer events in the events file.
        public var pointerEvents = 0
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
        let folder = try PackageFolder(creatingAt: package)
        let samples: Source.Samples
        do throws(CaptureError) {
            samples = try await source.start()
        } catch {
            // Not stopped here: if the source was already running, that recording is someone else's.
            folder.removeFolders()
            throw .capture(error)
        }
        var take = Take(folder: folder, settings: settings)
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
            let hasEvents = take.events?.finish() ?? false
            if take.events != nil, !hasEvents { folder.removeEvents() }
            var project = Project(
                recording: Recording(
                    video: videoPath, events: hasEvents ? eventsPath : nil, pixelWidth: movie.width,
                    pixelHeight: movie.height),
                duration: end)
            // Planned once, here, so a zoom removed in the editor stays removed. Zoom stays
            // off until it is turned on.
            if hasEvents { project.zoom.regions = ZoomPlanner.regions(for: take.zoomPresses.presses, in: project) }
            try save(project, in: folder)
            var outcome = Outcome(
                project: project, writtenFrames: take.written, droppedFrames: take.dropped, captureError: captureError)
            outcome.pointerEvents = hasEvents ? take.events?.count ?? 0 : 0
            return outcome
        } catch {
            if !take.sourceEnded { await source.stop() }
            // Kept on disk with a movie that is kept, for recovery.
            _ = take.events?.finish()
            if take.written == 0 {
                await take.movie?.discard()
                if take.events != nil { folder.removeEvents() }
                folder.removeFolders()
            }
            throw error
        }
    }

    /// Saves the project next to the movie it names, through the held folder and not the path.
    private static func save(_ project: Project, in folder: PackageFolder) throws(RecordingError) {
        guard folder.movie == .file else { throw .packageMoved }
        guard project.validate().isEmpty, let data = try? ProjectFile.encode(project) else {
            throw .writeFailed("the recording does not make a valid project")
        }
        try folder.writeProject(data)
    }

    /// One recording's progress.
    private struct Take {
        let folder: PackageFolder
        let settings: Settings
        var movie: MovieWriter?
        /// Made at the first pointer event.
        var events: EventsFile?
        var hasTriedEvents = false
        /// The presses written to the events file, for planning zooms.
        var zoomPresses = ZoomPresses()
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
                let frame: CaptureFrame
                switch sample {
                case .input(let event):
                    if !hasTriedEvents {
                        hasTriedEvents = true
                        events = folder.makeEventsFile()
                    }
                    if events?.append(event) == true { zoomPresses.add(event) }
                    continue
                case .frame(let next):
                    frame = next
                }
                guard frame.time < settings.maxDuration else { return nil }
                events?.keepUp(at: frame.time)
                if try await append(frame) {
                    if let lastTime {
                        let interval = frame.time - lastTime
                        frameInterval = written == 1 ? interval : min(frameInterval, interval)
                    }
                    lastTime = frame.time
                    written += 1
                    if let movie { zoomPresses.settle(through: frame.time, width: movie.width, height: movie.height) }
                } else {
                    dropped += 1
                }
            }
        }

        /// The movie takes its size from the first frame. A frame of another size, or one
        /// that is not later than the frame before it, would stop the encoder, so it is left out.
        /// So is one less than `shortestFrameGap` after it: the two would share a tick of the
        /// movie's clock, and the last frame would get a length too short to keep it.
        private mutating func append(_ frame: CaptureFrame) async throws(RecordingError) -> Bool {
            let width = CVPixelBufferGetWidth(frame.pixelBuffer)
            let height = CVPixelBufferGetHeight(frame.pixelBuffer)
            if movie == nil {
                movie = try MovieWriter(folder: folder, width: width, height: height, settings: settings)
            }
            guard let movie, movie.width == width, movie.height == height, frame.time >= .zero,
                lastTime.map({ frame.time >= $0 && frame.time - $0 >= Recorder.shortestFrameGap }) ?? true
            else { return false }
            return try await movie.append(frame)
        }
    }

    /// An error's domain and code. Its description can hold a file path, which must not reach logs.
    static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) error \(error.code)"
    }
}

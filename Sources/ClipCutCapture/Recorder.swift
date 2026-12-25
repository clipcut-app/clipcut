import ClipCutCore
import CoreVideo
import Foundation
import os

public enum RecordingError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Something is already at the destination. A recording never replaces anything.
    case destinationExists
    case cannotCreatePackage(String)
    /// Capture could not start, or failed before its first frame.
    case capture(CaptureError)
    /// Capture ended before its first frame.
    case noFrames
    /// The movie or the project could not be written, for example because the disk is full.
    /// `movieKept` says whether the package was left with a movie of what was recorded.
    /// `RecordingRecovery` can make a project for it, if at least one fragment was written and
    /// once its movie writer is gone.
    case writeFailed(String, movieKept: Bool = false)
    /// The package's path stopped leading to the folder the recording made before the movie
    /// was started, or the movie was replaced by something that is not a file.
    case packageMoved

    public var description: String {
        switch self {
        case .destinationExists: "there is already something at the recording's destination"
        case .cannotCreatePackage(let detail): "could not create the project: \(detail)"
        case .capture(let error): error.description
        case .noFrames: "the recording ended before its first frame"
        case .writeFailed(let detail, _): "could not write the recording: \(detail)"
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
/// `RecordingRecovery` writes one for it.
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
    /// The least time the last frame is shown: one frame at the fastest rate a source may use.
    static let shortestLastFrame = MediaTime(nanoseconds: 1_000_000_000 / 240)
    /// The longest: one frame at 24 a second. The time between two frames of a screen that
    /// did not change can be the whole recording, and says nothing about the last one.
    static let longestLastFrame = MediaTime(nanoseconds: 1_000_000_000 / 24)
    /// How long to wait, once no more frames are coming, for a busy encoder to take the last one.
    /// The first may take as long as `encoderLimit`: without it there is no recording.
    static let lastFrameLimit = Duration.seconds(2)
    /// The most that the time between two frames the encoder was too busy for adds to the
    /// time it has taken none. A screen that does not change sends no frames, and that
    /// time says nothing about the encoder.
    static let longestBusyGap = MediaTime.milliseconds(1000)

    public struct Settings: Sendable {
        /// `true` for a live recording: a frame that arrives while the encoder is busy is
        /// left out. `false` waits for the encoder, for a source that is not tied to the clock.
        public var dropsFramesWhenBusy: Bool
        /// How much video goes to disk at a time. A crash loses at most about this much.
        var fragmentInterval = MediaTime.milliseconds(2000)
        /// Shorter in tests.
        var maxDuration = ProjectLimits.maxDuration
        /// Makes the space held back for the project. A test keeps it, to look at it.
        var makeReserve: @Sendable () -> ReservedSpace = { ReservedSpace() }
        /// Called just before and just after the writer opens the movie, so a test can change
        /// what the package's path means in between.
        var whenMovieOpens: (@Sendable (_ opened: Bool) -> Void)?
        /// The longest one call into the movie writer may take, and the longest a live
        /// recording goes on while frames arrive and the encoder takes none of them.
        ///
        /// A call takes milliseconds. The slowest working case is a disk that has to spin
        /// up first, about ten seconds. Half a minute leaves room for that, and someone
        /// who pressed Stop is not left waiting much longer than they would give it.
        var encoderLimit = MediaTime.milliseconds(30_000)
        /// The same for the call that finishes the movie, if it has a limit of its own. A test
        /// can make this one short, and leave a busy Mac the time to open the movie.
        var finishLimit: MediaTime?
        /// Longer in tests that are not about this limit: the Mac's own encoder can be busy too.
        var lastFrameLimit = Recorder.lastFrameLimit
        /// Called on the writer's queue when it is asked to finish the movie, so a test can
        /// stand in for an encoder that does not answer.
        var whenMovieFinishes: (@Sendable () -> Void)?
        /// `true` while a test stands in for an encoder that is too busy to take a frame.
        var holdsEncoderBusy: (@Sendable () -> Bool)?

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
    ///
    /// A recording whose encoder stops answering, or takes no frame for half a minute, ends
    /// with `RecordingError.writeFailed`. Its movie is kept as far as it was written, in a
    /// package without a `project.json`. If the encoder stopped answering before the first
    /// frame, the package's empty folders are left as well.
    ///
    /// Pass `recorded` to be able to throw the recording away after it has ended.
    public static func record<Source: CaptureSource>(
        _ source: Source, to package: URL, settings: Settings = Settings(), recorded: RecordedPackage? = nil
    ) async throws(RecordingError) -> Outcome {
        let folder = try PackageFolder(creatingAt: package)
        recorded?.hold(folder)
        // With the folders: once the source runs, nothing waits for the disk before it is stopped.
        let reserve = settings.makeReserve()
        reserve.make(in: folder)
        let samples: Source.Samples
        do throws(CaptureError) {
            samples = try await source.start()
        } catch {
            // Not stopped here: if the source was already running, that recording is someone else's.
            folder.removeFolders()
            folder.endWriting()
            throw .capture(error)
        }
        // Beside the recording: a slow disk must not hold up its first frames, nor a thread
        // that other tasks need.
        DispatchQueue.global(qos: .utility).async { reserve.fill() }
        var take = Take(folder: folder, settings: settings, recorded: recorded)
        defer { if !take.writerIsStuck, !take.writerIsOpen { folder.endWriting() } }
        defer {
            let (written, dropped) = (take.written, take.dropped)
            captureLog.notice("\(written) frames written, \(dropped) left out by the recorder")
        }
        do throws(RecordingError) {
            let captureError = try await take.write(samples)
            if !take.sourceEnded {
                await source.stop()
                take.sourceEnded = true
            }
            try await take.writeWaitingFrames()
            guard let movie = take.movie, let last = take.lastTime else {
                if let captureError { throw .capture(captureError) }
                throw take.firstFrame == nil ? .noFrames : Self.encoderTookNone
            }
            // A last frame that could not be written still says how long the recording went on.
            let end = min((take.busyFrame?.time ?? last) + take.lastFrameLength, settings.maxDuration)
            try await take.finish(movie, at: end)
            // Not before: a movie that has the room takes all of it, and leaves none for the project.
            reserve.free()
            let hasEvents = take.events?.finish() ?? false
            if take.events != nil, !hasEvents { folder.removeEvents() }
            var project = Project(
                recording: Recording(
                    video: videoPath, events: hasEvents ? eventsPath : nil, pixelWidth: movie.width,
                    pixelHeight: movie.height, pixelsPerPoint: take.pixelsPerPoint),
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
            // For the project that can still be made of what was written.
            reserve.free()
            defer { if take.writerIsStuck { recorded?.leaveToItsWriter() } }
            // Kept on disk with a movie that is kept, for recovery.
            _ = take.events?.finish()
            if take.written == 0 {
                if !take.writerIsStuck { await take.discardMovie() }
                if take.events != nil { folder.removeEvents() }
                if take.writerIsStuck {
                    // A writer that has stopped answering is not asked again, and its movie
                    // is removed by name. The folders stay: the writer opens its movie by
                    // path whenever it goes on, and while they are there that path cannot
                    // come to mean another recording's package.
                    folder.removeMovie()
                } else {
                    folder.removeFolders()
                }
            }
            if case .writeFailed(let detail, _) = error {
                throw .writeFailed(detail, movieKept: take.written > 0 && folder.movie == .file)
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
        try folder.writeProject(data, replacing: true)
    }

    private static let encoderTookNone = RecordingError.writeFailed("the encoder stopped taking frames")

    /// One recording's progress.
    private struct Take {
        let folder: PackageFolder
        let settings: Settings
        let recorded: RecordedPackage?
        var movie: MovieWriter?
        /// From the frame the movie takes its size from.
        var pixelsPerPoint: Double?
        /// Made at the first pointer event.
        var events: EventsFile?
        var hasTriedEvents = false
        /// The presses written to the events file, for planning zooms.
        var zoomPresses = ZoomPresses()
        var lastTime: MediaTime?
        /// The shortest time between two frames written, or one frame at 60 a second if there
        /// was only one. The shortest, because dropped frames and a screen that stopped
        /// changing leave longer gaps.
        var frameInterval = MediaTime(nanoseconds: 1_000_000_000 / 60)
        /// How long the last frame is shown.
        var lastFrameLength: MediaTime {
            min(max(frameInterval, Recorder.shortestLastFrame), Recorder.longestLastFrame)
        }
        var written = 0
        var dropped = 0
        /// Whether the samples ended or the recorder stopped the source. The source is stopped
        /// only while this is false: one that has ended may already be recording for someone else.
        var sourceEnded = false
        /// Whether a call into the movie writer did not return in time. The writer's queue
        /// is then held by that call, so nothing more is asked of it.
        var writerIsStuck = false
        /// Whether the recording ended without ending its movie, which the writer may then
        /// still write to until it is released.
        var writerIsOpen = false
        /// The first frame, while the encoder is too busy for it.
        var firstFrame: CaptureFrame?
        /// The newest frame the encoder was too busy for since the last one it took, and for
        /// how long it has taken none while frames arrived.
        var busyFrame: CaptureFrame?
        var busyTime = MediaTime.zero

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
                if firstFrame != nil { _ = try await writeFirstFrame() }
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
                guard frame.time <= settings.maxDuration - Recorder.shortestLastFrame else { return nil }
                events?.keepUp(at: frame.time)
                if try await append(frame) {
                    count(frame)
                } else {
                    dropped += 1
                }
            }
        }

        /// Notes that `frame` is in the movie.
        private mutating func count(_ frame: CaptureFrame) {
            busyFrame = nil
            busyTime = .zero
            if let lastTime {
                let interval = frame.time - lastTime
                frameInterval = written == 1 ? interval : min(frameInterval, interval)
            }
            lastTime = frame.time
            written += 1
            if let movie { zoomPresses.settle(through: frame.time, width: movie.width, height: movie.height) }
        }

        /// Writes the last frame if the encoder was too busy for it when it came, and before it
        /// the first one if it still waits. Call this once no more frames are coming, so that
        /// waiting for the encoder loses none.
        ///
        /// The last frame shows how the recording ended, and for a screen that stopped
        /// changing it is the only one that says when.
        mutating func writeWaitingFrames() async throws(RecordingError) {
            let ended = ContinuousClock.now
            while firstFrame != nil, try await !writeFirstFrame() {
                guard await canAskAgain(until: ended + callLimit) else { return }
            }
            guard let movie, let last = busyFrame else { return }
            let deadline = ContinuousClock.now + min(callLimit, settings.lastFrameLimit)
            while try await !hand(last, to: movie) {
                guard await canAskAgain(until: deadline) else { return }
            }
            dropped -= 1
            count(last)
        }

        /// Waits a moment before a busy encoder is asked again. `false` once `deadline` has
        /// passed, and for a recording that will be removed.
        private func canAskAgain(until deadline: ContinuousClock.Instant) async -> Bool {
            guard recorded?.isUnwanted != true, ContinuousClock.now < deadline else { return false }
            // Not cut short by a cancelled task: a recording that is cancelled is kept.
            await Task.detached { try? await Task.sleep(for: .milliseconds(1)) }.value
            return true
        }

        /// Asks the encoder to take the first frame. It is the picture from the movie's start,
        /// whatever its time, so the movie never opens with a stretch that has no picture.
        ///
        /// `false` if the encoder was too busy. It is asked again with every sample that comes,
        /// so pointer events are still read meanwhile and a stop is still noticed.
        private mutating func writeFirstFrame() async throws(RecordingError) -> Bool {
            guard let movie, let firstFrame else { return false }
            guard try await hand(CaptureFrame(time: .zero, pixelBuffer: firstFrame.pixelBuffer), to: movie) else {
                return false
            }
            self.firstFrame = nil
            dropped -= 1
            // One that came since is still to be written if it turns out to be the last.
            let newest = busyFrame
            count(firstFrame)
            if let newest, newest.time > firstFrame.time { busyFrame = newest }
            return true
        }

        /// The movie takes its size from the first frame. A frame of another size, or one
        /// that is not later than the frame before it, would stop the encoder, so it is left out.
        /// So is one less than `shortestFrameGap` after it: the two would share a tick of the
        /// movie's clock.
        ///
        /// The first frame is never left out. If the encoder is too busy for it, it waits, and
        /// until it is taken no other frame is.
        private mutating func append(_ frame: CaptureFrame) async throws(RecordingError) -> Bool {
            let width = CVPixelBufferGetWidth(frame.pixelBuffer)
            let height = CVPixelBufferGetHeight(frame.pixelBuffer)
            if movie == nil {
                movie = try MovieWriter(folder: folder, width: width, height: height, settings: settings)
                pixelsPerPoint = frame.pixelsPerPoint
            }
            guard let movie, movie.width == width, movie.height == height, frame.time >= .zero,
                (lastTime ?? firstFrame?.time).map({ $0 <= frame.time && frame.time - $0 >= Recorder.shortestFrameGap })
                    ?? true
            else { return false }
            if written > 0 {
                if try await hand(frame, to: movie) { return true }
            } else if firstFrame == nil {
                if try await hand(CaptureFrame(time: .zero, pixelBuffer: frame.pixelBuffer), to: movie) { return true }
                firstFrame = frame
            }
            // A live recording leaves out a frame the encoder is too busy for. One that
            // leaves out every frame is no longer recording, and must not look as if it is.
            if let busyFrame {
                busyTime = busyTime + min(frame.time - busyFrame.time, Recorder.longestBusyGap)
            }
            busyFrame = frame
            guard busyTime < settings.encoderLimit else {
                // Without a frame, the writer is stopped and its movie removed.
                writerIsOpen = written > 0
                throw Recorder.encoderTookNone
            }
            return false
        }

        /// Asks the movie writer to take `frame`. `false` if the encoder was too busy for it.
        private mutating func hand(
            _ frame: CaptureFrame, to movie: MovieWriter
        ) async throws(RecordingError) -> Bool {
            try await limited { () async -> Result<Bool, RecordingError> in
                do throws(RecordingError) { return .success(try await movie.append(frame)) } catch {
                    return .failure(error)
                }
            }.get()
        }

        /// Ends the movie at `end` and waits until the file is complete.
        mutating func finish(_ movie: MovieWriter, at end: MediaTime) async throws(RecordingError) {
            try await limited(to: settings.finishLimit) { () async -> Result<Void, RecordingError> in
                do throws(RecordingError) { return .success(try await movie.finish(at: end)) } catch {
                    return .failure(error)
                }
            }.get()
        }

        /// Stops the writer and removes the movie, if there is one.
        mutating func discardMovie() async {
            guard let movie else { return }
            if await Limited.run(for: callLimit, { await movie.discard() }) == nil { giveUpOnWriter() }
        }

        private var callLimit: Duration { .nanoseconds(settings.encoderLimit.nanoseconds) }

        /// Waits for a call into the movie writer, for `limit` or `settings.encoderLimit` at most.
        private mutating func limited<Value: Sendable>(
            to limit: MediaTime? = nil,
            _ call: @escaping @Sendable () async -> Result<Value, RecordingError>
        ) async throws(RecordingError) -> Result<Value, RecordingError> {
            let limit = limit.map { Duration.nanoseconds($0.nanoseconds) } ?? callLimit
            guard let result = await Limited.run(for: limit, call) else {
                giveUpOnWriter()
                throw .writeFailed("the encoder stopped answering")
            }
            return result
        }

        private mutating func giveUpOnWriter() {
            writerIsStuck = true
            movie?.giveUp()
        }
    }

    /// An error's domain and code. Its description can hold a file path, which must not reach logs.
    static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) error \(error.code)"
    }
}

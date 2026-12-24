import AVFoundation
import ClipCutCapture
import ClipCutCore
import CoreVideo
import Foundation
import Metal
import Testing

@testable import ClipCutExport

/// A package recorded from the synthetic source, whose frames show their own number.
struct TestRecording {
    var package: URL
    var project: Project

    /// Records `frames` frames at `rate` a second into a new package inside `folder`.
    ///
    /// - Parameter still: A stretch with no new frame, as when nothing on screen changes:
    ///   the frame before `beforeFrame` stays up for that much longer.
    static func make(
        in folder: URL, frames: Int, rate: Int, width: Int = 320, height: Int = 180,
        still: (beforeFrame: Int, lasting: MediaTime)? = nil
    ) async throws -> Self {
        let synthetic = try SyntheticCaptureSource(
            .init(width: width, height: height, framesPerSecond: rate, frameCount: frames))
        let firstLate = MediaTime(nanoseconds: Int64(still?.beforeFrame ?? frames) * 1_000_000_000 / Int64(rate))
        let source = SourceWithAStill(source: synthetic, firstLate: firstLate, delay: still?.lasting ?? .zero)
        let package = folder.appendingPathComponent("demo-\(UUID().uuidString).clipcut")
        // Waits for the encoder, so every frame of a source that does not wait is written.
        let outcome = try await Recorder.record(source, to: package, settings: .init(dropsFramesWhenBusy: false))
        try #require(outcome.writtenFrames == frames)
        return TestRecording(package: package, project: outcome.project)
    }
}

/// The synthetic source, with every frame from `firstLate` on delivered `delay` later.
struct SourceWithAStill: CaptureSource {
    let source: SyntheticCaptureSource
    let firstLate: MediaTime
    let delay: MediaTime

    struct Samples: AsyncSequence, Sendable {
        typealias Element = CaptureSample
        typealias Failure = CaptureError

        let samples: SyntheticCaptureSource.Samples
        let firstLate: MediaTime
        let delay: MediaTime

        func makeAsyncIterator() -> Iterator {
            Iterator(samples: samples.makeAsyncIterator(), firstLate: firstLate, delay: delay)
        }
    }

    struct Iterator: AsyncIteratorProtocol {
        typealias Element = CaptureSample
        typealias Failure = CaptureError

        var samples: SyntheticCaptureSource.Iterator
        let firstLate: MediaTime
        let delay: MediaTime

        mutating func next() async throws(CaptureError) -> CaptureSample? {
            guard let sample = try await samples.next() else { return nil }
            guard case .frame(var frame) = sample, frame.time >= firstLate else { return sample }
            frame.time += delay
            return .frame(frame)
        }
    }

    func start() async throws(CaptureError) -> Samples {
        let samples = try await source.start()
        return Samples(samples: samples, firstLate: firstLate, delay: delay)
    }

    func stop() async { await source.stop() }
}

/// Runs `body` with an empty folder that is removed afterwards.
func withTemporaryFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

/// Decoding blocks, so it runs on a thread of its own, away from the threads the tests share.
func onItsOwnThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global().async { done.resume(with: Result { try body() }) }
    }
}

@Suite(.movieTurn) struct FrameReaderTests {
    /// What a test keeps of a frame, since the frame itself stays on the reader's thread.
    struct Seen: Equatable, Sendable {
        /// The number drawn in the frame's band.
        var number: Int?
        var time: MediaTime
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }

    /// Opens the recording's movie and reads the frame at each time, in the order given.
    func read(
        _ recording: TestRecording, kept: [TimeRange]? = nil, at times: [MediaTime], usesMovieIndex: Bool = true
    ) async throws -> (seen: [Seen], decoded: Int) {
        let movie = try await RecordingMovie.open(recording.project, in: recording.package)
        let segments = kept ?? recording.project.timeline.keptSegments
        return try await onItsOwnThread {
            guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.renderFailed("no GPU") }
            let reader = try FrameReader(
                movie: movie, keptSegments: segments, device: device, usesMovieIndex: usesMovieIndex)
            let seen = try times.map { time in
                let frame = try reader.frame(at: time)
                return Seen(number: SyntheticPattern.frameNumber(in: frame.pixelBuffer), time: frame.time)
            }
            return (seen, reader.decodedFrames)
        }
    }

    @Test func aFrameIsDecodedAgainAndReadingGoesOnFromIt() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 12, rate: 30)
            let movie = try await RecordingMovie.open(recording.project, in: recording.package)
            let read = try await onItsOwnThread { () throws -> [(number: Int?, decoded: Int)] in
                guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.renderFailed("no GPU") }
                let reader = try FrameReader(
                    movie: movie, keptSegments: recording.project.timeline.keptSegments, device: device)
                func number(_ frame: FrameReader.Frame) -> (number: Int?, decoded: Int) {
                    (SyntheticPattern.frameNumber(in: frame.pixelBuffer), reader.decodedFrames)
                }
                return [
                    number(try reader.frame(at: self.ms(210))), number(try reader.frameDecodedAgain(at: self.ms(210))),
                    number(try reader.frameDecodedAgain(at: self.ms(210))), number(try reader.frame(at: self.ms(240))),
                ]
            }
            #expect(read.map(\.number) == [6, 6, 6, 7])
            // Each call decoded more: none gave back a frame it already had.
            let decoded = read.map(\.decoded)
            #expect(zip(decoded, decoded.dropFirst()).allSatisfy { $0 < $1 }, "\(decoded)")
        }
    }

    @Test func givesTheFrameShowingAtATime() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            // Frame n is shown from n/30 s.
            let times: [(MediaTime, Int)] = [
                (.zero, 0), (ms(10), 0), (ms(33), 0), (ms(34), 1), (ms(499), 14), (ms(500), 15), (ms(510), 15),
                (MediaTime(nanoseconds: 533_333_333), 16), (ms(1466), 43), (ms(1467), 44),
                // Past the last frame, the last frame is still showing.
                (ms(1499), 44), (ms(60_000), 44),
            ]
            let result = try await read(recording, at: times.map(\.0))
            #expect(result.seen.map(\.number) == times.map(\.1))
            for (seen, expected) in zip(result.seen, times) {
                let shownFrom = Int64(expected.1) * 1_000_000_000 / 30
                #expect(abs(seen.time.nanoseconds - shownFrom) <= FrameReader.tolerance.nanoseconds)
            }
            // One pass over the movie.
            #expect(result.decoded == 45)
        }
    }

    @Test(arguments: [true, false])
    func aSpanThatStartsInAStillPictureShowsThatPicture(usesMovieIndex: Bool) async throws {
        try await withTemporaryFolder { folder in
            // Two frames a second: frame n is on screen from n/2 s for half a second.
            let recording = try await TestRecording.make(in: folder, frames: 8, rate: 2)
            let kept = [
                TimeRange(start: ms(750), end: ms(1200)), TimeRange(start: ms(2900), end: ms(3400)),
            ]
            let result = try await read(
                recording, kept: kept, at: [ms(750), ms(999), ms(1100), ms(2900), ms(3200)],
                usesMovieIndex: usesMovieIndex)
            #expect(result.seen.map(\.number) == [1, 1, 2, 5, 6])
        }
    }

    @Test(arguments: [true, false])
    func aSpanThatStartsLateInALongStillDecodesNothingBeforeIt(usesMovieIndex: Bool) async throws {
        try await withTemporaryFolder { folder in
            // Three seconds of 30 frames a second, then nothing changes for 20 seconds:
            // frame 89 is on screen from 2.967 s until frame 90 arrives at 23 s.
            let recording = try await TestRecording.make(
                in: folder, frames: 150, rate: 30, still: (beforeFrame: 90, lasting: ms(20_000)))
            let kept = [TimeRange(start: ms(18_000), end: ms(24_000))]
            let result = try await read(
                recording, kept: kept, at: [ms(18_000), ms(22_900), ms(23_000), ms(23_500)],
                usesMovieIndex: usesMovieIndex)
            #expect(result.seen.map(\.number) == [89, 89, 90, 105])
            // Frame 89, then frames 90 to 105 and the one waiting after them. None of the
            // 89 frames before the still is decoded to find the one that is showing.
            if usesMovieIndex { #expect(result.decoded <= 20, "\(result.decoded)") }
        }
    }

    @Test func cutSpansAreNotDecoded() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 300, rate: 30)
            // Half a second is kept at each end of ten seconds.
            let kept = [TimeRange(start: .zero, end: ms(500)), TimeRange(start: ms(9500), end: ms(10_000))]
            let times = (0..<15).map { MediaTime(nanoseconds: Int64($0) * 1_000_000_000 / 30) }
            let result = try await read(recording, kept: kept, at: times + times.map { $0 + ms(9500) })
            #expect(result.seen.map(\.number) == Array(0..<15) + Array(285..<300))
            // The 30 frames shown, and at most the second before the later span.
            #expect(result.decoded >= 30)
            #expect(result.decoded <= 62)
        }
    }

    @Test func anEarlierTimeStartsTheSpanAgain() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            let result = try await read(recording, at: [ms(1000), ms(200), ms(1400), ms(0)])
            #expect(result.seen.map(\.number) == [30, 6, 42, 0])
        }
    }

    @Test func framesAreTexturesOverTheDecodersOwnBuffers() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 4, rate: 30)
            let movie = try await RecordingMovie.open(recording.project, in: recording.package)
            #expect(movie.width == 320 && movie.height == 180)
            #expect(abs(movie.framesPerSecond - 30) < 0.01)
            #expect(movie.asset.referenceRestrictions == .forbidAll)

            let segments = recording.project.timeline.keptSegments
            // Checked on the reader's thread, reported here.
            let checks = try await onItsOwnThread { () -> [String: Bool] in
                guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.renderFailed("no GPU") }
                let reader = try FrameReader(movie: movie, keptSegments: segments, device: device)
                let frame = try reader.frame(at: .milliseconds(40))
                let surface = CVPixelBufferGetIOSurface(frame.pixelBuffer)?.takeUnretainedValue()
                return [
                    "size": frame.texture.width == 320 && frame.texture.height == 180,
                    "format": frame.texture.pixelFormat == .bgra8Unorm_srgb,
                    "readable": frame.texture.usage.contains(.shaderRead),
                    "device": frame.texture.device === device,
                    // The texture and the decoded buffer are the same memory.
                    "shared": surface != nil && frame.texture.iosurface === surface,
                    "picture": SyntheticPattern.frameNumber(in: frame.pixelBuffer) == 1,
                    "same frame twice": try reader.frame(at: .milliseconds(50)).texture === frame.texture,
                ]
            }
            #expect(checks.count == 7)
            for (check, passed) in checks { #expect(passed, "\(check)") }
        }
    }

    @Test func refusesAMovieThatIsNotInThePackage() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 2, rate: 30)
            var project = recording.project

            project.recording.video = "media/other.mov"
            await #expect(throws: ExportError.unreadableRecording("its movie is missing")) {
                try await RecordingMovie.open(project, in: recording.package)
            }
            project.recording.video = "../outside.mov"
            await #expect(throws: ExportError.unreadableRecording("its movie is outside the project")) {
                try await RecordingMovie.open(project, in: recording.package)
            }
            // A link inside the package to a movie outside it.
            let outside = folder.appendingPathComponent("outside.mov")
            let movie = recording.package.appendingPathComponent("media/screen.mov")
            try FileManager.default.copyItem(at: movie, to: outside)
            try FileManager.default.createSymbolicLink(
                at: recording.package.appendingPathComponent("media/link.mov"), withDestinationURL: outside)
            project.recording.video = "media/link.mov"
            await #expect(throws: ExportError.unreadableRecording("its movie is outside the project")) {
                try await RecordingMovie.open(project, in: recording.package)
            }
            // A folder where the movie should be.
            project.recording.video = "media"
            await #expect(throws: ExportError.unreadableRecording("its movie is missing")) {
                try await RecordingMovie.open(project, in: recording.package)
            }
        }
    }

    @Test func aMovieWhoseDiskDoesNotAnswerIsNotWaitedFor() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 2, rate: 30)
            let disk = OutputFileTests.SlowDisk()
            let locate = { @Sendable (_: Project, _: URL) throws(ExportError) -> URL in
                disk.wait()
                throw .unreadableRecording("too late")
            }

            await #expect(throws: ExportError.unreadableRecording("its disk does not answer")) {
                try await RecordingMovie.open(
                    recording.project, in: recording.package, limit: .milliseconds(100), locate: locate)
            }
            await disk.isAsked()
            let opening = Task {
                try await RecordingMovie.open(
                    recording.project, in: recording.package, limit: .seconds(3600), locate: locate)
            }
            await disk.isAsked()
            opening.cancel()
            await #expect(throws: ExportError.cancelled) { _ = try await opening.value }
            disk.answer(times: 2)
        }
    }

    @Test func refusesAMovieWhoseFramesAreInAnotherFile() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 4, rate: 30)
            let other = try await TestRecording.make(in: folder, frames: 4, rate: 30)
            let inside = recording.package.appendingPathComponent("media/screen.mov")
            let outside = AVURLAsset(url: other.package.appendingPathComponent("media/screen.mov"))
            let whole = CMTimeRange(start: .zero, duration: try await outside.load(.duration))

            // The recording's movie becomes a list of where the other movie keeps its frames.
            let reference = try AVMutableMovie(settingsFrom: nil, options: nil)
            try reference.insertTimeRange(whole, of: outside, at: .zero, copySampleData: false)
            try reference.writeHeader(to: inside, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)

            // Opened the usual way, the list is followed and the other movie's frames are read.
            let followed = AVURLAsset(url: inside)
            // A track is not Sendable. This one is handed to the decoding thread and not used here again.
            nonisolated(unsafe) let track = try #require(try await followed.loadTracks(withMediaType: .video).first)
            let played = try await onItsOwnThread { () throws -> Int in
                let reader = try AVAssetReader(asset: followed)
                let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                reader.add(output)
                guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
                var frames = 0
                while output.copyNextSampleBuffer() != nil { frames += 1 }
                return frames
            }
            #expect(played == 4)

            // The export does not.
            await #expect(throws: ExportError.unreadableRecording("its movie keeps frames in another file")) {
                try await RecordingMovie.open(recording.project, in: recording.package)
            }
        }
    }

    @Test func refusesAFileThatIsNotAMovie() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 2, rate: 30)
            let movie = recording.package.appendingPathComponent("media/screen.mov")
            try FileManager.default.removeItem(at: movie)
            try Data("not a movie".utf8).write(to: movie)
            do {
                _ = try await RecordingMovie.open(recording.project, in: recording.package)
                Issue.record("a text file opened as a movie")
            } catch ExportError.unreadableRecording(let detail) {
                // The reason names an error code or says there is no video, never a path.
                #expect(!detail.contains("/"))
                #expect(!detail.isEmpty)
            }
        }
    }

    @Test func frameRateComesFromTheShortestTimeBetweenFrames() {
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: CMTime(value: 1, timescale: 60)) == 60)
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: CMTime(value: 3000, timescale: 90_000)) == 30)
        // Unknown is 0, and the export plan then uses the highest rate it allows.
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: .invalid) == 0)
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: .zero) == 0)
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: .indefinite) == 0)
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: .positiveInfinity) == 0)
        #expect(RecordingMovie.framesPerSecond(shortestFrameDuration: CMTime(value: -1, timescale: 60)) == 0)
    }
}

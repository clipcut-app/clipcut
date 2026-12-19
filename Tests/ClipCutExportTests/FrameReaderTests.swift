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
    static func make(in folder: URL, frames: Int, rate: Int, width: Int = 320, height: Int = 180) async throws -> Self {
        let source = try SyntheticCaptureSource(
            .init(width: width, height: height, framesPerSecond: rate, frameCount: frames))
        let package = folder.appendingPathComponent("demo-\(UUID().uuidString).clipcut")
        // Waits for the encoder, so every frame of a source that does not wait is written.
        let outcome = try await Recorder.record(source, to: package, settings: .init(dropsFramesWhenBusy: false))
        try #require(outcome.writtenFrames == frames)
        return TestRecording(package: package, project: outcome.project)
    }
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

@Suite struct FrameReaderTests {
    /// What a test keeps of a frame, since the frame itself stays on the reader's thread.
    struct Seen: Equatable, Sendable {
        /// The number drawn in the frame's band.
        var number: Int?
        var time: MediaTime
    }

    func ms(_ value: Int64) -> MediaTime { .milliseconds(value) }

    /// Opens the recording's movie and reads the frame at each time, in the order given.
    func read(
        _ recording: TestRecording, kept: [TimeRange]? = nil, at times: [MediaTime]
    ) async throws -> (seen: [Seen], decoded: Int) {
        let movie = try await RecordingMovie.open(recording.project, in: recording.package)
        let segments = kept ?? recording.project.timeline.keptSegments
        return try await onItsOwnThread {
            guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.renderFailed("no GPU") }
            let reader = try FrameReader(movie: movie, keptSegments: segments, device: device)
            let seen = try times.map { time in
                let frame = try reader.frame(at: time)
                return Seen(number: SyntheticPattern.frameNumber(in: frame.pixelBuffer), time: frame.time)
            }
            return (seen, reader.decodedFrames)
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

    @Test func aSpanThatStartsInAStillPictureShowsThatPicture() async throws {
        try await withTemporaryFolder { folder in
            // Two frames a second: frame n is on screen from n/2 s for half a second.
            let recording = try await TestRecording.make(in: folder, frames: 8, rate: 2)
            let kept = [
                TimeRange(start: ms(750), end: ms(1200)), TimeRange(start: ms(2900), end: ms(3400)),
            ]
            let result = try await read(recording, kept: kept, at: [ms(750), ms(999), ms(1100), ms(2900), ms(3200)])
            #expect(result.seen.map(\.number) == [1, 1, 2, 5, 6])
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

import AVFoundation
import AppKit
import CoreVideo
import Metal
import SymlCore
import SymlExport
import SymlRender
import SymlTestSupport
import Synchronization
import Testing

@testable import SymlApp

/// Plays a real movie: 20 frames at 10 FPS, frame `i` a flat grey of `i × 12`.
@MainActor @Suite(.movieTurn) struct PreviewMovieTests {
    let movieURL: URL
    static let frameCount = 20

    init() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PreviewMovieTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        movieURL = folder.appendingPathComponent("screen.mov")
        try await Self.writeMovie(to: movieURL)
    }

    static func grey(ofFrame index: Int) -> Int { index * 12 }

    /// Writes a movie with a frame at each of `times`, all on one clock, or every 100 ms.
    static func writeMovie(to url: URL, framesAt times: [CMTime]? = nil, end: CMTime? = nil) async throws {
        let times = times ?? (0..<frameCount).map { CMTime(value: Int64($0), timescale: 10) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 128,
            ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 90_000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for (index, time) in times.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            let buffer = try makeBuffer(grey: UInt8(grey(ofFrame: index)))
            #expect(adaptor.append(buffer, withPresentationTime: time))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end ?? CMTime(value: Int64(frameCount), timescale: 10))
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    static func makeBuffer(grey: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 128, 128, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels))
        let bytes = CVPixelBufferGetBytesPerRow(pixels) * 128
        memset(base, Int32(grey), bytes)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    /// The grey in the middle of a decoded BGRA frame.
    static func centre(of buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let height = CVPixelBufferGetHeight(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        return Int(base[(height / 2) * row + (width / 2) * 4 + 1])
    }

    /// Seeks the paused movie to `time` and waits 10 s or more for it to hand over that frame.
    /// The one from before can still be there for a moment after the seek has finished. A
    /// frame of the recording lasts 100 ms.
    ///
    /// Without one it fails, and looks on for twice as long, so the failure says whether the frame
    /// was slow to come or never came.
    func frame(of movie: PreviewMovie, at time: MediaTime) async throws -> (buffer: CVPixelBuffer, time: MediaTime) {
        let sought = Flag()
        movie.seek(to: time) { sought.isSet = true }
        let began = ContinuousClock.now
        var seekEnded: Duration?
        func look(times: Int) async throws -> (buffer: CVPixelBuffer, time: MediaTime)? {
            for _ in 0..<times {
                // Asked for all the while, as the preview does at each refresh.
                let frame = movie.frame(forHostTime: CACurrentMediaTime())
                if sought.isSet {
                    seekEnded = seekEnded ?? ContinuousClock.now - began
                    if let frame, frame.time <= time, time - frame.time < .milliseconds(100) { return frame }
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            return nil
        }
        if let frame = try await look(times: 10_000) { return frame }
        let waited = ContinuousClock.now - began
        let state = """
            the seek \(seekEnded.map { "ended after \($0)" } ?? "had not ended"); \
            on show: \(movie.frame.map { "the frame at \($0.time)" } ?? "nothing"); \
            the player is at \(movie.item?.currentTime().seconds ?? -1) s, status \(movie.item?.status.rawValue ?? -1), \
            error \(movie.item?.error.map { "\($0)" } ?? "none")
            """
        let late = try await look(times: 20_000) != nil
        let end = ContinuousClock.now - began
        let outcome = late ? "it came after \(end)" : "it had not come after \(end)"
        Issue.record("no frame for \(time) after \(waited): \(state); \(outcome)")
        throw CancellationError()
    }

    @MainActor final class Flag {
        var isSet = false
    }

    func show(_ timeline: Timeline, in movie: PreviewMovie) throws {
        try movie.show(timeline, at: .zero) {}
    }

    func timeline(cutting start: Int64, _ end: Int64) -> Timeline {
        Timeline(
            sourceDuration: .milliseconds(2_000),
            cuts: [.init(id: "cut-1", range: TimeRange(start: .milliseconds(start), end: .milliseconds(end)))])
    }

    @Test func readsTheRecordingsOwnFrameRate() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        #expect(abs(movie.framesPerSecond - 10) < 0.01)
    }

    @Test func joinsTheKeptSpansIntoTheFinishedVideo() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_000), in: movie)
        #expect(movie.duration == .milliseconds(1_500))
        // The same spans again change nothing; new ones join again on the same output.
        #expect(try !movie.show(timeline(cutting: 500, 1_000), at: .zero) {})
        #expect(try movie.show(timeline(cutting: 500, 1_500), at: .zero) {})
        #expect(movie.duration == .milliseconds(1_000))
    }

    @Test func showsTheRecordingFrameAfterACut() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_000), in: movie)
        // 0.75 s into the finished video is 1.25 s into the recording: frame 12.
        let frame = try await frame(of: movie, at: .milliseconds(750))
        #expect(abs(Self.centre(of: frame.buffer) - Self.grey(ofFrame: 12)) <= 5)
        // The frame shown at 0.75 s started at 0.7 s in the finished video.
        #expect(frame.time == .milliseconds(700))
    }

    @Test func scrubbingBackOverAFrameShowsItAtOnce() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        let first = try await frame(of: movie, at: .milliseconds(1_250))
        #expect(first.time == .milliseconds(1_200))
        #expect(movie.keptFrames >= 1)
        _ = try await frame(of: movie, at: .milliseconds(1_550))
        // Back to a time the first frame was shown for, or one between it and its start.
        let sought = Flag()
        #expect(movie.seek(to: .milliseconds(1_220)) { sought.isSet = true })
        let kept = try #require(movie.frame(forHostTime: CACurrentMediaTime()))
        #expect(kept.buffer === first.buffer)
        #expect(kept.time == .milliseconds(1_200))
        // A time past what it was shown for is sought as before, and shows its own frame.
        #expect(!movie.seek(to: .milliseconds(1_300)) {})
        let next = try await frame(of: movie, at: .milliseconds(1_300))
        #expect(abs(Self.centre(of: next.buffer) - Self.grey(ofFrame: 13)) <= 5)
        // What was kept after a frame shown lately stood in is the sought frame, not one
        // left waiting from before.
        #expect(movie.seek(to: .milliseconds(1_300)) {})
        let keptNext = try #require(movie.frame(forHostTime: CACurrentMediaTime()))
        #expect(keptNext.time == .milliseconds(1_300))
        #expect(abs(Self.centre(of: keptNext.buffer) - Self.grey(ofFrame: 13)) <= 5)
        // From a frame shown lately back to where the player still is, it shows that again.
        #expect(movie.seek(to: .milliseconds(1_220)) {})
        let again = try await frame(of: movie, at: .milliseconds(1_350))
        #expect(abs(Self.centre(of: again.buffer) - Self.grey(ofFrame: 13)) <= 5)
        // New spans put other frames at those times: nothing kept is shown for them.
        try show(timeline(cutting: 500, 1_000), in: movie)
        #expect(movie.keptFrames == 0)
        #expect(!movie.seek(to: .milliseconds(1_220)) {})
        // The first one kept for them is from the new video: 1.7 s into the recording.
        _ = try await frame(of: movie, at: .milliseconds(1_220))
        _ = try await frame(of: movie, at: .milliseconds(1_450))
        #expect(movie.seek(to: .milliseconds(1_220)) {})
        let new = try #require(movie.frame(forHostTime: CACurrentMediaTime()))
        #expect(new.time == .milliseconds(1_200))
        #expect(abs(Self.centre(of: new.buffer) - Self.grey(ofFrame: 17)) <= 5)
    }

    @Test func aJumpPastAKeptFrameShowsTheLastDecodedOneAtOnce() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(1_250))
        let last = try await frame(of: movie, at: .milliseconds(1_520))
        #expect(movie.seek(to: .milliseconds(1_220)) {})
        // Past the time the last frame was asked for, but still inside it.
        #expect(!movie.seek(to: .milliseconds(1_580)) {})
        #expect(movie.frame?.time == last.time)
        // Also when a seek to a place before it came in between and never finished.
        #expect(movie.seek(to: .milliseconds(1_220)) {})
        // Held back: a decoder can also be quick enough to have its frame ready at once.
        let sendSeek = movie.sendSeek
        var held: [CMTime] = []
        movie.sendSeek = { _, time, _ in held.append(time) }
        #expect(!movie.seek(to: .milliseconds(1_350)) {})
        #expect(held == [CMTime(value: 1_350, timescale: 1_000)])
        movie.sendSeek = sendSeek
        #expect(!movie.seek(to: .milliseconds(1_590)) {})
        #expect(movie.frame?.time == last.time)
    }

    /// Now and then the player goes where it is sent and never says so.
    @Test func aSeekThePlayerSaysNothingAboutStillEnds() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        var answer: (@Sendable (Bool) -> Void)?
        movie.sendSeek = { player, time, ended in
            answer = ended
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        }
        let shown = try await frame(of: movie, at: .milliseconds(1_220))
        #expect(shown.time == .milliseconds(1_200))
        #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: 12)) <= 5)
        #expect(movie.shownFor == .milliseconds(1_220))
        // Inside the same frame, which the player does not give again.
        #expect(try await frame(of: movie, at: .milliseconds(1_270)).time == .milliseconds(1_200))
        #expect(movie.shownFor == .milliseconds(1_270))

        var starts = 0
        movie.play(from: .milliseconds(300)) { starts += 1 }
        try await wait {
            _ = movie.frame(forHostTime: CACurrentMediaTime())
            return starts > 0
        }
        #expect(movie.isPlaying)
        // An answer that comes late after all does not play on.
        movie.pause()
        let late = try #require(answer)
        late(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(starts == 1)
        #expect(!movie.isPlaying)
    }

    /// The cut ends in the middle of frame 10, so the player can say it starts before the splice.
    @Test func aSeekToAFrameWithItsStartCutOffStillEnds() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_050), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        movie.sendSeek = { player, time, _ in
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        }
        let shown = try await frame(of: movie, at: .milliseconds(520))
        #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: 10)) <= 5)
    }

    /// A movie can end a little before its project does.
    @Test func aSeekPastTheEndOfTheMovieStillEnds() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_500)), in: movie)
        #expect(movie.duration == .milliseconds(2_000))
        _ = try await frame(of: movie, at: .milliseconds(100))
        movie.sendSeek = { player, time, _ in
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        }
        let ended = Flag()
        movie.seek(to: .milliseconds(2_300)) { ended.isSet = true }
        try await wait {
            _ = movie.frame(forHostTime: CACurrentMediaTime())
            return ended.isSet
        }
        #expect(movie.frame?.time == .milliseconds(1_900))
    }

    /// The player says it is at the place while it still decodes the picture for it. In a large
    /// recording that can take long, and what is on show is not for that place yet.
    @Test func aSeekWhosePictureHasNotComeDoesNotEnd() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        // Without an output the player gives no picture.
        let item = try #require(movie.item)
        for output in item.outputs { item.remove(output) }
        movie.sendSeek = { player, time, _ in
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        }
        let ended = Flag()
        movie.seek(to: .milliseconds(1_220)) { ended.isSet = true }
        try await wait { item.currentTime() == PreviewMovie.cmTime(.milliseconds(1_220)) }
        let end = ContinuousClock.now + movie.answerLimit * 2
        while ContinuousClock.now < end {
            _ = movie.frame(forHostTime: CACurrentMediaTime())
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!ended.isSet)
        #expect(movie.shownFor == .milliseconds(100))
    }

    @Test func aFrameDecodedWithoutItsPictureIsDecodedAgain() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_000), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        // The player's frame and the first one read again have no picture.
        var empty = 2
        movie.isEmpty = { buffer in
            guard empty > 0 else { return PreviewMovie.isEmpty(buffer) }
            empty -= 1
            return true
        }
        let late = Flag()
        movie.frameCameLate = { late.isSet = true }
        let shown = try await frame(of: movie, at: .milliseconds(720))
        #expect(empty == 0 && late.isSet)
        #expect(shown.time == .milliseconds(700))
        #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: 12)) <= 5)
        // It is kept for scrubbing like any other.
        _ = try await frame(of: movie, at: .milliseconds(100))
        #expect(movie.seek(to: .milliseconds(720)) {})
    }

    /// Seeks to `time`, where frame `index` is on show, and has it come without its picture
    /// the first time. Waits up to 10 s for it to be decoded again, and checks the picture.
    /// Returns when it starts showing.
    func decodeAgain(frame index: Int, in movie: PreviewMovie, at time: MediaTime) async throws -> MediaTime {
        var isFirst = true
        movie.isEmpty = { buffer in
            // The frame from before can come once more, and is no answer either.
            guard abs(Self.centre(of: buffer) - Self.grey(ofFrame: index)) <= 5 else { return true }
            defer { isFirst = false }
            return isFirst
        }
        let late = Flag()
        movie.frameCameLate = { late.isSet = true }
        movie.seek(to: time) {}
        for _ in 0..<10_000 where !late.isSet {
            _ = movie.frame(forHostTime: CACurrentMediaTime())
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(late.isSet, "no frame was decoded again")
        let shown = try #require(movie.frame(forHostTime: CACurrentMediaTime()))
        #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: index)) <= 5, "frame \(index)")
        return shown.time
    }

    /// The cut ends in the middle of frame 10, so the frame starts before the splice, where
    /// the finished video shows frame 4.
    @Test func aFrameWithItsStartCutOffIsDecodedAgain() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_050), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        // It starts showing at the splice.
        let start = try await decodeAgain(frame: 10, in: movie, at: .milliseconds(520))
        #expect(start == .milliseconds(500))
    }

    /// The picture was still for so long that the frame starts before the one on show, even
    /// before the finished video does.
    @Test func aLongStillFrameWithItsStartCutOffIsDecodedAgain() async throws {
        let url = movieURL.deletingLastPathComponent().appendingPathComponent("still.mov")
        let times = [0, 1, 2, 3, 4, 15].map { CMTime(value: $0, timescale: 10) }
        try await Self.writeMovie(to: url, framesAt: times)
        let movie = try await PreviewMovie(url: url)
        try show(timeline(cutting: 380, 1_400), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(350))
        let start = try await decodeAgain(frame: 4, in: movie, at: .milliseconds(400))
        #expect(start == .milliseconds(380))
    }

    /// At 60 FPS most frames start between two whole nanoseconds.
    @Test func aFrameThatStartsBetweenNanosecondsIsDecodedAgain() async throws {
        let url = movieURL.deletingLastPathComponent().appendingPathComponent("sixty.mov")
        let times = (0..<Self.frameCount).map { CMTime(value: Int64($0) * 1_500, timescale: 90_000) }
        try await Self.writeMovie(to: url, framesAt: times, end: CMTime(value: 30_000, timescale: 90_000))
        let movie = try await PreviewMovie(url: url)
        try show(Timeline(sourceDuration: .milliseconds(333)), in: movie)
        for index in [4, 7, 11, 17] {
            // The first whole nanosecond the frame is on show for.
            let start = MediaTime(nanoseconds: (Int64(index) * 1_000_000_000 + 59) / 60)
            #expect(try await decodeAgain(frame: index, in: movie, at: start + .milliseconds(5)) == start)
        }
    }

    /// A look at the pixels can cost a copy of the whole frame, so while playing there is
    /// none. The frame the movie stops on is looked at.
    @Test func aFramePlayedWithoutItsPictureIsDecodedAgainOnceStopped() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        var looks = 0
        let started = Flag()
        movie.play(from: .milliseconds(100)) {
            looks = 0
            started.isSet = true
        }
        movie.isEmpty = { buffer in
            looks += 1
            return looks == 1 || PreviewMovie.isEmpty(buffer)
        }
        var played: (buffer: CVPixelBuffer, time: MediaTime)?
        for _ in 0..<10_000 {
            if started.isSet, let frame = movie.frame(forHostTime: CACurrentMediaTime()),
                frame.time > .milliseconds(150)
            {
                played = frame
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        let last = try #require(played)
        #expect(looks == 0)
        movie.pause()
        let shown = try await frame(of: movie, at: last.time + .milliseconds(50))
        #expect(looks >= 1)
        #expect(shown.time == last.time)
        #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: Int(last.time.nanoseconds / 100_000_000))) <= 5)
    }

    /// While the frame is decoded again, the playhead moves: first inside the same frame,
    /// which the player may not give again, then on to another one.
    @Test func movingOnWhileAFrameIsDecodedAgainShowsTheFrameThere() async throws {
        for (time, index) in [(730, 7), (1_220, 12)] {
            let movie = try await PreviewMovie(url: movieURL)
            try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
            _ = try await frame(of: movie, at: .milliseconds(100))
            var passedOver = false
            movie.isEmpty = { buffer in
                defer { passedOver = true }
                return !passedOver || PreviewMovie.isEmpty(buffer)
            }
            movie.seek(to: .milliseconds(710)) {}
            let end = ContinuousClock.now + .seconds(10)
            while !passedOver, ContinuousClock.now < end {
                _ = movie.frame(forHostTime: CACurrentMediaTime())
                await Task.yield()
            }
            #expect(passedOver)
            _ = try await frame(of: movie, at: .milliseconds(Int64(time)))
            // Long enough for a frame that comes too late.
            try await Task.sleep(for: .milliseconds(300))
            let shown = try #require(movie.frame(forHostTime: CACurrentMediaTime()))
            #expect(shown.time == .milliseconds(Int64(index * 100)))
            #expect(abs(Self.centre(of: shown.buffer) - Self.grey(ofFrame: index)) <= 5)
        }
    }

    /// The recording is then at fault, not the decoder, and the preview shows what is there.
    @Test func aFrameThatStaysWithoutAPictureIsShownAsItIs() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(100))
        var asked = 0
        movie.isEmpty = { _ in
            asked += 1
            return true
        }
        let shown = try await frame(of: movie, at: .milliseconds(1_520))
        #expect(asked == 3)
        #expect(shown.time == .milliseconds(1_500))
        #expect(!movie.seek(to: .milliseconds(1_520)) {}, "a frame without a picture was kept for scrubbing")
    }

    @Test func onlyAFrameThatIsSeeThroughEverywhereIsEmpty() throws {
        let buffer = try Self.makeBuffer(grey: 0)
        #expect(PreviewMovie.isEmpty(buffer))
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        // The last pixel's alpha.
        base.storeBytes(of: 1, toByteOffset: 127 * CVPixelBufferGetBytesPerRow(buffer) + 511, as: UInt8.self)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(!PreviewMovie.isEmpty(buffer))
    }

    @Test func playingGivesTheKeptFramesBack() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
        _ = try await frame(of: movie, at: .milliseconds(1_250))
        #expect(movie.keptFrames >= 1)
        movie.play(from: .milliseconds(100)) {}
        #expect(movie.keptFrames == 0)
        #expect(movie.frame != nil)
        movie.pause()
    }

    /// The preview of a package that holds this suite's movie.
    private func makePreview(
        of recorded: URL? = nil, lasting duration: MediaTime = .milliseconds(2_000), events: [InputEvent] = [],
        makeRenderer: @escaping @MainActor () async throws -> PreviewRenderer = { try await PreviewRenderer.make() }
    ) throws -> (view: PreviewLayerView, model: EditorModel, movie: URL) {
        let folder = movieURL.deletingLastPathComponent()
        let package = folder.appendingPathComponent("Recording.syml")
        var project = Project(
            recording: Recording(video: "screen.mov", pixelWidth: 128, pixelHeight: 128), duration: duration)
        if !events.isEmpty { project.recording.events = "events.jsonl" }
        try ProjectFile.save(project, package: package)
        if !events.isEmpty {
            try InputEventLog.encode(events).write(to: package.appendingPathComponent("events.jsonl"))
        }
        let movie = package.appendingPathComponent("screen.mov")
        try FileManager.default.copyItem(at: recorded ?? movieURL, to: movie)
        let model = EditorModel(try EditorPackage.open(package))
        let playback = try #require(model.playback)
        return (PreviewLayerView(model: model, playback: playback, makeRenderer: makeRenderer), model, movie)
    }

    private func makeWindow(for view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 90), styleMask: .titled, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    /// Waits up to 10 s until `holds`.
    private func wait(until holds: () -> Bool) async throws {
        for _ in 0..<10_000 where !holds() { try await Task.sleep(for: .milliseconds(1)) }
        #expect(holds())
    }

    /// What an item sends when macOS's video service stops under it.
    private func fail(_ movie: PreviewMovie) throws {
        let item = try #require(movie.item)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
    }

    @Test func aMovieWhosePlayerGivesUpIsOpenedAgainOnce() async throws {
        let (view, model, _) = try makePreview()
        let window = makeWindow(for: view)
        try await wait { view.movie != nil && view.renderer != nil }
        let first = try #require(view.movie)
        try fail(first)
        try await wait { view.movie != nil && view.movie !== first }
        #expect(model.canEdit)
        let second = try #require(view.movie)
        // It plays as the first one did, and the one before has no say any more.
        #expect(try await frame(of: second, at: .milliseconds(1_250)).time == .milliseconds(1_200))
        try fail(first)

        model.playback?.togglePlay(clock: 0)
        view.changed()
        #expect(view.isRefreshing)
        try fail(second)
        try await wait { model.hasPreviewFailed }
        #expect(view.movie == nil)
        #expect(model.playback?.isPlaying == false)
        #expect(model.canEdit)
        #expect(!view.isRefreshing)
        view.changed()
        #expect(!view.isRefreshing)
        window.contentView = nil
    }

    /// The movie is opened by its path, which a rename changes under it.
    @Test func aRecordingRenamedWhileItsMovieOpensIsShown() async throws {
        let (view, model, _) = try makePreview(events: [InputEvent(time: .zero, kind: .move(x: 40, y: 48))])
        let window = makeWindow(for: view)
        for name in ["one", "two", "three"] {
            #expect(await model.rename(to: name).value == .renamed(name: name, savedFile: .none))
        }
        try await wait { (view.movie != nil || !model.canEdit) && view.renderer != nil && model.hasClicks != nil }
        #expect(model.canEdit)
        #expect(model.hasPointerData)
        window.contentView = nil
    }

    @Test func aRecordingRenamedWhileItIsOpenPlaysOn() async throws {
        let (view, model, _) = try makePreview()
        let window = makeWindow(for: view)
        try await wait { view.movie != nil && view.renderer != nil }
        let movie = try #require(view.movie)
        #expect(await model.rename(to: "Signup bug").value == .renamed(name: "Signup bug", savedFile: .none))
        // A cut joins the movie's spans again, from the file at its new place.
        try model.apply(.cut(TimeRange(start: .milliseconds(500), end: .milliseconds(1_000))))
        view.changed()
        let frame = try await frame(of: movie, at: .milliseconds(750))
        #expect(abs(Self.centre(of: frame.buffer) - Self.grey(ofFrame: 12)) <= 5)
        #expect(view.movie === movie)
        #expect(!model.hasPreviewFailed)
        window.contentView = nil
    }

    @Test func aMovieThatCannotBeOpenedAgainIsSaidToBeUnplayable() async throws {
        let (view, model, movie) = try makePreview()
        let window = makeWindow(for: view)
        try await wait { view.movie != nil && view.renderer != nil }
        model.playback?.togglePlay(clock: 0)
        try FileManager.default.removeItem(at: movie)
        try fail(try #require(view.movie))
        try await wait { model.hasPreviewFailed }
        #expect(model.playback?.isPlaying == false)
        #expect(!view.isRefreshing)
        window.contentView = nil
    }

    @Test func aPreviewWithoutARendererIsSaidToBeUnplayable() async throws {
        let (view, model, _) = try makePreview { throw RenderError.shaderCompilation("no") }
        let window = makeWindow(for: view)
        try await wait { model.hasPreviewFailed }
        // The movie, which opens meanwhile, tells its frame rate and starts nothing.
        try await wait { model.recordingFramesPerSecond > 0 }
        #expect(view.movie == nil)
        #expect(!view.isRefreshing)
        window.contentView = nil
    }

    /// The preview of 20 seconds, so a slow test is never at the end.
    private func makeLongPreview() async throws -> (view: PreviewLayerView, model: EditorModel, movie: URL) {
        let url = movieURL.deletingLastPathComponent().appendingPathComponent("long.mov")
        let times = [0, 1, 100].map { CMTime(value: $0, timescale: 10) }
        try await Self.writeMovie(to: url, framesAt: times, end: CMTime(value: 200, timescale: 10))
        return try makePreview(of: url, lasting: .milliseconds(20_000))
    }

    /// As when the decoder falls behind on a busy Mac.
    @Test func aMovieThatStopsBeforeItsEndIsPlayedOnFromThePlayhead() async throws {
        let (view, model, _) = try await makeLongPreview()
        try await wait { view.movie != nil }
        let movie = try #require(view.movie)
        let playback = try #require(model.playback)
        func refresh() { view.keepInStep(movie, at: CACurrentMediaTime()) }
        playback.togglePlay(clock: 0)
        try await wait {
            refresh()
            return playback.playhead > .zero
        }
        movie.pause()
        refresh()
        #expect(playback.isPlaying)
        let stopped = playback.playhead
        #expect(stopped < playback.lastFrameTime)
        try await wait {
            refresh()
            return playback.playhead > stopped
        }
        #expect(playback.isPlaying)
        view.stop()
    }

    /// The preview of a screen that stays still: the recording has no frame after its first
    /// moment, while the pointer moves for 12 of its 20 seconds and then rests. It is ready
    /// to draw, at a size of 160 x 90 points.
    private func makeStillPreview() async throws -> StillPreview {
        let url = movieURL.deletingLastPathComponent().appendingPathComponent("still.mov")
        // A 60th of a second apart, so the saved video has 60 frames a second.
        let times = [0, 1, 2].map { CMTime(value: $0, timescale: 60) }
        try await Self.writeMovie(to: url, framesAt: times, end: CMTime(value: 20, timescale: 1))
        let events = (0...1_200).map {
            InputEvent(time: .milliseconds($0 * 10), kind: .move(x: 10 + Double($0) / 12, y: 64))
        }
        let (view, model, _) = try makePreview(of: url, lasting: .milliseconds(20_000), events: events)
        view.frame = NSRect(x: 0, y: 0, width: 160, height: 90)
        view.layout()
        let size = try #require(view.layer as? CAMetalLayer).drawableSize
        try await wait { view.movie != nil && view.renderer != nil && model.hasClicks != nil }
        let target = try #require(view.renderer).compositor.makeTarget(
            width: Int(size.width), height: Int(size.height))
        let still = StillPreview(
            view: view, model: model, movie: try #require(view.movie), playback: try #require(model.playback),
            plan: CompositionPlan(project: model.project, events: events), size: size,
            metrics: try await CursorBitmap.systemArrow().metrics)
        view.nextTarget = { _ in
            still.draws += 1
            return (target, nil)
        }
        try await wait {
            still.refresh()
            return still.draws > 0
        }
        return still
    }

    @MainActor private final class StillPreview {
        let view: PreviewLayerView
        let model: EditorModel
        let movie: PreviewMovie
        let playback: PreviewPlayback
        private let plan: CompositionPlan
        private let size: CGSize
        private let metrics: CursorMetrics
        /// How many frames were drawn.
        var draws = 0

        init(
            view: PreviewLayerView, model: EditorModel, movie: PreviewMovie, playback: PreviewPlayback,
            plan: CompositionPlan, size: CGSize, metrics: CursorMetrics
        ) {
            (self.view, self.model, self.movie, self.playback) = (view, model, movie, playback)
            (self.plan, self.size, self.metrics) = (plan, size, metrics)
        }

        /// A refresh of a 60 Hz display.
        func refresh(at time: CFTimeInterval = CACurrentMediaTime()) {
            _ = view.draw(at: PreviewRefresh(time: time, duration: 1.0 / 60))
        }

        /// The cursor in the frame last drawn.
        var cursor: CursorFrame? { view.redraw.drawn?.cursor }

        /// The cursor the saved video has at `time`.
        func savedCursor(at time: MediaTime) -> CursorFrame? {
            plan.cursorFrame(atOutput: time, width: Int(size.width), height: Int(size.height), metrics: metrics)
        }

        /// Draws a second of refreshes from `start` at once. Returns the cursor's place in each
        /// one that was drawn, and how many refreshes brought a new frame of the movie.
        func second(from start: CFTimeInterval) -> (cursors: [Double], new: Int) {
            var result = (cursors: [Double](), new: 0)
            for index in 0..<60 {
                let before = (draws: draws, frame: movie.frame?.buffer)
                refresh(at: start + Double(index) / 60)
                if movie.frame?.buffer !== before.frame { result.new += 1 }
                if draws > before.draws { result.cursors.append(cursor?.x ?? -1) }
            }
            return result
        }
    }

    @Test func theCursorMovesOnWhileTheScreenIsStill() async throws {
        let still = try await makeStillPreview()
        let playback = still.playback
        playback.togglePlay(clock: 0)
        try await wait {
            still.refresh()
            return playback.playhead > .zero
        }
        let started = CACurrentMediaTime()
        let moving = still.second(from: started + 0.1)
        #expect(moving.cursors.count == 60)
        #expect(moving.new <= 3)
        #expect(zip(moving.cursors, moving.cursors.dropFirst()).allSatisfy { $0 < $1 }, "\(moving.cursors)")

        // It rests from 12 s on.
        _ = still.second(from: started + 13)
        let resting = still.second(from: started + 14)
        #expect(resting.cursors.count <= resting.new)

        // Paused, the cursor is where the saved video has it, not where the last frame came.
        playback.seek(to: .milliseconds(5_000))
        let saved = try #require(still.savedCursor(at: playback.playhead))
        try await wait {
            still.refresh()
            return still.cursor == saved
        }
        still.view.stop()
    }

    @Test func zoomingAndMovingThePreviewDrawNoNewFrame() async throws {
        let still = try await makeStillPreview()
        let view = still.view
        let layer = try #require(view.layer as? CAMetalLayer)
        let pane = PreviewPane(picture: view, zoom: PreviewZoomModel(editor: still.model))
        // The saved video is 128 pixels wide. First in less room than that, then in more.
        let small = PreviewFit(stage: CGSize(width: 120, height: 120), savedWidth: 128, savedHeight: 128, scale: 1)
        let large = PreviewFit(stage: CGSize(width: 900, height: 900), savedWidth: 128, savedHeight: 128, scale: 1)
        func draws(_ show: () -> Void) -> Int {
            let before = still.draws
            show()
            view.layoutSubtreeIfNeeded()
            for _ in 0..<3 { still.refresh() }
            return still.draws - before
        }
        func zoomed(_ amount: Double, _ fit: PreviewFit) -> CGRect {
            CGRect(x: -10, y: -10 * amount, width: fit.frame.width * amount, height: fit.frame.height * amount)
        }
        #expect(draws { pane.show(small.frame, in: small) } == 1)
        #expect(layer.drawableSize == CGSize(width: 56, height: 56))
        // Past the size it was drawn at it is drawn once more, at the saved size.
        #expect(draws { pane.show(zoomed(1.5, small), in: small) } == 1)
        #expect(layer.drawableSize == CGSize(width: 128, height: 128))
        #expect(draws { for step in 7...16 { pane.show(zoomed(Double(step) / 4, small), in: small) } } == 0)
        #expect(view.frame == zoomed(4, small))
        // With room for the saved size there is nothing to draw, fitted or not.
        #expect(draws { pane.show(large.frame, in: large) } == 0)
        #expect(draws { pane.show(zoomed(4, large), in: large) } == 0)
        #expect(layer.drawableSize == CGSize(width: 128, height: 128))
        view.stop()
    }

    /// Into the full-screen preview and back. Out of a window for good it stops.
    @Test func goingToAnotherWindowKeepsTheMoviePlaying() async throws {
        let still = try await makeStillPreview()
        let (view, zoom) = (still.view, PreviewZoomModel(editor: still.model))
        let editor = PreviewPane(picture: view, zoom: zoom)
        let editorWindow = makeWindow(for: editor)
        still.playback.togglePlay(clock: 0)
        try await wait {
            still.refresh()
            return still.movie.isPlaying
        }
        let display = PreviewPane(picture: view, zoom: zoom, isBorrowed: true)
        #expect(view.superview === editor)
        let displayWindow = makeWindow(for: display)
        #expect(view.window === displayWindow)
        #expect(still.movie.isPlaying)
        #expect(view.isRefreshing)
        // Laying the editor out meanwhile does not move it.
        let fit = PreviewFit(stage: CGSize(width: 900, height: 900), savedWidth: 128, savedHeight: 128, scale: 1)
        let before = view.frame
        editor.show(fit.frame, in: fit)
        #expect(view.frame == before)

        editor.take()
        #expect(view.window === editorWindow)
        #expect(view.frame == fit.frame)
        #expect(zoom.fit == fit)
        #expect(still.movie.isPlaying)
        #expect(view.isRefreshing)
        #expect(still.playback.isPlaying)

        editorWindow.contentView = nil
        #expect(!still.movie.isPlaying)
        #expect(!view.isRefreshing)
    }

    @Test func aPressOnThePictureIsAClickOrADrag() throws {
        let (view, model, _) = try makePreview()
        let zoom = PreviewZoomModel(editor: model)
        let pane = PreviewPane(picture: view, zoom: zoom)
        let window = makeWindow(for: NSView())
        window.setContentSize(NSSize(width: 800, height: 600))
        let stage = try #require(window.contentView)
        stage.addSubview(pane)
        let fit = PreviewFit(stage: stage.bounds.size, savedWidth: 128, savedHeight: 128, scale: 1)
        pane.frame = CGRect(x: 0, y: stage.bounds.height - fit.view.height, width: 800, height: fit.view.height)
        zoom.fit = fit
        pane.show(zoom.zoom.frame(in: fit), in: fit)
        var clicks = 0
        pane.click = { clicks += 1 }

        // The places here are in the pane, from its top left.
        func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: pane.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: pane.mouseDown(with: event)
            case .leftMouseDragged: pane.mouseDragged(with: event)
            default: pane.mouseUp(with: event)
            }
        }
        // Beside the picture nothing is pressed.
        #expect(stage.hitTest(pane.convert(CGPoint(x: 10, y: 300), to: stage)) !== pane)
        #expect(stage.hitTest(pane.convert(CGPoint(x: 400, y: 300), to: stage)) === pane)
        try send(.leftMouseDown, 400, 300)
        try send(.leftMouseUp, 400, 300)
        #expect(clicks == 1)
        try send(.leftMouseDown, 400, 300)
        try send(.leftMouseUp, 10, 300)
        #expect(clicks == 1)

        zoom.toggle()
        let before = zoom.zoom.frame(in: fit)
        pane.show(before, in: fit)
        try send(.leftMouseDown, 400, 300)
        try send(.leftMouseDragged, 420, 330)
        let after = zoom.zoom.frame(in: fit)
        #expect(after.minX == before.minX + 20)
        #expect(after.minY == before.minY + 30)
        try send(.leftMouseUp, 420, 330)
        #expect(clicks == 1)
        view.stop()
        window.contentView = nil
    }

    /// Play at the end starts again from the first frame, whose picture takes a moment.
    @Test func theCursorStaysAtTheEndUntilTheFirstPictureIsThereAgain() async throws {
        let still = try await makeStillPreview()
        let (movie, playback) = (still.movie, still.playback)
        playback.toEnd()
        let end = try #require(still.savedCursor(at: playback.playhead))
        let start = try #require(still.savedCursor(at: .zero))
        #expect(end != start)
        try await wait {
            still.refresh()
            return movie.shownFor == playback.playhead && still.cursor == end
        }

        var sent: (player: AVPlayer, time: CMTime, ended: @Sendable (Bool) -> Void)?
        movie.sendSeek = { sent = ($0, $1, $2) }
        movie.answerLimit = .seconds(60)
        playback.togglePlay(clock: 0)
        for _ in 0..<3 { still.refresh() }
        #expect(playback.playhead == .zero)
        #expect(still.cursor == end)

        // Its picture comes before the seek is said to have ended.
        let seek = try #require(sent)
        seek.player.seek(
            to: seek.time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        try await wait {
            still.refresh()
            return still.cursor == start
        }
        #expect(!movie.isPlaying)
        seek.ended(true)
        try await wait {
            still.refresh()
            return playback.playhead > .zero
        }
        #expect(playback.isPlaying)
        still.view.stop()
    }

    /// The place changes at every refresh, as in a steady drag of the playhead.
    @Test func theCursorFollowsADragOverAStillScreen() async throws {
        let still = try await makeStillPreview()
        let (movie, playback) = (still.movie, still.playback)
        func rest(at time: MediaTime) async throws {
            playback.seek(to: time)
            let saved = try #require(still.savedCursor(at: playback.playhead))
            try await wait {
                still.refresh()
                return movie.shownFor == playback.playhead && still.cursor == saved
            }
        }
        try await rest(at: .milliseconds(10_000))
        // The frame shown there started long before, and is kept. Going back over it, the
        // cursor is at the playhead in the same refresh.
        try await wait {
            still.refresh()
            return movie.keptFrames > 0
        }
        for step in 1...30 {
            playback.seek(to: .milliseconds(10_000 - Int64(step) * 50))
            let draws = still.draws
            still.refresh()
            #expect(still.draws == draws + 1)
            #expect(still.cursor == still.savedCursor(at: playback.playhead), "step \(step) back")
        }

        // On into film that was not shown yet, each place needs a seek. The cursor is at the
        // place of the last one that ended: one refresh behind, when each ends in time.
        try await rest(at: .milliseconds(10_000))
        for step in 1...30 {
            let before = playback.playhead
            playback.seek(to: .milliseconds(10_000 + Int64(step) * 50))
            let draws = still.draws
            still.refresh()
            if step > 1 { #expect(still.draws == draws + 1) }
            #expect(still.cursor == still.savedCursor(at: before), "step \(step) forward")
            try await wait { movie.shownFor == playback.playhead }
        }
        still.view.stop()
    }

    /// In a fast drag a picture can come after the next seek was sent, and its own seek never
    /// ends.
    @Test func theCursorIsNeverAheadOfALatePicture() async throws {
        let still = try await makeStillPreview()
        let (movie, playback) = (still.movie, still.playback)
        var held: (player: AVPlayer, time: CMTime)?
        movie.sendSeek = { player, time, _ in held = (player, time) }
        playback.seek(to: .milliseconds(1_000))
        let place = playback.playhead
        still.refresh()
        movie.sendSeek = { _, _, _ in }
        playback.seek(to: .milliseconds(2_000))
        still.refresh()
        // The player starts on the first one only now, so its picture can't come too early.
        let first = try #require(held)
        first.player.seek(
            to: first.time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        try await wait {
            still.refresh()
            return (movie.frame?.time ?? .zero) > .milliseconds(20)
        }
        #expect(still.cursor == still.savedCursor(at: place))
        still.view.stop()
    }

    /// A slow decoder ends a seek only after the next one was sent.
    @Test func aSeekThatEndsLateStillMovesTheCursorOn() async throws {
        let still = try await makeStillPreview()
        let (movie, playback) = (still.movie, still.playback)
        var ends: [@Sendable (Bool) -> Void] = []
        movie.sendSeek = { _, _, ended in ends.append(ended) }
        var places: [MediaTime] = []
        for step in 1...4 {
            playback.seek(to: .milliseconds(Int64(step) * 1_000))
            places.append(playback.playhead)
            still.refresh()
        }
        try #require(ends.count == 4)
        for index in [1, 0] { ends[index](true) }
        try await wait { movie.shownFor == places[1] }
        still.refresh()
        #expect(still.cursor == still.savedCursor(at: places[1]))
        // The one that ended last was for an earlier place.
        for _ in 0..<20 { await Task.yield() }
        #expect(movie.shownFor == places[1])
        ends[3](true)
        try await wait { movie.shownFor == places[3] }
        still.refresh()
        #expect(still.cursor == still.savedCursor(at: places[3]))
        still.view.stop()
    }

    @Test func aMovieThatStopsAtOnePlaceEachTimeIsOpenedAgain() async throws {
        let (view, model, _) = try await makeLongPreview()
        try await wait { view.movie != nil }
        let movie = try #require(view.movie)
        model.playback?.togglePlay(clock: 0)
        try await wait {
            guard let now = view.movie, now === movie else { return true }
            // Stopped as soon as it plays, so the playhead never moves.
            if now.isPlaying { now.pause() }
            view.keepInStep(now, at: CACurrentMediaTime())
            return false
        }
        #expect(model.playback?.isPlaying == true)
        #expect(!model.hasPreviewFailed)
        view.stop()
    }

    @Test func aPlayerThatStopsIsAtTheEndOnlyNearIt() {
        let duration = MediaTime.milliseconds(2_000)
        #expect(PreviewMovieRules.isEnd(duration, of: duration))
        #expect(PreviewMovieRules.isEnd(.milliseconds(1_900), of: duration))
        #expect(!PreviewMovieRules.isEnd(.milliseconds(1_700), of: duration))
    }

    @Test func aMovieIsOpenedAgainOnceAMinute() {
        let now = ContinuousClock.now
        #expect(PreviewMovieRules.opensAgain(after: nil, at: now))
        #expect(!PreviewMovieRules.opensAgain(after: now - .seconds(60), at: now))
        #expect(PreviewMovieRules.opensAgain(after: now - .seconds(61), at: now))
    }

    @Test func thePreviewWaitsForItsShaderWithoutHoldingUpTheWindow() async throws {
        let view = try makePreview().view
        // Made off the main actor, so it can't be there before this test first waits.
        #expect(view.renderer == nil)
        for _ in 0..<10_000 where view.renderer == nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(view.renderer != nil)
        view.stop()
    }

    @Test func theShaderIsCompiledOffTheMainThread() async throws {
        let threads = Mutex<[Bool]>([])
        _ = try await PreviewRenderer.make { threads.withLock { $0.append(Thread.isMainThread) } }
        #expect(threads.withLock { $0 } == [false])
    }

    @Test func aPreviewBehindAnotherWindowOrStoppedKeepsNoFrames() async throws {
        let view = try makePreview().view
        let window = makeWindow(for: view)
        for _ in 0..<10_000 where view.movie == nil { try await Task.sleep(for: .milliseconds(1)) }
        let movie = try #require(view.movie)
        _ = try await frame(of: movie, at: .milliseconds(1_250))
        #expect(movie.keptFrames >= 1)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(movie.keptFrames == 0)
        _ = try await frame(of: movie, at: .milliseconds(1_450))
        #expect(movie.keptFrames >= 1)
        view.stop()
        #expect(movie.keptFrames == 0)
    }

    @Test func aFrameHeldInAnIOSurfaceIsCountedByItsRows() throws {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        let status = CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA, attributes, &made)
        let buffer = try #require(status == kCVReturnSuccess ? made : nil)
        #expect(PreviewMovie.bytes(of: buffer) >= 64 * 32 * 4)
        var planar: CVPixelBuffer?
        let planarStatus = CVPixelBufferCreate(
            nil, 64, 32, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &planar)
        let twoPlanes = try #require(planarStatus == kCVReturnSuccess ? planar : nil)
        #expect(PreviewMovie.bytes(of: twoPlanes) >= 64 * 32 * 3 / 2)
    }

    @Test func keptSpansPastTheEndOfTheMovieAreClipped() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(Timeline(sourceDuration: .milliseconds(2_500)), in: movie)
        #expect(movie.duration == .milliseconds(2_000))
    }

    @Test func neverFollowsMediaInOtherFiles() {
        #expect(PreviewMovie.asset(at: movieURL).referenceRestrictions == .forbidAll)
    }

    @Test func refusesAMovieWhoseFramesAreInAnotherFile() async throws {
        let outside = AVURLAsset(url: movieURL)
        let whole = CMTimeRange(start: .zero, duration: try await outside.load(.duration))
        let inside = movieURL.deletingLastPathComponent().appendingPathComponent("reference.mov")
        // A movie that is only a list of where the other movie keeps its frames.
        let reference = try AVMutableMovie(settingsFrom: nil, options: nil)
        try reference.insertTimeRange(whole, of: outside, at: .zero, copySampleData: false)
        try reference.writeHeader(to: inside, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)
        let track = try #require(try await AVURLAsset(url: inside).loadTracks(withMediaType: .video).first)
        #expect(try await !track.load(.isSelfContained))

        await #expect(throws: CocoaError(.fileReadCorruptFile)) { try await PreviewMovie(url: inside) }
    }

    @Test func refusesAFileWithNoVideo() async throws {
        let text = movieURL.deletingLastPathComponent().appendingPathComponent("notes.mov")
        try Data("not a movie".utf8).write(to: text)
        await #expect(throws: (any Error).self) { try await PreviewMovie(url: text) }
    }

    @Test func thePreviewDrawsWhatTheCompositorDraws() async throws {
        let movie = try await PreviewMovie(url: movieURL)
        try show(timeline(cutting: 500, 1_000), in: movie)
        let frame = try await frame(of: movie, at: .milliseconds(250)).buffer
        let renderer = try PreviewRenderer()
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 128, pixelHeight: 128),
            duration: .milliseconds(2_000))
        let plan = CompositionPlan(project: project)
        let compositor = renderer.compositor

        let preview = try compositor.makeTarget(width: 160, height: 90)
        let endings = Mutex<[Bool]>([])
        try await Self.finish(
            try renderer.draw(frame, plan: plan, cursor: nil, at: .milliseconds(250), into: preview) { error in
                endings.withLock { $0.append(error == nil) }
            })
        try await wait { endings.withLock { $0 } == [true] }
        let direct = try compositor.makeTarget(width: 160, height: 90)
        let texture = try renderer.textures.texture(for: frame)
        let commands = try #require(compositor.renderDevice.queue.makeCommandBuffer())
        try compositor.encode(plan, frame: texture.texture, at: .milliseconds(250), into: direct, on: commands)
        commands.commit()
        try await Self.finish(commands)

        let previewBytes = try await read(preview, on: compositor.renderDevice)
        let directBytes = try await read(direct, on: compositor.renderDevice)
        #expect(previewBytes == directBytes)
    }

    @Test func thePreviewShowsWhatSaveMP4Saves() async throws {
        let package = movieURL.deletingLastPathComponent()
        var project = Project(
            recording: Recording(video: movieURL.lastPathComponent, pixelWidth: 128, pixelHeight: 128),
            duration: .milliseconds(2_000))
        // The default style, so the background, padding, corners and shadow are all drawn.
        project.timeline.cuts = [
            .init(id: "cut-1", range: TimeRange(start: .milliseconds(500), end: .milliseconds(1_000)))
        ]
        let movies = package.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: false)
        let saved = try await Exporter.export(project, in: package, toFolder: movies, name: "check")

        // 0.75 s into the finished video shows the frame from 0.7 s, recording frame 12.
        let movie = try await PreviewMovie(url: movieURL)
        try show(project.timeline, in: movie)
        let frame = try await frame(of: movie, at: .milliseconds(750))
        #expect(frame.time == .milliseconds(700))
        let renderer = try PreviewRenderer()
        let target = try renderer.compositor.makeTarget(width: saved.width, height: saved.height)
        try await Self.finish(
            try renderer.draw(
                frame.buffer, plan: CompositionPlan(project: project), cursor: nil, at: frame.time, into: target))
        let preview = try await read(target, on: renderer.compositor.renderDevice)

        let file = try await Self.savedFrame(of: saved.url, at: 0.7)
        try #require(file.count == preview.count)
        // Video compression moves values by a few levels, most at the corners' edges. The
        // frame next to this one is 12 levels apart over most of the picture, so a preview
        // showing the wrong frame, or drawn another way, is far outside these.
        let differences = zip(preview, file).map { abs(Int($0) - Int($1)) }
        let mean = Double(differences.reduce(0, +)) / Double(differences.count)
        let far = differences.count { $0 > 16 }
        #expect(mean <= 3, "mean difference \(mean)")
        #expect(far * 100 <= differences.count, "\(far) of \(differences.count) values differ by more than 16")
        let middle = (saved.height / 2 * saved.width + saved.width / 2) * 4 + 1
        #expect(abs(Int(preview[middle]) - Self.grey(ofFrame: 12)) <= 5)
        #expect(abs(Int(file[middle]) - Self.grey(ofFrame: 12)) <= 5)
    }

    /// The movie's folder as a package with pointer events in it, and a project that names
    /// them. The pointer rests at (40, 48) of the recording's 128 x 128 pixels.
    func projectWithPointer() throws -> (project: Project, package: URL) {
        let package = movieURL.deletingLastPathComponent()
        let events = [InputEvent(time: .zero, kind: .move(x: 40, y: 48))]
        try InputEventLog.encode(events).write(to: package.appendingPathComponent("pointer.jsonl"))
        var project = Project(
            recording: Recording(video: movieURL.lastPathComponent, pixelWidth: 128, pixelHeight: 128),
            duration: .milliseconds(2_000))
        project.recording.events = "pointer.jsonl"
        return (project, package)
    }

    /// Reads the pointer as the preview does: the arrow here, the rest off the main actor.
    func loadPointer(_ project: Project, in package: URL, for renderer: PreviewRenderer) async throws -> PreviewPointer
    {
        let arrow = try await CursorBitmap.systemArrow()
        nonisolated(unsafe) let device = renderer.compositor.renderDevice
        return await Task.detached {
            PreviewPointer.load(project: project, package: package, arrow: arrow, device: device)
        }.value
    }

    /// The pixels a cursor changed between two BGRA pictures of one frame: how many, and
    /// their middle. The arrow is black and white on a grey of 60, far more than video
    /// compression moves a value; its soft shadow is not counted.
    static func cursorPixels(_ with: [UInt8], _ without: [UInt8], width: Int) -> (count: Int, x: Double, y: Double) {
        var count = 0
        var sum = (x: 0, y: 0)
        for pixel in 0..<min(with.count, without.count) / 4
        where abs(Int(with[pixel * 4 + 1]) - Int(without[pixel * 4 + 1])) > 40 {
            count += 1
            sum.x += pixel % width
            sum.y += pixel / width
        }
        return (count, Double(sum.x) / Double(max(count, 1)), Double(sum.y) / Double(max(count, 1)))
    }

    @Test func thePreviewShowsTheCursorSaveMP4Saves() async throws {
        // Zoom is off, as in a new project: the cursor does not depend on one.
        let made = try projectWithPointer()
        let package = made.package
        var project = made.project
        project.cursor.scale = 2
        var noEvents = project
        noEvents.recording.events = nil
        let movies = package.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: false)
        let saved = try await Exporter.export(project, in: package, toFolder: movies, name: "cursor")
        let savedPlain = try await Exporter.export(noEvents, in: package, toFolder: movies, name: "plain")

        let movie = try await PreviewMovie(url: movieURL)
        try show(project.timeline, in: movie)
        let frame = try await frame(of: movie, at: .milliseconds(500))
        let renderer = try PreviewRenderer()
        let pointer = try await loadPointer(project, in: package, for: renderer)
        let picture = try #require(pointer.picture)
        let target = try renderer.compositor.makeTarget(width: saved.width, height: saved.height)
        try await Self.finish(
            try renderer.draw(
                frame.buffer, plan: pointer.plan(for: project), cursor: picture, at: frame.time, into: target))
        let preview = try await read(target, on: renderer.compositor.renderDevice)
        try await Self.finish(
            try renderer.draw(
                frame.buffer, plan: CompositionPlan(project: project), cursor: nil, at: frame.time, into: target))
        let plain = try await read(target, on: renderer.compositor.renderDevice)

        let shown = Self.cursorPixels(preview, plain, width: saved.width)
        let file = try await Self.savedFrame(of: saved.url, at: 0.5)
        let filePlain = try await Self.savedFrame(of: savedPlain.url, at: 0.5)
        let inFile = Self.cursorPixels(file, filePlain, width: saved.width)
        // The same arrow in the same place: as many pixels, give or take the edges that
        // compression softens, around the same middle.
        #expect(shown.count > 150, "the preview's cursor covers \(shown.count) pixels")
        #expect(abs(inFile.count - shown.count) * 5 <= shown.count, "\(inFile.count) saved, \(shown.count) shown")
        #expect(abs(inFile.x - shown.x) <= 1.5 && abs(inFile.y - shown.y) <= 1.5, "\(inFile) saved, \(shown) shown")
    }

    @Test func aPlanForAnEditComesFromThePointerReadOnce() async throws {
        let made = try projectWithPointer()
        let package = made.package
        var project = made.project
        let renderer = try PreviewRenderer()
        let pointer = try await loadPointer(project, in: package, for: renderer)
        let metrics = try #require(pointer.picture).metrics
        let events = Exporter.loadPointerEvents(of: project, in: package)
        func frame(_ plan: CompositionPlan) -> CursorFrame? {
            plan.cursorFrame(atOutput: .milliseconds(500), width: 256, height: 256, metrics: metrics)
        }
        // The same cursor as a plan made from the events, which is what Save MP4 makes.
        let first = try #require(frame(pointer.plan(for: project)))
        #expect(first == frame(CompositionPlan(project: project, events: events)))
        // An edit of the cursor's size makes a plan with a cursor of that size, and of the
        // zoom one that follows the pointer, without the events being read again.
        project.cursor.scale = 2
        let larger = try #require(frame(pointer.plan(for: project)))
        #expect(larger.width == first.width * 2 && larger.height == first.height * 2)
        let range = TimeRange(start: .zero, end: .milliseconds(1_500))
        project.zoom = ZoomSettings(isEnabled: true, regions: [ZoomRegion(id: "zoom-1", range: range, scale: 2)])
        try FileManager.default.removeItem(at: package.appendingPathComponent("pointer.jsonl"))
        let zoomed = try #require(frame(pointer.plan(for: project)))
        #expect(zoomed == frame(CompositionPlan(project: project, events: events)))
    }

    @Test func aRecordingWithoutPointerEventsPreviewsWithoutACursor() async throws {
        let made = try projectWithPointer()
        let package = made.package
        var project = made.project
        let renderer = try PreviewRenderer()
        let metrics = try await CursorBitmap.systemArrow().metrics
        func hasCursor(_ project: Project) async throws -> Bool {
            let pointer = try await loadPointer(project, in: package, for: renderer)
            let frame = pointer.plan(for: project).cursorFrame(
                atOutput: .milliseconds(500), width: 256, height: 256, metrics: metrics)
            #expect((frame != nil) == (pointer.picture != nil))
            return frame != nil
        }
        #expect(try await hasCursor(project))
        // An events file that cannot be read, one outside the package, and none named.
        try Data("not an events file".utf8).write(to: package.appendingPathComponent("pointer.jsonl"))
        #expect(try await !hasCursor(project))
        project.recording.events = "../outside.jsonl"
        #expect(try await !hasCursor(project))
        project.recording.events = nil
        #expect(try await !hasCursor(project))
    }

    /// The saved video's frame shown at `seconds`, as tightly packed BGRA, top row first.
    static func savedFrame(of url: URL, at seconds: Double) async throws -> [UInt8] {
        let asset = AVURLAsset(url: url)
        // Handed to the decoding task and not used here again.
        nonisolated(unsafe) let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return try await Task.detached { () throws -> [UInt8] in
            let frames = try MovieFrames.read(track, of: asset) { picture, time -> [UInt8]? in
                guard abs(time - seconds) < 0.001 else { return nil }
                CVPixelBufferLockBaseAddress(picture, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
                let width = CVPixelBufferGetWidth(picture)
                let height = CVPixelBufferGetHeight(picture)
                let row = CVPixelBufferGetBytesPerRow(picture)
                guard let base = CVPixelBufferGetBaseAddress(picture)?.assumingMemoryBound(to: UInt8.self) else {
                    return nil
                }
                return (0..<height).flatMap { y in UnsafeBufferPointer(start: base + y * row, count: width * 4) }
            }
            if let frame = frames.compactMap({ $0 }).first { return frame }
            throw CocoaError(.fileReadCorruptFile)
        }.value
    }

    /// Waits for the GPU without blocking the main actor, which the other tests on it
    /// (and AVFoundation's callbacks) need. Fails after 5 s.
    static func finish(_ commands: any MTLCommandBuffer) async throws {
        for _ in 0..<5_000 {
            switch commands.status {
            case .completed: return
            case .error: throw commands.error ?? CocoaError(.featureUnsupported)
            default: try await Task.sleep(for: .milliseconds(1))
            }
        }
        Issue.record("the GPU did not finish in 5 s")
        throw CancellationError()
    }

    func read(_ texture: any MTLTexture, on renderDevice: RenderDevice) async throws -> [UInt8] {
        let row = texture.width * 4
        let buffer = try #require(
            renderDevice.device.makeBuffer(length: row * texture.height, options: .storageModeShared))
        let commands = try #require(renderDevice.queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
            destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * texture.height)
        blit.endEncoding()
        commands.commit()
        try await Self.finish(commands)
        let bytes = buffer.contents().bindMemory(to: UInt8.self, capacity: row * texture.height)
        return Array(UnsafeBufferPointer(start: bytes, count: row * texture.height))
    }
}

import AVFoundation
import ClipCutCore
import ClipCutTestSupport
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.movieTurn) struct RecorderTests {
    /// Waits for the encoder, so every frame of a source that does not wait is written.
    let patient = Recorder.Settings(dropsFramesWhenBusy: false)
    let videoPath = "media/screen.mov"

    func source(
        frames: Int? = 45, pacing: SyntheticCaptureSource.Pacing = .immediate,
        failure: SyntheticCaptureSource.Failure? = nil
    ) throws -> SyntheticCaptureSource {
        try SyntheticCaptureSource(
            .init(width: 320, height: 180, framesPerSecond: 30, frameCount: frames, pacing: pacing, failure: failure))
    }

    func frameTime(_ index: Int) -> MediaTime { MediaTime(nanoseconds: Int64(index) * 1_000_000_000 / 30) }

    /// Runs `body` with an empty folder that is removed afterwards.
    func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    struct DecodedFrame: Sendable {
        var seconds: Double
        /// The number drawn in the frame's band.
        var number: Int?
    }

    /// Decodes every frame of a movie, in the order a player shows them.
    ///
    /// Decoding blocks, so it runs on a thread of its own, away from the threads the tests share.
    func decode(_ movie: URL) async throws -> [DecodedFrame] {
        let asset = AVURLAsset(url: movie)
        // A track is not Sendable. This one is handed to the decoding thread and not used here again.
        nonisolated(unsafe) let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                done.resume(with: Result { try Self.readFrames(of: track, in: asset) })
            }
        }
    }

    static func readFrames(of track: AVAssetTrack, in asset: AVURLAsset) throws -> [DecodedFrame] {
        try MovieFrames.read(track, of: asset) { picture, seconds in
            DecodedFrame(seconds: seconds, number: SyntheticPattern.frameNumber(in: picture))
        }
    }

    @Test func writesAMovieAndAProjectIntoANewPackage() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            let outcome = try await Recorder.record(try source(), to: package, settings: patient)

            #expect(outcome.writtenFrames == 45)
            #expect(outcome.droppedFrames == 0)
            #expect(outcome.captureError == nil)
            let project = try ProjectFile.load(package: package)
            #expect(project == outcome.project)
            #expect(project.recording == Recording(video: videoPath, pixelWidth: 320, pixelHeight: 180))
            // The last frame lasts one frame interval.
            let end = frameTime(44) + (frameTime(44) - frameTime(43))
            #expect(project.timeline.sourceDuration == end)
            // Only the user who made the recording can open the package or the files in it.
            for (path, expected) in [("", 0o700), ("media", 0o700), (videoPath, 0o600), ("project.json", 0o600)] {
                let item = package.appendingPathComponent(path).path
                let mode = try FileManager.default.attributesOfItem(atPath: item)[.posixPermissions] as? Int
                #expect(mode == expected, "\(path)")
            }

            let asset = AVURLAsset(url: package.appendingPathComponent(videoPath))
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let format = try #require(try await track.load(.formatDescriptions).first)
            #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)
            #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 180))
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - end.seconds) < 0.001)
        }
    }

    @Test func everyFrameReadsBackInOrderAtItsTime() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient)
            let frames = try await decode(package.appendingPathComponent(videoPath))
            #expect(frames.count == 45)
            #expect(frames.compactMap(\.number) == Array(0..<45))
            for (index, frame) in frames.enumerated() {
                #expect(abs(frame.seconds - frameTime(index).seconds) < 0.0001, "frame \(index)")
            }
        }
    }

    /// A movie this small that doesn't name its colours is read with the wrong matrix.
    @Test func aSmallMovieNamesItsColorsAndShowsThemAsDrawn() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            _ = try await Recorder.record(try source(frames: 5), to: package, settings: patient)
            let asset = AVURLAsset(url: package.appendingPathComponent(videoPath))
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let format = try #require(try await track.load(.formatDescriptions).first)
            #expect(Self.colorNames(of: format) == RecordedColors.movieSettings)

            // As the timeline reads it, with the curve and the primaries the movie names.
            let image = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            var pixels = [UInt8](repeating: 0, count: 320 * 180 * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try #require(
                    CGContext(
                        data: bytes.baseAddress, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 320 * 4,
                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 180))
            }
            var (worst, sum, count) = (0, 0, 0)
            // Below the band with the frame's number, and away from the edges.
            for y in stride(from: 30, to: 176, by: 5) {
                for x in stride(from: 4, to: 316, by: 5) {
                    let drawn = SyntheticPattern.backgroundColor(x: x, y: y, width: 320, height: 180)
                    for channel in 0..<3 {
                        let off = abs(Int(pixels[(y * 320 + x) * 4 + channel]) - Int(drawn[2 - channel]))
                        worst = max(worst, off)
                        sum += off
                        count += 1
                    }
                }
            }
            print("QA colors: \(Double(sum) / Double(count)) levels off on average, \(worst) at worst")
            // Without the names it is 13.5 off on average and 66 at worst. With them it is at
            // most 1, and at worst 3 on an Intel Mac and 11 on Apple silicon, whose encoder
            // keeps less of a picture this small.
            #expect(worst <= 20)
            #expect(sum <= 3 * count)
        }
    }

    /// The primaries, the curve and the matrix a movie names, by the writer's keys.
    static func colorNames(of format: CMFormatDescription) -> [String: String] {
        let names = [
            AVVideoColorPrimariesKey: kCMFormatDescriptionExtension_ColorPrimaries,
            AVVideoTransferFunctionKey: kCMFormatDescriptionExtension_TransferFunction,
            AVVideoYCbCrMatrixKey: kCMFormatDescriptionExtension_YCbCrMatrix,
        ]
        return names.compactMapValues {
            CMFormatDescriptionGetExtension(format, extensionKey: $0) as? String
        }
    }

    @Test func aMovieStillBeingWrittenPlaysUpToItsLastFragment() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("live.clipcut")
            let source = try source(frames: nil, pacing: .realTime)
            var settings = Recorder.Settings()
            settings.fragmentInterval = .milliseconds(250)
            let recording = Task { [settings] in try await Recorder.record(source, to: package, settings: settings) }

            // A copy of the file as it is on disk now is what a killed process would leave.
            let copy = folder.appendingPathComponent("interrupted.mov")
            var playable = 0.0
            var attempts = 0
            while playable < 0.5, attempts < 80 {
                attempts += 1
                try await Task.sleep(for: .milliseconds(250))
                try? FileManager.default.removeItem(at: copy)
                guard
                    (try? FileManager.default.copyItem(at: package.appendingPathComponent(videoPath), to: copy)) != nil
                else { continue }
                playable = (try? await AVURLAsset(url: copy).load(.duration).seconds) ?? 0
            }
            await source.stop()
            let outcome = try await recording.value

            #expect(playable >= 0.5)
            let numbers = try await decode(copy).map(\.number)
            #expect(numbers.count >= 2)
            #expect(numbers.first == 0)
            // A live recording may drop frames, so the numbers rise but need not be consecutive.
            #expect(zip(numbers, numbers.dropFirst()).allSatisfy { ($0 ?? .max) < ($1 ?? .min) })
            #expect(outcome.project.timeline.sourceDuration.seconds >= playable)
        }
    }

    @Test func refusesADestinationThatIsAlreadyThere() async throws {
        try await withFolder { folder in
            let file = folder.appendingPathComponent("taken.clipcut")
            try Data("keep".utf8).write(to: file)
            let link = folder.appendingPathComponent("link.clipcut")
            let elsewhere = folder.appendingPathComponent("elsewhere")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
            let source = try source()

            for package in [file, link] {
                await #expect(throws: RecordingError.destinationExists) {
                    try await Recorder.record(source, to: package)
                }
            }
            #expect(try Data(contentsOf: file) == Data("keep".utf8))
            #expect(!FileManager.default.fileExists(atPath: elsewhere.path))
            await #expect(throws: RecordingError.self) {
                try await Recorder.record(source, to: folder.appendingPathComponent("demo.mov"))
            }
            // None of the refusals started the source.
            _ = try await source.start()
        }
    }

    @Test func keepsWhatWasRecordedWhenCaptureFails() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            let failure = SyntheticCaptureSource.Failure(afterFrames: 20, error: .interrupted("test"))
            let outcome = try await Recorder.record(try source(failure: failure), to: package, settings: patient)

            #expect(outcome.captureError == .interrupted("test"))
            #expect(outcome.writtenFrames == 20)
            #expect(try ProjectFile.load(package: package) == outcome.project)
            #expect(outcome.project.timeline.sourceDuration == frameTime(19) + (frameTime(19) - frameTime(18)))
            #expect(try await decode(package.appendingPathComponent(videoPath)).count == 20)
        }
    }

    @Test func aRecordingWithoutFramesLeavesNothingBehind() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            let failure = SyntheticCaptureSource.Failure(afterFrames: 0, error: .interrupted("test"))
            await #expect(throws: RecordingError.capture(.interrupted("test"))) {
                try await Recorder.record(try source(failure: failure), to: package)
            }
            #expect(!FileManager.default.fileExists(atPath: package.path))

            // A source that is already recording is refused and left running.
            let running = try source()
            var first = try await running.start().makeAsyncIterator()
            await #expect(throws: RecordingError.capture(.alreadyRunning)) {
                try await Recorder.record(running, to: package)
            }
            #expect(!FileManager.default.fileExists(atPath: package.path))
            #expect(try await first.next() != nil)
        }
    }

    @Test func endsAtTheLongestRecordingAProjectAllows() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("demo.clipcut")
            let source = try source(frames: 90)
            var settings = patient
            settings.maxDuration = .milliseconds(500)
            let outcome = try await Recorder.record(source, to: package, settings: settings)

            // Frame 15 is at 0.5 s, the first time that is not inside the limit.
            #expect(outcome.writtenFrames == 15)
            #expect(outcome.project.timeline.sourceDuration <= .milliseconds(500))
            #expect(try ProjectFile.load(package: package) == outcome.project)
            // The source was stopped, so it can start again.
            _ = try await source.start()
        }
    }

    @Test func leavesOutFramesThatBreakTheSourceRules() async throws {
        try await withFolder { folder in
            var frames: [CaptureFrame] = []
            for try await sample in try await source(frames: 6).start() {
                if case .frame(let frame) = sample { frames.append(frame) }
            }
            let larger = try SyntheticCaptureSource(.init(width: 640, height: 360, framesPerSecond: 30, frameCount: 1))
            for try await sample in try await larger.start() {
                if case .frame(let frame) = sample { frames.insert(frame, at: 4) }
            }
            // Frame 2 repeats a time, frame 3 goes back in time, and the next is another size.
            frames[2].time = frames[1].time
            frames[3].time = MediaTime(nanoseconds: frames[1].time.nanoseconds / 2)
            frames[4].time = frameTime(4)
            frames[5].time = frameTime(5)
            frames[6].time = frameTime(12)

            let package = folder.appendingPathComponent("demo.clipcut")
            let outcome = try await Recorder.record(ScriptedSource(frames: frames), to: package, settings: patient)
            #expect(outcome.writtenFrames == 4)
            #expect(outcome.droppedFrames == 3)
            let decoded = try await decode(package.appendingPathComponent(videoPath))
            #expect(decoded.compactMap(\.number) == [0, 1, 4, 5])
            // The gaps the missing frames left do not make the last frame last longer.
            #expect(outcome.project.timeline.sourceDuration == frameTime(12) + frameTime(1))
        }
    }

    /// A stop can land microseconds after the newest frame, and the channel can put a frame
    /// 1 ns after a repeat. Frames that close would share a tick of the movie's clock.
    @Test func framesTooCloseTogetherAreLeftOut() async throws {
        try await withFolder { folder in
            var frames: [CaptureFrame] = []
            for try await sample in try await source(frames: 6).start() {
                if case .frame(let frame) = sample { frames.append(frame) }
            }
            frames[2].time = frames[1].time + MediaTime(nanoseconds: 1)
            frames[3].time = frameTime(3)
            frames[4].time = frameTime(4)
            frames[5].time = frameTime(4) + MediaTime(nanoseconds: 2000)

            let package = folder.appendingPathComponent("close.clipcut")
            let outcome = try await Recorder.record(ScriptedSource(frames: frames), to: package, settings: patient)
            #expect(outcome.writtenFrames == 4)
            #expect(outcome.droppedFrames == 2)
            let decoded = try await decode(package.appendingPathComponent(videoPath))
            #expect(decoded.compactMap(\.number) == [0, 1, 3, 4])
            #expect(outcome.project.timeline.sourceDuration == frameTime(4) + frameTime(1))
        }
    }

    @Test func aWriterThatStopsAnsweringAtTheFirstFrameEndsTheRecordingAndLeavesNoMovie() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            // A call into the encoder that does not return, as one to an encoder that has
            // stopped answering does not.
            let stuck = DispatchSemaphore(value: 0)
            var limited = patient
            limited.encoderLimit = .milliseconds(300)
            limited.whenMovieOpens = { opened in if !opened { stuck.wait() } }
            let settings = limited
            let source = try source()

            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering")) {
                try await Recorder.record(source, to: package, settings: settings)
            }
            // The folders stay, so the path cannot be given to another recording while the
            // writer may still open its movie there.
            #expect(try FileManager.default.subpathsOfDirectory(atPath: package.path) == ["media"])
            await #expect(throws: RecordingError.destinationExists) {
                try await Recorder.record(ScriptedSource(frames: []), to: package)
            }
            // The source was stopped, so it can start again.
            _ = try await source.start()
            await source.stop()
            stuck.signal()
        }
    }

    @Test func aWriterThatStopsAnsweringAtTheEndKeepsTheMovieWithoutAProject() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            var limited = patient
            limited.finishLimit = .milliseconds(300)
            limited.whenMovieFinishes = { stuck.wait() }
            let settings = limited
            let source = try source()
            let clock = ContinuousClock()
            let started = clock.now

            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering", movieKept: true)) {
                try await Recorder.record(source, to: package, settings: settings)
            }
            #expect(clock.now - started < .seconds(30))
            #expect(FileManager.default.fileExists(atPath: package.appendingPathComponent(videoPath).path))
            #expect(!FileManager.default.fileExists(atPath: package.appendingPathComponent("project.json").path))
            stuck.signal()
        }
    }

    @Test func aLiveRecordingWhoseEncoderTakesNoFrameEnds() async throws {
        try await withFolder { folder in
            var frames: [CaptureFrame] = []
            for try await sample in try await source().start() {
                if case .frame(let frame) = sample { frames.append(frame) }
            }
            // The encoder is too busy for every frame from the sixth on: 40 frames, 40 s. The
            // limits are also the longest a call into the encoder may take, on a busy Mac too.
            for index in 5..<45 { frames[index].time = .milliseconds(Int64(index - 4) * 1000) }
            let end = frames[44].time
            let encoder = BusyEncoder()
            var scripted = ScriptedSource(frames: frames, hookBeforeFrame: 5)
            scripted.isReadyForHook = { encoder.hasTakenFirst }
            scripted.hook = { encoder.isBusy.store(true, ordering: .relaxed) }
            let source = scripted
            var below = Recorder.Settings()
            below.holdsEncoderBusy = { encoder.isHeld() }
            below.encoderLimit = .milliseconds(60_000)
            var above = below
            above.encoderLimit = .milliseconds(20_000)
            let reserve = ReservedSpace()
            above.makeReserve = { reserve }
            let settings = (below: below, above: above)

            // Less than the limit: the frames are left out and the recording goes on to its end,
            // which is still the end of its last frame.
            let outcome = try await Recorder.record(
                source, to: folder.appendingPathComponent("busy.clipcut"), settings: settings.below)
            #expect(outcome.droppedFrames >= 40)
            #expect(outcome.project.timeline.sourceDuration > end)
            let movie = AVURLAsset(url: folder.appendingPathComponent("busy.clipcut/\(videoPath)"))
            let length = try await movie.load(.duration).seconds
            #expect(abs(length - outcome.project.timeline.sourceDuration.seconds) < 0.001)

            // Longer than the limit: the recording ends, and does not look finished.
            encoder.reset()
            let package = folder.appendingPathComponent("stopped.clipcut")
            let other = try PackageFolder(creatingAt: folder.appendingPathComponent("other.clipcut"))
            other.endWriting()
            reserve.make(in: other)
            reserve.fill()
            #expect(reserve.held > 0)
            await #expect(throws: RecordingError.writeFailed("the encoder stopped taking frames", movieKept: true)) {
                try await Recorder.record(source, to: package, settings: settings.above)
            }
            #expect(reserve.held == 0)
            // Its movie was not ended, so the writer may still write to it.
            #expect(try #require(PackageFolder(opening: package)).isBeingWritten)
            #expect(!FileManager.default.fileExists(atPath: package.appendingPathComponent("project.json").path))
        }
    }

    /// A screen that stays still sends no frames. That time is not time the encoder took none.
    @Test func timeWithoutFramesDoesNotCountAgainstTheEncoder() async throws {
        try await withFolder { folder in
            var frames: [CaptureFrame] = []
            for try await sample in try await source(frames: 12).start() {
                if case .frame(let frame) = sample { frames.append(frame) }
            }
            // Three frames, a minute of nothing, then nine more. The encoder is too busy for
            // every frame after the first.
            for index in 3..<12 { frames[index].time = frames[index].time + .milliseconds(60_000) }
            let encoder = BusyEncoder()
            var scripted = ScriptedSource(frames: frames, hookBeforeFrame: 1)
            scripted.isReadyForHook = { encoder.hasTakenFirst }
            scripted.hook = { encoder.isBusy.store(true, ordering: .relaxed) }
            let source = scripted
            var limited = Recorder.Settings()
            limited.encoderLimit = .milliseconds(5000)
            limited.holdsEncoderBusy = { encoder.isHeld() }
            let settings = limited

            // The frames arrived over a third of a second, well under the limit, so the
            // recording goes on to its end.
            let outcome = try await Recorder.record(
                source, to: folder.appendingPathComponent("still.clipcut"), settings: settings)
            #expect(outcome.writtenFrames == 1)
            #expect(outcome.droppedFrames == 11)
        }
    }

    /// The numbered frames of `source(frames:)`, for a test that gives them times of its own.
    func numberedFrames(_ count: Int) async throws -> [CaptureFrame] {
        var frames: [CaptureFrame] = []
        for try await sample in try await source(frames: count).start() {
            if case .frame(let frame) = sample { frames.append(frame) }
        }
        return frames
    }

    @Test func theFirstFrameWaitsForABusyEncoder() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("first.clipcut")
            // Too busy the first 20 times it is asked.
            let asked = Atomic(0)
            var live = Recorder.Settings()
            live.holdsEncoderBusy = { asked.add(1, ordering: .relaxed).newValue <= 20 }
            let settings = live
            let source = ScriptedSource(frames: Array(try await numberedFrames(1)))
            let outcome = try await Recorder.record(source, to: package, settings: settings)
            #expect(outcome.writtenFrames == 1)
            #expect(outcome.droppedFrames == 0)
            #expect(try await decode(package.appendingPathComponent(videoPath)).map(\.number) == [0])
        }
    }

    @Test func framesThatComeWhileTheFirstWaitsDoNotTakeItsPlace() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("first.clipcut")
            let asked = Atomic(0)
            var live = Recorder.Settings()
            live.lastFrameLimit = .seconds(30)
            live.holdsEncoderBusy = { asked.add(1, ordering: .relaxed).newValue <= 5 }
            let settings = live
            let source = ScriptedSource(frames: try await numberedFrames(30))
            let outcome = try await Recorder.record(source, to: package, settings: settings)
            let decoded = try await decode(package.appendingPathComponent(videoPath))
            #expect(decoded.count == outcome.writtenFrames)
            #expect(outcome.writtenFrames + outcome.droppedFrames == 30)
            #expect(outcome.droppedFrames >= 4)
            #expect(decoded.first?.number == 0)
            #expect(decoded.first?.seconds == 0)
            #expect(decoded.last?.number == 29)
        }
    }

    /// The first frame is taken as a pointer event comes, after the last frame has come.
    @Test func aLastFrameThatCameWhileTheFirstWaitedIsWritten() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("first.clipcut")
            let asked = Atomic(0)
            let hasTakenFirst = Atomic(false)
            var live = Recorder.Settings()
            live.lastFrameLimit = .seconds(30)
            live.holdsEncoderBusy = {
                guard asked.add(1, ordering: .relaxed).newValue > 3 else { return true }
                hasTakenFirst.store(true, ordering: .relaxed)
                return false
            }
            let settings = live
            var scripted = ScriptedSource(frames: try await numberedFrames(3), hookBeforeFrame: 2)
            scripted.isReadyForHook = { hasTakenFirst.load(ordering: .relaxed) }
            scripted.hook = { () throws(CaptureError) in throw .fellBehind }
            let outcome = try await Recorder.record(scripted, to: package, settings: settings)
            #expect(outcome.captureError == .fellBehind)
            #expect(outcome.droppedFrames == 0)
            #expect(try await decode(package.appendingPathComponent(videoPath)).map(\.number) == [0, 1])
        }
    }

    @Test func pointerEventsAreKeptWhileTheFirstFrameWaits() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("first.clipcut")
            let isBusy = Atomic(true)
            var live = Recorder.Settings()
            live.holdsEncoderBusy = { isBusy.load(ordering: .relaxed) }
            live.encoderLimit = .milliseconds(120_000)
            let settings = live
            let source = try SyntheticCaptureSource(
                .init(
                    width: 320, height: 180, framesPerSecond: 30,
                    pointerEvents: [InputEvent(time: .milliseconds(50), kind: .press(.left, x: 10, y: 10))],
                    pacing: .realTime))
            let recording = Task { try await Recorder.record(source, to: package, settings: settings) }
            // The file is made when the event is read.
            let started = ContinuousClock.now
            let events = package.appendingPathComponent("events.jsonl").path
            while !FileManager.default.fileExists(atPath: events), ContinuousClock.now - started < .seconds(60) {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(FileManager.default.fileExists(atPath: events))
            isBusy.store(false, ordering: .relaxed)
            await source.stop()
            let outcome = try await recording.value
            #expect(outcome.pointerEvents == 1)
        }
    }

    @Test func anEncoderThatNeverTakesTheFirstFrameEndsTheRecordingAndLeavesNothing() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("never.clipcut")
            var live = Recorder.Settings()
            live.holdsEncoderBusy = { true }
            // Also the longest that starting the encoder may take, on a busy Mac too.
            live.encoderLimit = .milliseconds(10_000)
            let settings = live
            await #expect(throws: RecordingError.writeFailed("the encoder stopped taking frames")) {
                try await Recorder.record(try source(), to: package, settings: settings)
            }
            #expect(!FileManager.default.fileExists(atPath: package.path))
        }
    }

    /// Without its first frame there is no recording, so it may take longer than the last one.
    @Test func aRecordingThatIsStoppedStillWaitsForItsFirstFrame() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stopped.clipcut")
            let isBusy = Atomic(true)
            let asked = Atomic(false)
            var live = Recorder.Settings()
            live.holdsEncoderBusy = {
                asked.store(true, ordering: .relaxed)
                return isBusy.load(ordering: .relaxed)
            }
            live.encoderLimit = .milliseconds(120_000)
            let settings = live
            let source = try source(frames: nil, pacing: .realTime)
            let recording = Task { try await Recorder.record(source, to: package, settings: settings) }
            while !asked.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(5)) }
            await source.stop()
            try await Task.sleep(for: Recorder.lastFrameLimit + .seconds(1))
            isBusy.store(false, ordering: .relaxed)
            _ = try await recording.value
            #expect(try await decode(package.appendingPathComponent(videoPath)).first?.number == 0)
        }
    }

    /// A screen that stopped changing is delivered once more as the source is stopped.
    @Test func theLastFrameIsWrittenOnceABusyEncoderIsReady() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("last.clipcut")
            var frames = try await numberedFrames(3)
            frames[2].time = .milliseconds(3000)
            // Too busy the first 20 times it is asked to take the last frame.
            let timesBusy = Atomic(0)
            let encoder = BusyEncoder()
            var scripted = ScriptedSource(frames: frames, hookBeforeFrame: 2)
            scripted.isReadyForHook = { encoder.hasTakenFirst }
            scripted.hook = { timesBusy.store(20, ordering: .relaxed) }
            let source = scripted
            var live = Recorder.Settings()
            live.lastFrameLimit = .seconds(30)
            live.holdsEncoderBusy = {
                encoder.isHeld()
                    || timesBusy.load(ordering: .relaxed) > 0
                        && timesBusy.subtract(1, ordering: .relaxed).oldValue > 0
            }
            let settings = live
            let outcome = try await Recorder.record(source, to: package, settings: settings)
            let decoded = try await decode(package.appendingPathComponent(videoPath))
            // The encoder may not have been ready for the second.
            #expect(decoded.count == outcome.writtenFrames)
            #expect(outcome.writtenFrames + outcome.droppedFrames == 3)
            #expect(decoded.first?.number == 0)
            #expect(decoded.last?.number == 2)
            #expect(decoded.last.map { ($0.seconds * 30).rounded() } == 90)
            #expect(outcome.project.timeline.sourceDuration > .milliseconds(3000))
            #expect(outcome.project.timeline.sourceDuration <= .milliseconds(3000) + Recorder.longestLastFrame)
        }
    }

    /// A still screen can have two frames: its first, and the same picture again at the stop.
    @Test func aLongGapBeforeTheLastFrameDoesNotMakeItLast() async throws {
        try await withFolder { folder in
            var frames = try await numberedFrames(2)
            frames[1].time = .milliseconds(10_000)
            let outcome = try await Recorder.record(
                ScriptedSource(frames: frames), to: folder.appendingPathComponent("still.clipcut"), settings: patient)
            #expect(outcome.project.timeline.sourceDuration == .milliseconds(10_000) + Recorder.longestLastFrame)
        }
    }

    @Test(arguments: [1, 1.5, 2]) func theProjectHasThePixelsInAPointOfTheSource(_ value: Double) async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("scale.clipcut")
            let source = try SyntheticCaptureSource(
                .init(width: 320, height: 180, framesPerSecond: 30, frameCount: 3, pixelsPerPoint: value))
            _ = try await Recorder.record(source, to: package, settings: patient)
            #expect(try ProjectFile.load(package: package).recording.pixelsPerPoint == value)
        }
    }

    /// A display's resolution can change while it is recorded. The frames keep the size, and
    /// so the scale, they started with.
    @Test func aScaleThatChangesWhileRecordingIsTheOneItStartedWith() async throws {
        try await withFolder { folder in
            var frames = try await numberedFrames(3)
            for (index, value) in [2.0, 1, 3].enumerated() { frames[index].pixelsPerPoint = value }
            let outcome = try await Recorder.record(
                ScriptedSource(frames: frames), to: folder.appendingPathComponent("changed.clipcut"),
                settings: patient)
            #expect(outcome.project.recording.pixelsPerPoint == 2)
        }
    }

    /// Something odd from the system must not cost the recording.
    @Test(arguments: [0, 9, Double.nan]) func aScaleNoDisplayHasIsLeftOutAndTheRecordingIsSaved(
        _ value: Double
    ) async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("odd.clipcut")
            var frames = try await numberedFrames(3)
            for index in frames.indices { frames[index].pixelsPerPoint = value }
            let outcome = try await Recorder.record(ScriptedSource(frames: frames), to: package, settings: patient)
            #expect(outcome.writtenFrames == 3)
            #expect(try ProjectFile.load(package: package).recording.pixelsPerPoint == nil)
        }
    }

    @Test func aFirstFrameThatComesLateIsThePictureFromTheStart() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("late.clipcut")
            var frames = try await numberedFrames(3)
            for index in frames.indices { frames[index].time = frameTime(index + 9) }
            let outcome = try await Recorder.record(ScriptedSource(frames: frames), to: package, settings: patient)
            let movie = package.appendingPathComponent(videoPath)
            let decoded = try await decode(movie)
            #expect(decoded.map(\.number) == [0, 1, 2])
            #expect(decoded.map { ($0.seconds * 30).rounded() } == [0, 10, 11])
            // An empty stretch would be a segment of the track with nothing behind it.
            let track = try #require(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.segments).allSatisfy { !$0.isEmpty })
            #expect(outcome.project.timeline.sourceDuration == frameTime(11) + (frameTime(11) - frameTime(10)))
        }
    }

    @Test func theLastFrameLastsAtLeastAsLongAsOneOfTheFastestRate() async throws {
        try await withFolder { folder in
            var frames = try await numberedFrames(3)
            frames[2].time = frames[1].time + .milliseconds(1)
            let end = frames[2].time + Recorder.shortestLastFrame
            let whole = folder.appendingPathComponent("close.clipcut")
            let outcome = try await Recorder.record(ScriptedSource(frames: frames), to: whole, settings: patient)
            #expect(outcome.writtenFrames == 3)
            #expect(outcome.project.timeline.sourceDuration == end)
            #expect(try await decode(whole.appendingPathComponent(videoPath)).map(\.number) == [0, 1, 2])

            // A frame with less room than that before the longest recording ends is not in it.
            var short = patient
            short.maxDuration = end + MediaTime(nanoseconds: -1)
            let settings = short
            let limited = try await Recorder.record(
                ScriptedSource(frames: frames), to: folder.appendingPathComponent("full.clipcut"), settings: settings)
            #expect(limited.writtenFrames == 2)

            // Nor is one with a time that nothing can be added to.
            frames[2].time = MediaTime(nanoseconds: .max)
            let endless = try await Recorder.record(
                ScriptedSource(frames: frames), to: folder.appendingPathComponent("endless.clipcut"), settings: patient)
            #expect(endless.writtenFrames == 2)
        }
    }
}

/// An encoder that takes the first frame, and is too busy for the others while `isBusy`.
final class BusyEncoder: Sendable {
    let isBusy = Atomic(false)
    private let tookFirst = Atomic(false)

    var hasTakenFirst: Bool { tookFirst.load(ordering: .relaxed) }

    /// For `Recorder.Settings.holdsEncoderBusy`, which is asked only once the encoder is ready.
    func isHeld() -> Bool {
        tookFirst.exchange(true, ordering: .relaxed) && isBusy.load(ordering: .relaxed)
    }

    /// For another recording.
    func reset() {
        tookFirst.store(false, ordering: .relaxed)
        isBusy.store(false, ordering: .relaxed)
    }
}

/// Delivers frames exactly as given, so a test can break the rules a real source keeps.
/// Runs `hook` in `start()`, or just before the frame at `hookBeforeFrame` if that is set.
struct ScriptedSource: CaptureSource {
    var frames: [CaptureFrame]
    var hookBeforeFrame: Int?
    /// Pointer moves come before that frame until this is true.
    var isReadyForHook: @Sendable () -> Bool = { true }
    var hook: @Sendable () throws(CaptureError) -> Void

    /// `isReadyForHook` is not here, so that a trailing closure is the hook.
    init(
        frames: [CaptureFrame], hookBeforeFrame: Int? = nil,
        hook: @escaping @Sendable () throws(CaptureError) -> Void = {}
    ) {
        self.frames = frames
        self.hookBeforeFrame = hookBeforeFrame
        self.hook = hook
    }

    func start() async throws(CaptureError) -> Samples {
        if hookBeforeFrame == nil { try hook() }
        return Samples(source: self)
    }
    func stop() async {}

    struct Samples: AsyncSequence, AsyncIteratorProtocol, Sendable {
        typealias Element = CaptureSample
        typealias Failure = CaptureError
        var source: ScriptedSource
        var index = 0

        func makeAsyncIterator() -> Samples { self }

        mutating func next() async throws(CaptureError) -> CaptureSample? {
            guard index < source.frames.count else { return nil }
            if index == source.hookBeforeFrame {
                if index > 0, !source.isReadyForHook() {
                    try? await Task.sleep(for: .milliseconds(2))
                    return .input(InputEvent(time: source.frames[index - 1].time, kind: .move(x: 1, y: 1)))
                }
                try source.hook()
            }
            index += 1
            return .frame(source.frames[index - 1])
        }
    }
}

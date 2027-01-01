import AVFoundation
import ClipCutCapture
import ClipCutCore
import ClipCutTestSupport
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutExport

@Suite(.movieTurn) struct ExporterTests {
    /// The recording with nothing around it, so an exported frame is a recorded frame.
    let bare = Style(padding: 0, cornerRadius: 0, shadow: 0)

    struct ExportedFrame: Sendable {
        var seconds: Double
        /// The number drawn in the frame's band, if it can be read.
        var number: Int?
        /// BGRA, tightly packed, top row first.
        var pixels: [UInt8]
        var width: Int

        func pixel(x: Int, y: Int) -> [UInt8] { Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }
    }

    struct Exported: Sendable {
        var codec: CMVideoCodecType
        var width: Int
        var height: Int
        var seconds: Double
        var trackCount: Int
        var frames: [ExportedFrame]
    }

    /// Reads a movie back: what it says about itself, and every frame in the order shown.
    func open(_ movie: URL) async throws -> Exported {
        let asset = AVURLAsset(url: movie)
        let tracks = try await asset.load(.tracks)
        // A track is not Sendable. This one is handed to the decoding thread and not used here again.
        nonisolated(unsafe) let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, formats) = try await track.load(.naturalSize, .formatDescriptions)
        let duration = try await asset.load(.duration)
        let frames = try await onItsOwnThread { () throws -> [ExportedFrame] in
            let frames = try MovieFrames.read(track, of: asset) { picture, seconds in
                ExportedFrame(
                    seconds: seconds, number: SyntheticPattern.frameNumber(in: picture),
                    pixels: SyntheticPattern.pixels(of: picture) ?? [], width: CVPixelBufferGetWidth(picture))
            }
            // In the order a player shows them, whatever order the file stores them in.
            return frames.sorted { $0.seconds < $1.seconds }
        }
        return Exported(
            codec: try #require(formats.first).mediaSubType.rawValue, width: Int(size.width), height: Int(size.height),
            seconds: duration.seconds, trackCount: tracks.count, frames: frames)
    }

    func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// A folder to export into, next to the recording.
    func destination(in folder: URL) throws -> URL {
        let movies = folder.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: false)
        return movies
    }

    @Test func exportsEveryFrameAsH264InAnMP4() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "demo")

            #expect(result.fileName == "demo.mp4")
            #expect(result.url.lastPathComponent == "demo.mp4")
            #expect(result.width == 320 && result.height == 180)
            #expect(result.framesPerSecond == 30)
            #expect(result.frameCount == 45)
            #expect(result.duration == recording.project.timeline.outputDuration)
            #expect(try names(in: movies) == ["demo.mp4"])
            let size = try FileManager.default.attributesOfItem(atPath: result.url.path)[.size] as? Int
            #expect(result.bytes == size)
            #expect(result.bytes > 1000)

            let exported = try await open(movies.appendingPathComponent("demo.mp4"))
            #expect(exported.codec == kCMVideoCodecType_H264)
            #expect(exported.width == 320 && exported.height == 180)
            // Video only.
            #expect(exported.trackCount == 1)
            #expect(abs(exported.seconds - 1.5) < 1.0 / 30)
            await expectNumbers(Array(0..<45), in: exported, at: result.url, from: recording)
            for (index, frame) in exported.frames.enumerated() {
                #expect(abs(frame.seconds - Double(index) / 30) < 0.001)
            }
        }
    }

    @Test func leavesOutTrimmedAndCutSpans() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            recording.project.style = bare
            // Frame n is shown from n/30 s. Frames 6 to 14 and 30 to 38 are kept.
            recording.project.timeline.trim = TimeRange(start: seconds(0.2), end: seconds(1.3))
            recording.project.timeline.cuts = [
                Timeline.Cut(id: "cut-1", range: TimeRange(start: seconds(0.5), end: seconds(1)))
            ]
            let movies = try destination(in: folder)

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "cut")

            #expect(result.frameCount == 18)
            #expect(result.duration == recording.project.timeline.outputDuration)
            let exported = try await open(result.url)
            await expectNumbers(Array(6..<15) + Array(30..<39), in: exported, at: result.url, from: recording)
            #expect(abs(exported.seconds - 0.6) < 1.0 / 30)
        }
    }

    @Test func scalesDownAndDrawsTheBackground() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30, width: 640, height: 360)
            recording.project.style.padding = 56 / Style.referenceSize
            let movies = try destination(in: folder)
            let half = ExportSettings(maxWidth: 320, maxHeight: 180)

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "small", settings: half)

            #expect(result.width == 320 && result.height == 180)
            let exported = try await open(result.url)
            #expect(exported.width == 320 && exported.height == 180)
            #expect(exported.frames.count == 6)
            let frame = try #require(exported.frames.last)
            // 56 px of #4A5233, the default background, around the recording on a 450 px frame,
            // which is 22 px here. Video compression moves a flat colour by a few levels.
            for (x, y) in [(4, 4), (315, 4), (4, 175), (315, 175), (160, 8)] {
                let pixel = frame.pixel(x: x, y: y)
                for (channel, expected) in zip(pixel, [0x33, 0x52, 0x4A]) {
                    #expect(abs(Int(channel) - expected) <= 8, "background at \(x), \(y) is \(pixel)")
                }
            }
            // The middle of the recording: half way along its red and green ramps, blue at 64.
            let middle = frame.pixel(x: 160, y: 96)
            #expect(abs(Int(middle[0]) - 64) <= 12, "\(middle)")
            #expect(abs(Int(middle[2]) - 127) <= 12, "\(middle)")
            #expect(Int(middle[1]) > 100, "\(middle)")
        }
    }

    /// Players that use the curve a movie names show these colours as they were drawn.
    @Test func theMovieNamesItsColorsAndShowsAGreyAsDrawn() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            recording.project.style.background = .solid(RGBAColor(red: 128, green: 128, blue: 128))
            recording.project.style.padding = 56 / Style.referenceSize
            let movies = try destination(in: folder)

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "grey")

            let asset = AVURLAsset(url: result.url)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let format = try #require(try await track.load(.formatDescriptions).first)
            func name(_ key: CFString) -> String? {
                CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
            }
            #expect(name(kCMFormatDescriptionExtension_ColorPrimaries) == AVVideoColorPrimaries_ITU_R_709_2)
            #expect(name(kCMFormatDescriptionExtension_TransferFunction) == AVVideoTransferFunction_IEC_sRGB)
            #expect(name(kCMFormatDescriptionExtension_YCbCrMatrix) == AVVideoYCbCrMatrix_ITU_R_709_2)

            // A still picture has the curve the movie names, and drawing it here uses it.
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
            // In the background, away from the recording and its shadow. Marked with the curve
            // of Rec. 709 it would be 139.
            for (x, y) in [(4, 4), (315, 4)] {
                let pixel = Array(pixels[(y * 320 + x) * 4..<(y * 320 + x) * 4 + 3])
                #expect(pixel.allSatisfy { abs(Int($0) - 128) <= 5 }, "the background at \(x), \(y) is \(pixel)")
            }
        }
    }

    @Test func aZoomFollowsTheRecordedPointer() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 60, rate: 30)
            let movies = try destination(in: folder)
            recording.project.style = bare
            let range = TimeRange(start: .milliseconds(200), end: .milliseconds(1800))
            let zoom = ZoomRegion(id: "z", range: range, scale: 2)
            recording.project.zoom = ZoomSettings(isEnabled: true, regions: [zoom])
            // The pointer rests near the bottom right for the whole recording.
            let pointer = [InputEvent(time: .zero, kind: .move(x: 300, y: 160))]
            try InputEventLog.encode(pointer).write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            recording.project.recording.events = "pointer.jsonl"
            #expect(Exporter.loadPointerEvents(of: recording.project, in: recording.package) == pointer)

            /// How red the middle of the picture is at 1.5 s, when the zoom is fully in.
            /// Red rises to the right, so it says where the zoomed view sits.
            func redInTheMiddle(_ project: Project, name: String) async throws -> Int {
                let result = try await Exporter.export(project, in: recording.package, toFolder: movies, name: name)
                let exported = try await open(result.url)
                #expect(exported.frames.count == 60)
                return Int(try #require(exported.frames.dropFirst(45).first).pixel(x: 160, y: 96)[2])
            }

            // At twice the size the view is half the picture wide. It goes as far right as
            // it can without leaving the picture: its middle is three quarters of the way along.
            let following = try await redInTheMiddle(recording.project, name: "following")
            #expect(abs(following - 191) <= 14, "\(following)")

            // Without events the zoom stays on the middle, and the export still saves.
            var noEvents = recording.project
            noEvents.recording.events = nil
            let centred = try await redInTheMiddle(noEvents, name: "centred")
            #expect(abs(centred - 127) <= 14, "\(centred)")

            try Data("not an events file".utf8).write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            #expect(Exporter.loadPointerEvents(of: recording.project, in: recording.package).isEmpty)
            let damaged = try await redInTheMiddle(recording.project, name: "damaged")
            #expect(abs(damaged - 127) <= 14, "\(damaged)")
        }
    }

    @Test func theCursorIsDrawnWhereThePointerWas() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 60, rate: 30)
            let movies = try destination(in: folder)
            recording.project.style = bare
            // No zoom: the cursor does not depend on one. The pointer rests at (100, 80) and
            // leaves the recorded area at 1 s.
            let pointer = [
                InputEvent(time: .zero, kind: .move(x: 100, y: 80)),
                InputEvent(time: .milliseconds(1000), kind: .move(x: -1, y: 80)),
            ]
            try InputEventLog.encode(pointer).write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            recording.project.recording.events = "pointer.jsonl"
            var noEvents = recording.project
            noEvents.recording.events = nil

            let with = try await open(
                Exporter.export(recording.project, in: recording.package, toFolder: movies, name: "with").url)
            let without = try await open(
                Exporter.export(noEvents, in: recording.package, toFolder: movies, name: "without").url)
            #expect(with.frames.count == 60 && without.frames.count == 60)

            /// How far apart the two exports are at a pixel of a frame, over the three colours.
            func difference(frame: Int, x: Int, y: Int) -> Int {
                zip(with.frames[frame].pixel(x: x, y: y), without.frames[frame].pixel(x: x, y: y)).prefix(3)
                    .reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            }
            // The arrow's body is below and right of its tip: 3 and 10 pixels at two pixels
            // to a point. Up and left of the tip, and far from it, the picture is the recording.
            let cursorless = (0..<30).filter { difference(frame: $0, x: 103, y: 90) <= 90 }
            if !cursorless.isEmpty { printExportLog() }
            #expect(cursorless.isEmpty, "\(with.frames[15].pixel(x: 103, y: 90))")
            #expect(difference(frame: 15, x: 80, y: 60) < 30)
            #expect(difference(frame: 15, x: 250, y: 150) < 30)
            // After the pointer left there is no cursor.
            #expect(difference(frame: 45, x: 103, y: 90) < 30, "\(with.frames[45].pixel(x: 103, y: 90))")
        }
    }

    @Test func aRecordingFasterThan60IsExportedAt60() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 24, rate: 120)
            recording.project.style = bare
            let movies = try destination(in: folder)

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "fast")

            #expect(result.framesPerSecond == 60)
            #expect(result.frameCount == 12)
            let exported = try await open(result.url)
            await expectNumbers(
                stride(from: 0, to: 24, by: 2).map { $0 }, in: exported, at: result.url, from: recording)
        }
    }

    @Test func plansWithoutExporting() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 45, rate: 30)
            let plan = try await Exporter.plan(recording.project, in: recording.package)
            #expect(plan.width == 320 && plan.height == 180)
            #expect(plan.framesPerSecond == 30)
            #expect(plan.frameCount == 45)
            #expect(plan.estimatedFileSize > 0)
        }
    }

    @Test func reportsProgressUpToTheLastFrame() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 300, rate: 30)
            let movies = try destination(in: folder)
            let reports = Mutex<[ExportProgress]>([])

            _ = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "long"
            ) { progress in reports.withLock { $0.append(progress) } }

            let seen = reports.withLock { $0 }
            #expect(seen.first?.framesDone ?? 0 > 0)
            // The last says that the file is complete and moves into place.
            #expect(seen.last == ExportProgress(framesDone: 300, frameCount: 300, isMovingIntoPlace: true))
            let frames = seen.dropLast()
            #expect(frames.last == ExportProgress(framesDone: 300, frameCount: 300))
            #expect(frames.last?.fraction == 1)
            #expect(frames.allSatisfy { !$0.isMovingIntoPlace })
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.framesDone < $1.framesDone })
            // One report for each whole percent, not one for each frame.
            #expect(frames.count == 100)
        }
    }

    @Test func cancellingLeavesNoFile() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 300, rate: 30)
            let movies = try destination(in: folder)
            let (reports, report) = AsyncStream<Void>.makeStream()

            let export = Task {
                // An export that ends before its first report must not leave the test waiting.
                defer { report.finish() }
                return try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stopped"
                ) { _ in report.yield() }
            }
            // Cancelled once the first frames are written, while most are still to come.
            for await _ in reports { break }
            export.cancel()

            await #expect(throws: ExportError.cancelled) { try await export.value }
            #expect(try names(in: movies).isEmpty)
        }
    }

    /// Keeps the function the export gave the writer to call, for the test to call later.
    final class Unanswered: Sendable {
        private let done = Mutex<(@Sendable () -> Void)?>(nil)

        func keep(_ done: @escaping @Sendable () -> Void) { self.done.withLock { $0 = done } }
        func answer() { done.withLock { $0 }?() }
    }

    @Test func anExportStuckInAStepIsEndedAndLeavesNoFile() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            // A step that does not return, as a call to a decoder that has stopped answering does not.
            let stuck = DispatchSemaphore(value: 0)

            await #expect(throws: ExportError.stalled) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stuck",
                    limits: ExportPulse.Limits(quiet: .milliseconds(500)), progress: { _ in stuck.wait() })
            }
            #expect(try names(in: movies).isEmpty)

            // The step returns after all. The export it belongs to saves nothing.
            stuck.signal()
            try await Task.sleep(for: .milliseconds(300))
            #expect(try names(in: movies).isEmpty)
        }
    }

    @Test func aWriterThatNeverCompletesTheFileEndsTheExport() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let writer = Unanswered()

            await #expect(throws: ExportError.stalled) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stuck",
                    limits: ExportPulse.Limits(quiet: .milliseconds(500)), finish: { _, done in writer.keep(done) })
            }
            #expect(try names(in: movies).isEmpty)
            writer.answer()
        }
    }

    @Test func cancellingAnExportThatDoesNotStopEndsItSoon() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let writer = Unanswered()
            let (waits, wait) = AsyncStream<Void>.makeStream()

            let export = Task {
                defer { wait.finish() }
                return try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stopped",
                    limits: ExportPulse.Limits(quietOnceCancelled: .milliseconds(200)),
                    finish: { _, done in
                        writer.keep(done)
                        wait.yield()
                    })
            }
            // Cancelled once every frame is written and the export waits for a writer that
            // does not answer.
            for await _ in waits { break }
            export.cancel()

            await #expect(throws: ExportError.cancelled) { try await export.value }
            #expect(try names(in: movies).isEmpty)
            writer.answer()
        }
    }

    @Test func aFileCompletedAfterTheExportWasEndedIsNotKept() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let answered = Atomic(false)

            await #expect(throws: ExportError.stalled) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "late",
                    limits: ExportPulse.Limits(quiet: .milliseconds(500)),
                    finish: { writer, done in
                        // The writer completes the file, but says so long after the limit.
                        writer.finishWriting {
                            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                                done()
                                answered.store(true, ordering: .relaxed)
                            }
                        }
                    })
            }
            #expect(try names(in: movies).isEmpty)

            // The late answer comes, unless the export was ended before it got that far.
            let clock = ContinuousClock()
            let latest = clock.now + .seconds(5)
            while clock.now < latest {
                let hasAnswered = answered.load(ordering: .relaxed)
                if hasAnswered { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try await Task.sleep(for: .milliseconds(200))
            #expect(try names(in: movies).isEmpty)
        }
    }

    @Test func stoppingDoesNotWaitForAFolderToOpen() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let disk = OutputFileTests.SlowDisk()

            let export = Task {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stopped",
                    limits: ExportPulse.Limits(opening: .seconds(3600)),
                    open: { folder, name, _ throws(ExportError) in
                        disk.wait()
                        return try OutputFile(in: folder, name: name)
                    })
            }
            await disk.isAsked()
            export.cancel()
            await #expect(throws: ExportError.cancelled) { try await export.value }

            // The folder opens after all. Nothing is saved to it.
            disk.answer()
            try await Task.sleep(for: .milliseconds(300))
            #expect(try names(in: movies).isEmpty)
        }
    }

    @Test func anExportGivenUpDoesNotWaitForItsFileToGo() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let disk = OutputFileTests.SlowDisk()
            let stuck = DispatchSemaphore(value: 0)
            let (reports, report) = AsyncStream<Void>.makeStream()

            let export = Task {
                // An export that ends before its first report must not leave the test waiting.
                defer { report.finish() }
                return try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "stuck",
                    limits: ExportPulse.Limits(
                        quietOnceCancelled: .milliseconds(200), removing: .milliseconds(100)),
                    open: { folder, name, _ throws(ExportError) in
                        try OutputFile(in: folder, name: name) { folder, name in
                            disk.wait()
                            unlinkat(folder, name, 0)
                        }
                    },
                    progress: { _ in
                        report.yield()
                        stuck.wait()
                    })
            }
            // Stopped once a frame is written, so the file is there.
            for await _ in reports { break }
            export.cancel()
            await #expect(throws: ExportError.cancelled) { try await export.value }
            #expect(try names(in: movies).count == 1)

            // Once the disk answers the file goes, though nobody waits for that.
            disk.answer(times: 2)
            let clock = ContinuousClock()
            let latest = clock.now + .seconds(10)
            while clock.now < latest, try !names(in: movies).isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try names(in: movies).isEmpty)
            stuck.signal()
        }
    }

    @Test func aSaveRemovesWhatACrashLeft() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            // The file of a save that ended without a word, two hours ago.
            let left = movies.appendingPathComponent(try LeftoversTests().leaveBehind("crashed", in: movies))
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: left.path)

            _ = try await Exporter.export(recording.project, in: recording.package, toFolder: movies, name: "demo")

            // The save does not wait for it.
            let clock = ContinuousClock()
            let latest = clock.now + .seconds(10)
            while clock.now < latest, try names(in: movies) != ["demo.mp4"] {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try names(in: movies) == ["demo.mp4"])
        }
    }

    @Test func theFileBeingSavedIsMarkedAndNoOtherSaveRemovesIt() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let marked = Mutex<[String]>([])

            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "demo",
                limits: ExportPulse.Limits(),
                finish: { writer, done in
                    // The file as the encoder has it, with every frame handed over.
                    let another = LeftoversTests()
                    if let name = another.mark(at: writer.outputURL.path) { marked.withLock { $0.append(name) } }
                    another.removeLeftovers(in: movies, now: another.later)
                    writer.finishWriting(completionHandler: done)
                })

            #expect(marked.withLock { $0.count } == 1)
            #expect(marked.withLock { $0.allSatisfy { $0.hasPrefix(".demo.") } })
            #expect(result.fileName == "demo.mp4")
            #expect(try names(in: movies) == ["demo.mp4"])
        }
    }

    @Test func savingAgainNeverReplacesAFile() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            for expected in ["demo.mp4", "demo-2.mp4", "demo-3.mp4"] {
                let result = try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "demo")
                #expect(result.fileName == expected)
            }
            #expect(try names(in: movies) == ["demo-2.mp4", "demo-3.mp4", "demo.mp4"])
        }
    }

    @Test func aFailedExportLeavesNoFile() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)

            // A project that is not valid.
            var invalid = recording.project
            invalid.style.padding = 2
            await #expect(throws: ExportError.invalidProject(invalid.validate())) {
                try await Exporter.export(invalid, in: recording.package, toFolder: movies, name: "demo")
            }
            // A name that is not a file name.
            await #expect(throws: ExportError.invalidFileName) {
                try await Exporter.export(recording.project, in: recording.package, toFolder: movies, name: "a/b")
            }
            // No folder to save into.
            await #expect(throws: ExportError.destinationUnavailable("No such file or directory")) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies.appendingPathComponent("missing"),
                    name: "demo")
            }
            #expect(try names(in: movies).isEmpty)

            // The unfinished file is removed part of the way through.
            let removed = Atomic(false)
            let removeEverything: @Sendable (ExportProgress) -> Void = { _ in
                guard !removed.exchange(true, ordering: .relaxed) else { return }
                for name in (try? FileManager.default.contentsOfDirectory(atPath: movies.path)) ?? [] {
                    try? FileManager.default.removeItem(at: movies.appendingPathComponent(name))
                }
            }
            do throws(ExportError) {
                _ = try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "demo",
                    progress: removeEverything)
                Issue.record("an export whose file was removed still saved a video")
            } catch {
                // The encoder may notice first. Otherwise the move into place does.
                let expected: Bool =
                    switch error {
                    case .destinationChanged, .encodeFailed: true
                    default: false
                    }
                #expect(expected, "\(error)")
            }
            let wasRemoved = removed.load(ordering: .relaxed)
            #expect(wasRemoved)
            #expect(try names(in: movies).isEmpty)
        }
    }

    @Test func aFullDiskIsItsOwnError() {
        func error(_ domain: String, _ code: Int, underlying: NSError? = nil) -> NSError {
            NSError(domain: domain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] })
        }
        let full = error(NSPOSIXErrorDomain, Int(ENOSPC))
        #expect(ExportError.encoding(error(AVFoundationErrorDomain, AVError.Code.diskFull.rawValue)) == .diskFull)
        #expect(ExportError.encoding(full) == .diskFull)
        #expect(ExportError.encoding(error(NSPOSIXErrorDomain, Int(EDQUOT))) == .diskFull)
        #expect(ExportError.encoding(error(NSCocoaErrorDomain, NSFileWriteOutOfSpaceError)) == .diskFull)
        #expect(ExportError.encoding(error(AVFoundationErrorDomain, -11800, underlying: full)) == .diskFull)
        #expect(
            ExportError.encoding(error(AVFoundationErrorDomain, -11800))
                == .encodeFailed("AVFoundationErrorDomain error -11800"))
        #expect(ExportError.encoding(nil) == .encodeFailed("the encoder stopped"))
    }
}

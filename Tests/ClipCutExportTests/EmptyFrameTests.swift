import ClipCutCapture
import ClipCutCore
import ClipCutRender
import ClipCutTestSupport
import Foundation
import Metal
import Synchronization
import Testing

@testable import ClipCutExport

/// A frame of the recording that is decoded empty. The background would be saved in its place.
extension ExporterTests {
    /// `frame` as the decoder gives it without its picture: all zeros.
    static func empty(_ frame: FrameReader.Frame) -> FrameReader.Frame { filled(frame, with: .zero) }

    /// `frame` with one colour, in BGRA, in place of its picture.
    static func filled(_ frame: FrameReader.Frame, with color: SIMD4<UInt8>) -> FrameReader.Frame {
        let (width, height) = (frame.texture.width, frame.texture.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: frame.texture.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = frame.texture.device.makeTexture(descriptor: descriptor) else { return frame }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
            withBytes: [SIMD4<UInt8>](repeating: color, count: width * height), bytesPerRow: width * 4)
        return FrameReader.Frame(
            time: frame.time, texture: texture, pixelBuffer: frame.pixelBuffer, backing: frame.backing)
    }

    /// Gives frames of a recording at 30 a second without their picture, as many times in a row
    /// as told, and counts how often a frame was read.
    final class Emptying: Sendable {
        /// Frame numbers, and how many times each is empty.
        private let times: [Int: Int]
        private let counts = Mutex((reads: 0, given: [Int: Int](), byItself: 0))
        /// What an empty frame is filled with, in BGRA.
        private let color: SIMD4<UInt8>

        init(_ times: [Int: Int], with color: SIMD4<UInt8> = .zero) {
            self.times = times
            self.color = color
        }

        var reads: Int { counts.withLock { $0.reads } }
        /// The system's decoder does this too, now and then. Each such frame is one more to read.
        var emptyByItself: Int { counts.withLock { $0.byItself } }

        func callAsFunction(_ frame: FrameReader.Frame) -> FrameReader.Frame {
            let number = Int((frame.time.seconds * 30).rounded())
            let isEmpty = counts.withLock { counts in
                counts.reads += 1
                counts.given[number, default: 0] += 1
                return counts.given[number, default: 0] <= times[number, default: 0]
            }
            if isEmpty { return ExporterTests.filled(frame, with: color) }
            if MovieFrames.isEmpty(frame.pixelBuffer) {
                counts.withLock { $0.byItself += 1 }
                print("Frame \(number) of the recording was decoded without a picture")
            }
            return frame
        }
    }

    /// Over a see-through background nothing at all is drawn for an empty frame.
    @Test(arguments: [RGBAColor(red: 74, green: 82, blue: 51), RGBAColor(red: 0, green: 0, blue: 0, alpha: 0)])
    func anEmptyFrameIsReadAgain(over background: RGBAColor) async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 12, rate: 30)
            recording.project.style = bare
            recording.project.style.background = .solid(background)
            let movies = try destination(in: folder)
            // The first frame is empty once and the sixth twice, so 3 more are read than there are.
            let emptying = Emptying([0: 1, 5: 2])
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "again",
                limits: ExportPulse.Limits(),
                pictures: ExportPictures(recorded: { emptying($0) }))

            #expect(emptying.reads == 15 + emptying.emptyByItself)
            await expectNumbers(Array(0..<12), in: try open(result.url), at: result.url, from: recording)
        }
    }

    @Test func aFrameThatStaysEmptyEndsTheExport() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let emptying = Emptying([3: .max])

            let error = await #expect(throws: ExportError.self) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "empty",
                    limits: ExportPulse.Limits(),
                    pictures: ExportPictures(recorded: { emptying($0) }))
            }
            guard case .renderFailed = error else {
                Issue.record("ended with \(String(describing: error))")
                return
            }
            // Three frames once each, and the fourth three times.
            #expect(emptying.reads == 6 + emptying.emptyByItself)
            #expect(try names(in: movies).isEmpty)
        }
    }

    /// Exports a recording with a pointer, with an arrow that `arrow` gives or fails to give.
    private func exportWithCursor(
        named name: String, at x: Double = 100, settings: ExportSettings = ExportSettings(),
        arrow: @escaping @Sendable () async throws -> CursorBitmap
    ) async throws -> (frames: Int, cursors: Int) {
        let frames = Mutex(0)
        let cursors = Mutex(0)
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            try InputEventLog.encode([InputEvent(time: .zero, kind: .move(x: x, y: 80))])
                .write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            recording.project.recording.events = "pointer.jsonl"
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: name, settings: settings,
                limits: ExportPulse.Limits(),
                pictures: ExportPictures(
                    arrow: arrow,
                    cursor: { bitmap, device in
                        cursors.withLock { $0 += 1 }
                        return try CursorPicture(bitmap, device: device)
                    }))
            frames.withLock { $0 = result.frameCount }
        }
        return (frames.withLock { $0 }, cursors.withLock { $0 })
    }

    @Test func withoutAnArrowTheExportFailsAndSaysWhy() async throws {
        let error = await #expect(throws: ExportError.self) {
            _ = try await exportWithCursor(named: "arrowless") {
                throw RenderError.invalidCursor("nothing in it")
            }
        }
        guard case .renderFailed(let detail) = error else {
            Issue.record("ended with \(String(describing: error))")
            return
        }
        #expect(detail.contains("nothing in it"))
    }

    /// Nothing is missing from a video the pointer was never in.
    @Test func withoutAnArrowAVideoThatShowsNoPointerIsSaved() async throws {
        let result = try await exportWithCursor(named: "elsewhere", at: -20) {
            throw RenderError.invalidCursor("nothing in it")
        }
        #expect(result.frames == 6 && result.cursors == 0)
    }

    /// For a tool that can say so, where there may never be an arrow, as over ssh.
    @Test func whenAskedTheVideoIsSavedWithoutAnArrow() async throws {
        var settings = ExportSettings()
        settings.savesWithoutArrow = true
        let result = try await exportWithCursor(named: "arrowless", settings: settings) {
            throw RenderError.invalidCursor("nothing in it")
        }
        #expect(result.frames == 6 && result.cursors == 0)
    }

    /// Without the cursor the video would look finished, and is not.
    @Test func aCursorThatNeverReachesTheGPUEndsTheExport() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            try InputEventLog.encode([InputEvent(time: .zero, kind: .move(x: 100, y: 80))])
                .write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            recording.project.recording.events = "pointer.jsonl"
            let project = recording.project

            let error = await #expect(throws: ExportError.self) {
                try await Exporter.export(
                    project, in: recording.package, toFolder: movies, name: "cursorless",
                    limits: ExportPulse.Limits(),
                    pictures: ExportPictures(cursor: { _, _ in throw RenderError.commandFailed("empty") }))
            }
            guard case .renderFailed = error else {
                Issue.record("ended with \(String(describing: error))")
                return
            }
            #expect(try names(in: movies).isEmpty)
        }
    }
}

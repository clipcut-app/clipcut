import ClipCutCapture
import ClipCutCore
import ClipCutRender
import Foundation
import Metal
import Synchronization
import Testing

@testable import ClipCutExport

/// A frame of the recording that is decoded empty. The background would be saved in its place.
extension ExporterTests {
    /// `frame` as the decoder gives it without its picture: all zeros.
    static func empty(_ frame: FrameReader.Frame) -> FrameReader.Frame {
        let (width, height) = (frame.texture.width, frame.texture.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: frame.texture.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = frame.texture.device.makeTexture(descriptor: descriptor) else { return frame }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
            withBytes: [UInt8](repeating: 0, count: width * height * 4), bytesPerRow: width * 4)
        return FrameReader.Frame(
            time: frame.time, texture: texture, pixelBuffer: frame.pixelBuffer, backing: frame.backing)
    }

    @Test func anEmptyFrameIsReadAgain() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 12, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            let reads = Mutex(0)

            // The first frame is empty once. The sixth, read after it, is empty twice.
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "again",
                limits: ExportPulse.Limits(),
                pictures: ExportPictures(recorded: { frame in
                    let read = reads.withLock { reads in
                        reads += 1
                        return reads
                    }
                    return [1, 7, 8].contains(read) ? Self.empty(frame) : frame
                }))

            #expect(reads.withLock { $0 } == 15)
            await expectNumbers(Array(0..<12), in: try open(result.url), at: result.url, from: recording)
        }
    }

    @Test func aFrameThatStaysEmptyEndsTheExport() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let reads = Mutex(0)

            let error = await #expect(throws: ExportError.self) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "empty",
                    limits: ExportPulse.Limits(),
                    pictures: ExportPictures(recorded: { frame in
                        let read = reads.withLock { reads in
                            reads += 1
                            return reads
                        }
                        return read > 3 ? Self.empty(frame) : frame
                    }))
            }
            guard case .renderFailed = error else {
                Issue.record("ended with \(String(describing: error))")
                return
            }
            #expect(reads.withLock { $0 } == 6)
            #expect(try names(in: movies).isEmpty)
        }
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

import ClipCutCore
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutExport

/// Fills a BGRA buffer, or its top part, with one colour.
private func fill(_ buffer: CVPixelBuffer, with color: SIMD4<UInt8>, rows: Int? = nil) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
    var color = color
    for y in 0..<(rows ?? CVPixelBufferGetHeight(buffer)) {
        // A loop over the pixels takes seconds for a 4K frame in a debug build.
        memset_pattern4(base + y * CVPixelBufferGetBytesPerRow(buffer), &color, CVPixelBufferGetWidth(buffer) * 4)
    }
}

struct DrawnFrameCheckTests {
    @Test(arguments: [(320, 180), (2, 2), (3840, 2160), (90, 2000)])
    func onlyAFrameThatIsWholeCountsAsDrawn(width: Int, height: Int) throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try #require(made)

        try DrawnFrameCheck.mark(buffer)
        #expect(try !DrawnFrameCheck.isDrawn(buffer))
        // Half of it is drawn.
        fill(buffer, with: SIMD4(10, 20, 30, 255), rows: height / 2)
        #expect(try !DrawnFrameCheck.isDrawn(buffer))
        fill(buffer, with: SIMD4(10, 20, 30, 255))
        #expect(try DrawnFrameCheck.isDrawn(buffer))
        // A black recording that fills the frame.
        fill(buffer, with: SIMD4(0, 0, 0, 255))
        #expect(try DrawnFrameCheck.isDrawn(buffer))
        fill(buffer, with: .zero)
        #expect(try !DrawnFrameCheck.isDrawn(buffer))
    }
}

/// A frame that does not reach the encoder's buffer, or that is read as black.
extension ExporterTests {
    /// Takes frames out of their buffers once the GPU has drawn them, as many times in a row
    /// as told, and counts how often a frame was drawn.
    private final class Losing: Sendable {
        private let times: [Int: Int]
        private let counts = Mutex((draws: 0, lost: [Int: Int]()))

        init(_ times: [Int: Int]) { self.times = times }

        var draws: Int { counts.withLock { $0.draws } }

        func callAsFunction(_ number: Int, _ buffer: CVPixelBuffer) {
            let isLost = counts.withLock { counts in
                counts.draws += 1
                counts.lost[number, default: 0] += 1
                return counts.lost[number, default: 0] <= times[number, default: 0]
            }
            if isLost { fill(buffer, with: .zero) }
        }
    }

    @Test func aFrameThatIsNotInItsBufferIsDrawnAgain() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 12, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            // One frame is lost once and one twice.
            let losing = Losing([2: 1, 7: 2])
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "again",
                limits: ExportPulse.Limits(), pictures: ExportPictures(drawn: { losing($0, $1) }))

            // The system can lose one as well, which is one more.
            #expect(losing.draws >= 15)
            await expectNumbers(Array(0..<12), in: try open(result.url), at: result.url, from: recording)
        }
    }

    @Test func aFrameThatNeverReachesItsBufferEndsTheExport() async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            let movies = try destination(in: folder)
            let losing = Losing([3: .max])

            let error = await #expect(throws: ExportError.self) {
                try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "lost",
                    limits: ExportPulse.Limits(), pictures: ExportPictures(drawn: { losing($0, $1) }))
            }
            guard case .renderFailed(let detail) = error else {
                Issue.record("ended with \(String(describing: error))")
                return
            }
            #expect(detail.contains("frame 3 was not in its buffer"))
            #expect(try names(in: movies).isEmpty)
        }
    }

    private static let black = SIMD4<UInt8>(0, 0, 0, 255)

    @Test func aFrameThatIsBlackOnlyOnceIsReadAgain() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 12, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            let blackening = Emptying([0: 1, 5: 1], with: Self.black)
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "once",
                limits: ExportPulse.Limits(), pictures: ExportPictures(recorded: { blackening($0) }))

            #expect(blackening.reads == 14 + blackening.emptyByItself)
            await expectNumbers(Array(0..<12), in: try open(result.url), at: result.url, from: recording)
        }
    }

    /// The second look at a black picture does not use up the tries for a frame that is lost.
    @Test func aBlackFrameThatIsLostTwiceIsSaved() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            let blackening = Emptying([3: .max], with: Self.black)
            let losing = Losing([3: 2])
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "both",
                limits: ExportPulse.Limits(),
                pictures: ExportPictures(recorded: { blackening($0) }, drawn: { losing($0, $1) }))

            #expect(blackening.reads == 7 + blackening.emptyByItself)
            let brightest = try await open(result.url).frames.map { $0.pixel(x: 5, y: 120).prefix(3).max() ?? 0 }
            #expect(brightest.map { $0 < 20 } == [false, false, false, true, false, false], "\(brightest)")
        }
    }

    /// A screen can be black, and a recording of it is saved as it is.
    @Test func aRecordingThatIsBlackIsSaved() async throws {
        // Black for a while, and then on and off within a second of that.
        let black = Set(4..<9).union([11, 15, 30])
        // Black again more than a second after the last time.
        let late = 70
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 75, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            let blackening = Emptying(
                Dictionary(uniqueKeysWithValues: black.union([late]).map { ($0, Int.max) }), with: Self.black)
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "black",
                limits: ExportPulse.Limits(), pictures: ExportPictures(recorded: { blackening($0) }))

            // Only the first black frame and the late one are read a second time.
            #expect(blackening.reads == 77 + blackening.emptyByItself)
            let frames = try await open(result.url).frames
            #expect(frames.count == 75)
            for (index, frame) in frames.enumerated() {
                let brightest = frame.pixel(x: 5, y: 120).prefix(3).max() ?? 0
                #expect((brightest < 20) == (black.contains(index) || index == late), "frame \(index): \(brightest)")
            }
        }
    }
}

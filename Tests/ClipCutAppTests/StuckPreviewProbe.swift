import AVFoundation
import ClipCutCore
import Foundation
import QuartzCore
import Testing

@testable import ClipCutApp

/// Not for main. Repeats the test of #445 on a busy Mac with the fix, and times how long the
/// player is at a place before it says so.
extension PreviewMovieTests {
    @Test func stuckPreview() async throws {
        try await large()
        let stop = Stop()
        for _ in 0..<8 {
            Thread.detachNewThread {
                var x = 1.0
                while !stop.isSet { for _ in 0..<100_000 { x = (x * 1.000001).truncatingRemainder(dividingBy: 7) } }
                if x < 0 { print(x) }
            }
        }
        defer { stop.isSet = true }
        let end = ContinuousClock.now + .seconds(1_500)
        var (rounds, rescued, longest) = (0, 0, 0.0)
        var early: [Double] = []
        while ContinuousClock.now < end {
            for time in [Int64(730), 1_220] {
                rounds += 1
                let movie = try await PreviewMovie(url: movieURL)
                try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
                _ = try await frame(of: movie, at: .milliseconds(100))
                var passedOver = false
                movie.isEmpty = { buffer in
                    defer { passedOver = true }
                    return !passedOver || PreviewMovie.isEmpty(buffer)
                }
                movie.seek(to: .milliseconds(710)) {}
                let limit = ContinuousClock.now + .seconds(6)
                while !passedOver, ContinuousClock.now < limit {
                    _ = movie.frame(forHostTime: CACurrentMediaTime())
                    await Task.yield()
                }
                let start = CACurrentMediaTime()
                let last = try await frame(of: movie, at: .milliseconds(time))
                let took = CACurrentMediaTime() - start
                longest = max(longest, took)
                rescued += movie.rescued
                early += movie.early
                if movie.rescued > 0 { print("PROBE rescued in round \(rounds) at \(time): \(took) s, frame \(last.time)") }
                if rounds % 500 == 0 { print("PROBE \(rounds) rounds, \(rescued) rescued, longest \(longest)") }
            }
        }
        early.sort()
        print("PROBE end: \(rounds) rounds, \(rescued) rescued, longest \(longest); at the place before the answer: \(early.count) times, longest \(early.suffix(5)) ms")
    }

    /// Seeks in a 4K movie with one key frame, so each decodes many frames.
    private func large() async throws {
        let url = movieURL.deletingLastPathComponent().appendingPathComponent("large.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 3840, AVVideoHeightKey: 2160,
                AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1000],
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<240 {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 3840, 2160, kCVPixelFormatType_32BGRA, nil, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let bytes = CVPixelBufferGetBytesPerRow(buffer) * 2160
            memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(index % 200 + 20), bytes)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 60)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let movie = try await PreviewMovie(url: url)
        movie.answerLimit = .seconds(60)
        try show(Timeline(sourceDuration: .milliseconds(4_000)), in: movie)
        for time in [Int64(3_900), 1_000, 2_500, 3_950, 400, 3_000, 1_900, 3_700] {
            movie.early = []
            let sought = Flag()
            let start = CACurrentMediaTime()
            movie.seek(to: .milliseconds(time)) { sought.isSet = true }
            var picture: Double?
            while !sought.isSet || picture == nil, CACurrentMediaTime() - start < 30 {
                if let frame = movie.frame(forHostTime: CACurrentMediaTime()), picture == nil,
                    frame.time <= .milliseconds(time), .milliseconds(time) - frame.time < .milliseconds(20)
                {
                    picture = (CACurrentMediaTime() - start) * 1000
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            print("PROBE 4K to \(time): ended after \((CACurrentMediaTime() - start) * 1000) ms, picture after \(picture ?? -1), at the place \(movie.early) ms before the answer")
        }
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}

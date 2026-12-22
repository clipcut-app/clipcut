import ClipCutTestSupport
import CoreVideo
import Testing

@Suite struct MovieFramesTests {
    @Test func aMovieWithAnEmptyFrameIsReadAgain() throws {
        var reads = 0
        let frames = try MovieFrames.untilWhole { () -> (frames: [Int], empty: [Double]) in
            reads += 1
            return ([reads], reads < 3 ? [0.5] : [])
        }
        #expect(frames == [3] && reads == 3)
    }

    @Test func aFrameThatStaysEmptyFails() {
        var reads = 0
        #expect(throws: MovieFrames.StayedEmpty(seconds: [0, 0.5])) {
            try MovieFrames.untilWhole { () -> (frames: [Int], empty: [Double]) in
                reads += 1
                return ([1, 2], [0, 0.5])
            }
        }
        #expect(reads == 3)
    }

    /// Only a picture with nothing in it counts. Black and a lone solid pixel are pictures.
    @Test func onlyAPictureWithoutAnythingInItIsEmpty() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 7, 5, kCVPixelFormatType_32BGRA, nil, &made)
        let picture = try #require(made)
        func fill(alpha: UInt8, except last: UInt8? = nil) {
            CVPixelBufferLockBaseAddress(picture, [])
            defer { CVPixelBufferUnlockBaseAddress(picture, []) }
            guard let base = CVPixelBufferGetBaseAddress(picture) else { return }
            let row = CVPixelBufferGetBytesPerRow(picture)
            for y in 0..<5 {
                for x in 0..<7 {
                    base.storeBytes(of: UInt32(alpha) << 24, toByteOffset: y * row + x * 4, as: UInt32.self)
                }
            }
            if let last { base.storeBytes(of: UInt32(last) << 24, toByteOffset: 4 * row + 6 * 4, as: UInt32.self) }
        }
        fill(alpha: 0)
        #expect(MovieFrames.isEmpty(picture))
        fill(alpha: 255)
        #expect(!MovieFrames.isEmpty(picture))
        fill(alpha: 0, except: 255)
        #expect(!MovieFrames.isEmpty(picture))
    }
}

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

    /// Seven pixels wide, so that a row in memory is longer than its pixels.
    @Test func pixelsAreComparedAndCounted() throws {
        func picture(_ byte: (_ x: Int, _ y: Int, _ channel: Int) -> UInt8) throws -> FramePixels {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 7, 5, kCVPixelFormatType_32BGRA, nil, &made)
            let picture = try #require(made)
            CVPixelBufferLockBaseAddress(picture, [])
            defer { CVPixelBufferUnlockBaseAddress(picture, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(picture))
            let row = CVPixelBufferGetBytesPerRow(picture)
            memset(base, 99, row * 5)
            for y in 0..<5 {
                for x in 0..<7 {
                    for channel in 0..<4 {
                        let place = y * row + x * 4 + channel
                        base.storeBytes(of: byte(x, y, channel), toByteOffset: place, as: UInt8.self)
                    }
                }
            }
            return try FramePixels(picture)
        }
        let plain = try picture { x, y, channel in UInt8(y * 28 + x * 4 + channel) }
        #expect(plain.width == 7 && plain.height == 5 && plain.bytes == Array(0..<140))
        #expect(plain.largestDifference(from: plain) == 0)
        // In the last byte only, and either way round.
        let other = try picture { x, y, channel in
            (x, y, channel) == (6, 4, 3) ? 255 : UInt8(y * 28 + x * 4 + channel)
        }
        #expect(plain.largestDifference(from: other) == 116 && other.largestDifference(from: plain) == 116)

        // Blue is 0, 4, 8 and so on. The ends of a range are in it, and each colour counts.
        #expect(plain.count(blue: 0...255, green: 0...255, red: 0...255) == 35)
        #expect(plain.count(blue: 4...12, green: 0...255, red: 0...255) == 3)
        #expect(plain.count(blue: 5...11, green: 0...255, red: 0...255) == 1)
        // In some of the columns: 4, 8 and 12 are in columns 1 to 3 of the first row.
        #expect(plain.count(4...12, 0...255, 0...255, in: 2..<Int.max) == 2)
        #expect(plain.count(4...12, 0...255, 0...255, in: 0..<2) == 1)
        #expect(plain.count(0...255, 0...255, 0...255, in: 5..<9) == 10)
        #expect(plain.count(0...255, 0...255, 0...255, in: 7..<9) == 0)
        #expect(plain.count(blue: 0...255, green: 5...9, red: 0...255) == 2)
        #expect(plain.count(blue: 4...12, green: 0...255, red: 10...200) == 2)
        #expect(plain.count(blue: 200...255, green: 0...255, red: 0...255) == 0)
    }
}

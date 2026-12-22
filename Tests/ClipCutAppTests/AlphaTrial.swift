import AVFoundation
import ClipCutTestSupport
import Testing

@testable import ClipCutApp

/// TEMPORARY: whether the film's pictures say how see-through they are.
extension FilmFramesTests {
    @Test func trialAlpha() async throws {
        let frames = FilmFrames()
        await show([place(0), place(500)], in: frames)
        for (moment, picture) in frames.pictures {
            let image = picture.image
            let first = (image.dataProvider?.data as Data?).map { Array($0.prefix(8)) }
            print(
                "TRIAL alpha at \(moment): info \(image.alphaInfo.rawValue), bitmap \(image.bitmapInfo.rawValue),",
                "\(image.bitsPerPixel) bits, first bytes \(first ?? []), empty \(FilmFrames.isEmpty(image))")
        }
    }
}

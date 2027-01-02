import AVFoundation
import CoreVideo

/// Reads a movie back for a test.
///
/// Now and then the system's decoder gives a frame without its picture and without an
/// error: every byte is zero, so it is see-through. No movie holds such a frame, since
/// H.264 and HEVC as they are written here have no transparency. A video that was saved
/// with a picture missing decodes to an opaque colour, and is never taken for this.
public enum MovieFrames {
    /// Frames that were empty each time the movie was read.
    public struct StayedEmpty: Error, Equatable {
        public let seconds: [Double]

        public init(seconds: [Double]) {
            self.seconds = seconds
        }
    }

    /// Every frame in the order the file gives them, as BGRA, through `body`, which must
    /// take what it needs from the buffer. This blocks while the decoder works.
    ///
    /// A movie with an empty frame is read again, up to three times in all, and the log
    /// says so. If one stays empty this throws, so no test passes on a missing picture.
    public static func read<Frame>(
        _ track: AVAssetTrack, of asset: AVAsset, _ body: (CVPixelBuffer, Double) throws -> Frame
    ) throws -> [Frame] {
        try untilWhole {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            var frames: [Frame] = []
            var empty: [Double] = []
            while let sample = output.copyNextSampleBuffer() {
                guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
                let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if isEmpty(picture) { empty.append(seconds) }
                frames.append(try body(picture, seconds))
            }
            guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
            return (frames, empty)
        }
    }

    /// Calls `read` until it gives no empty frame, at most three times.
    public static func untilWhole<Frame>(_ read: () throws -> (frames: [Frame], empty: [Double])) throws -> [Frame] {
        var empty: [Double] = []
        for attempt in 1...3 {
            let result = try read()
            guard !result.empty.isEmpty else { return result.frames }
            empty = result.empty
            print("Frames at \(empty) s were decoded without a picture, attempt \(attempt) of 3")
        }
        throw StayedEmpty(seconds: empty)
    }

    /// Whether every pixel of a BGRA picture is see-through.
    public static func isEmpty(_ picture: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return true }
        let row = CVPixelBufferGetBytesPerRow(picture)
        let width = CVPixelBufferGetWidth(picture)
        return (0..<CVPixelBufferGetHeight(picture)).allSatisfy { y in
            (0..<width).allSatisfy { base.load(fromByteOffset: y * row + $0 * 4 + 3, as: UInt8.self) == 0 }
        }
    }
}

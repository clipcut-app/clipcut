import AVFoundation
import CoreVideo

/// How the colours of a recording are stored, named on every frame and in the movie.
///
/// A source asks for sRGB values and the Rec. 709 matrix, whatever the display's own colours
/// are. A movie that doesn't say so is read by guessing: a small one with the matrix of
/// Rec. 601, which is wrong for these values.
enum RecordedColors {
    /// For the movie writer. The same as on the frames, so it stores their values as they are.
    static let movieSettings = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// Names them on a frame. macOS names the Rec. 709 curve on the frames it delivers, also
    /// when it was asked for sRGB values and that is what they hold.
    static func name(on buffer: CVPixelBuffer) {
        for (key, value) in [
            // sRGB has the primaries of Rec. 709.
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
    }
}

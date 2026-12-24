import ClipCutCore
import ClipCutRender
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// A picture of one frame of a video, as it was saved.
public struct StillFrame: Hashable, Sendable {
    public var url: URL
    /// In pixels.
    public var width: Int
    public var height: Int
}

extension Exporter {
    /// Saves a frame as `name.png` in `folder`: the one that shows at `time` in the video an
    /// export of `project` with the same settings saves, drawn the same way. A time outside
    /// the video gives its nearest frame. A name that is taken gets a number, if the settings
    /// allow one.
    ///
    /// Cancelling, a failure and a decoder that has stopped answering end this as they end an
    /// export, and leave no file.
    ///
    /// - Parameters:
    ///   - package: Where the project's package is now. Its movie is read from here.
    ///   - time: In the video, so after trimming and cutting.
    ///   - folder: An existing folder to save into.
    ///   - name: The file's name without `.png`.
    public static func saveStill(
        of project: Project, in package: URL, at time: MediaTime, toFolder folder: URL, name: String,
        settings: ExportSettings = ExportSettings()
    ) async throws(ExportError) -> StillFrame {
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalidProject(issues) }
        guard OutputFile.isValid(name) else { throw .invalidFileName }
        let movie = try await RecordingMovie.open(project, in: package)
        let plan = try ExportPlan(
            project: project, recordingFramesPerSecond: movie.framesPerSecond, settings: settings)
        let limits = ExportPulse.Limits()
        let file = try await OutputFile.opened(within: limits.opening) { () throws(ExportError) in
            try OutputFile(
                in: folder, name: name, fileExtension: OutputFile.pictureExtension,
                numbersTakenNames: settings.numbersTakenNames)
        }
        let session = ExportSession()
        let ended = await ExportPulse.watch(limits) { pulse -> Result<StillFrame, ExportError> in
            do throws(ExportError) {
                return .success(
                    try await session.saveStill(
                        project: project, package: package, movie: movie, plan: plan,
                        index: plan.frame(showingAt: time), file: file, pulse: pulse,
                        savesWithoutArrow: settings.savesWithoutArrow))
            } catch {
                return .failure(error)
            }
        }
        guard let ended else {
            await file.discard(within: limits.removing)
            if Task.isCancelled { throw .cancelled }
            throw .stalled
        }
        if ended == .failure(.stalled), Task.isCancelled { throw .cancelled }
        return try ended.get()
    }
}

extension ExportSession {
    func saveStill(
        project: Project, package: URL, movie: RecordingMovie, plan: ExportPlan, index: Int, file: OutputFile,
        pulse: ExportPulse, savesWithoutArrow: Bool
    ) async throws(ExportError) -> StillFrame {
        do throws(ExportError) {
            let stage = try await makeStage(
                project: project, package: package, movie: movie, plan: plan, pictures: ExportPictures(),
                savesWithoutArrow: savesWithoutArrow)
            let buffer = try Self.makeBuffer(width: plan.width, height: plan.height)
            try stage.draw(frame: index, into: buffer)
            guard let png = Self.png(of: buffer) else { throw .renderFailed("could not make a PNG") }
            try file.write(png)
            guard !Task.isCancelled else { throw .cancelled }
            guard pulse.keep() else { throw .stalled }
            return StillFrame(url: try file.moveIntoPlace().url, width: plan.width, height: plan.height)
        } catch {
            file.discard()
            throw error
        }
    }

    private static func makeBuffer(width: Int, height: Int) throws(ExportError) -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw .renderFailed("no buffer for a frame") }
        return buffer
    }

    /// The compositor writes sRGB values, so the picture is marked as sRGB.
    private static func png(of buffer: CVPixelBuffer) -> Data? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let layout = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer),
                height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: layout),
            let image = context.makeImage(),
            let file = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}

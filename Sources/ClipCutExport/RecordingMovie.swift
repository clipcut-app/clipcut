import AVFoundation
import ClipCutCore
import Foundation

/// A project's recording, opened for reading, with what the movie says about itself.
///
/// The track is not `Sendable`. After `open` returns it is only read by the one
/// `FrameReader` the movie is handed to, on that reader's thread.
struct RecordingMovie: @unchecked Sendable {
    let asset: AVURLAsset
    let track: AVAssetTrack
    /// The size of a frame, in pixels.
    let width: Int
    let height: Int
    /// The rate the recording was made at: one over the shortest time between two frames.
    /// 0 if the movie does not say.
    let framesPerSecond: Double

    /// Opens the movie a project names inside its package.
    ///
    /// The path comes from a file anyone could have written, so it is resolved by
    /// `ProjectFile.resolve`, which refuses a path that leaves the package, also through a
    /// link. The movie may not point at frames in another file either. Call this with the
    /// package's location as it is now, not one kept from earlier.
    ///
    /// - Parameters:
    ///   - limit: How long the package's disk may take. Once the task is cancelled it is
    ///     hardly waited for.
    ///   - locate: Finds the movie in the package. Tests replace it with a disk that does not
    ///     answer.
    static func open(
        _ project: Project, in package: URL, limit: Duration = ExportPulse.Limits().quiet,
        locate: @escaping @Sendable (Project, URL) throws(ExportError) -> URL = RecordingMovie.locate
    ) async throws(ExportError) -> RecordingMovie {
        let limits = ExportPulse.Limits(quiet: limit, quietOnceCancelled: .milliseconds(200))
        let opened = await ExportPulse.watch(limits) { _ -> Result<RecordingMovie, ExportError> in
            let located = await ExportPulse.onItsOwnThread {
                Result { () throws(ExportError) in try locate(project, package) }
            }
            do throws(ExportError) {
                return .success(try await load(located.get()))
            } catch {
                return .failure(error)
            }
        }
        guard let opened else {
            throw Task.isCancelled ? .cancelled : .unreadableRecording("its disk does not answer")
        }
        return try opened.get()
    }

    /// The movie a project names, if it is a file in the package. Waits for the disk.
    private static func locate(_ project: Project, in package: URL) throws(ExportError) -> URL {
        let url: URL
        do {
            url = try ProjectFile.resolve(project.recording.video, in: package)
        } catch {
            throw .unreadableRecording("its movie is outside the project")
        }
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw .unreadableRecording("its movie is missing")
        }
        return url
    }

    /// Opens the movie at `url` and reads what it says about itself.
    private static func load(_ url: URL) async throws(ExportError) -> RecordingMovie {
        // A QuickTime movie can say that its frames are stored in other files, anywhere on
        // the disk. Only frames inside the movie's own file may be read. This option alone
        // does not stop a reader following such a movie to another local file, so the
        // track is also asked below whether all of its frames are in this file.
        let asset = AVURLAsset(
            url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        do {
            nonisolated(unsafe) let track = try await asset.loadTracks(withMediaType: .video).first
            guard let track else { throw ExportError.unreadableRecording("its movie has no video") }
            let (size, shortest, isSelfContained) = try await track.load(
                .naturalSize, .minFrameDuration, .isSelfContained)
            guard isSelfContained else {
                throw ExportError.unreadableRecording("its movie keeps frames in another file")
            }
            let sizes = 1.0...Double(ProjectLimits.maxPixelDimension)
            guard sizes.contains(Double(size.width)), sizes.contains(Double(size.height)) else {
                throw ExportError.unreadableRecording(
                    "its frames are larger than \(ProjectLimits.maxPixelDimension) pixels, or have no size")
            }
            return RecordingMovie(
                asset: asset, track: track, width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                framesPerSecond: framesPerSecond(shortestFrameDuration: shortest))
        } catch let error as ExportError {
            throw error
        } catch {
            // Loading stops with an error of its own when the task is cancelled.
            throw Task.isCancelled ? .cancelled : .unreadableRecording(ExportError.brief(error))
        }
    }

    /// A screen recording only has a frame when the picture changed, so its average rate
    /// says little. The shortest time between two frames gives the rate it reached.
    static func framesPerSecond(shortestFrameDuration duration: CMTime) -> Double {
        guard duration.isNumeric, duration.seconds > 0 else { return 0 }
        return 1 / duration.seconds
    }
}

import AVFoundation
import ClipCutCore
import Foundation

let bug = ProcessInfo.processInfo.environment["BUG"] ?? ""

public enum RecoveryError: Error, Equatable, Sendable, CustomStringConvertible {
    /// There is no package with a recording's folders at the path.
    case notARecording
    /// The package has a project already. A recovery never replaces one.
    case hasProject
    /// The package is being recorded into, or its movie writer stopped answering in this run
    /// of the app and may still write to it.
    case beingWritten
    /// The recording was cut short before its first frame.
    case noMovie
    case unreadableMovie(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .notARecording: "there is no recording there"
        case .hasProject: "the recording already has a project"
        case .beingWritten: "the recording may still be written to until ClipCut is opened again"
        case .noMovie: "the recording has no movie"
        case .unreadableMovie(let detail): "the recording's movie could not be read: \(detail)"
        case .writeFailed(let detail): "could not write the project: \(detail)"
        }
    }
}

/// Makes the missing project of a recording that was cut short, by a crash, a full disk or
/// an encoder that stopped answering.
///
/// Such a package holds a movie that plays up to its last whole fragment, mostly pointer
/// events as well, and no `project.json`. The movie is never changed. Part of a line at the
/// end of the events file is cut off, so that the rest of it loads.
public enum RecordingRecovery {
    /// Makes a project for the movie in `package` and writes it there. No project is written
    /// when this throws.
    @discardableResult
    public static func recover(_ package: URL) async throws(RecoveryError) -> Project {
        let folder = try open(package)
        let project = try await project(in: folder)
        guard let data = try? ProjectFile.encode(project) else { throw .writeFailed("the project cannot be stored") }
        do {
            try folder.writeProject(data, replacing: false)
        } catch {
            if folder.hasProject { throw .hasProject }
            throw .writeFailed(error.description)
        }
        return project
    }

    /// The project `recover` would write, for a caller that writes it itself.
    public static func project(for package: URL) async throws(RecoveryError) -> Project {
        try await project(in: try open(package))
    }

    private static func open(_ package: URL) throws(RecoveryError) -> PackageFolder {
        guard let folder = PackageFolder(opening: package) else { throw .notARecording }
        // Asked first, because a recording's project is written before the recording ends.
        if folder.isBeingWritten, bug != "writing" { throw .beingWritten }
        if folder.hasProject { throw .hasProject }
        return folder
    }

    private static func project(in folder: PackageFolder) async throws(RecoveryError) -> Project {
        switch folder.movie {
        case .missing: throw .noMovie
        case .somethingElse: throw .unreadableMovie("it is not a file")
        case .file: break
        }
        let movie = try await Movie(in: folder)
        // As a recording does, only names an events file that has events. One that does not
        // load is left where it is, and the recording opens without a pointer.
        let file = folder.url.appendingPathComponent(Recorder.eventsPath)
        var events = try? InputEventLog.load(file)
        if events == nil, bug != "torn", folder.cutEventsToWholeLines() { events = try? InputEventLog.load(file) }
        let pointer = events ?? []
        var project = Project(
            recording: Recording(
                video: Recorder.videoPath, events: pointer.isEmpty && bug != "events" ? nil : Recorder.eventsPath, pixelWidth: movie.width,
                pixelHeight: movie.height),
            duration: movie.duration)
        project.zoom.regions = ZoomPlanner.regions(for: pointer, in: project)
        // Both files were read by path, so the path must have led to this package throughout.
        guard folder.isAtItsPath, folder.movie == .file else {
            throw .unreadableMovie("the recording was moved while it was being read")
        }
        guard project.validate().isEmpty else {
            throw .unreadableMovie("it does not make a valid project")
        }
        return project
    }

    /// What a movie says about itself.
    private struct Movie {
        var width: Int
        var height: Int
        var duration: MediaTime

        /// Reads the movie with the checks an export makes: the path may not leave the
        /// package, and every frame must be in the movie's own file.
        init(in folder: PackageFolder) async throws(RecoveryError) {
            guard let url = try? ProjectFile.resolve(Recorder.videoPath, in: folder.url) else {
                throw .unreadableMovie("it is outside the recording")
            }
            let asset = AVURLAsset(
                url: url,
                options: [
                    AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                    AVURLAssetPreferPreciseDurationAndTimingKey: true,
                ])
            do {
                let track = try await asset.loadTracks(withMediaType: .video).first
                guard let track else { throw RecoveryError.unreadableMovie("it has no video") }
                let (size, isSelfContained) = try await track.load(.naturalSize, .isSelfContained)
                guard isSelfContained || bug == "reference" else { throw RecoveryError.unreadableMovie("it keeps frames in another file") }
                let sizes = 1.0...Double(ProjectLimits.maxPixelDimension)
                guard sizes.contains(Double(size.width)), sizes.contains(Double(size.height)) else {
                    throw RecoveryError.unreadableMovie(
                        "its frames are larger than \(ProjectLimits.maxPixelDimension) pixels, or have no size")
                }
                guard let length = Self.length(try await asset.load(.duration)) else {
                    throw RecoveryError.unreadableMovie("it has no whole frame")
                }
                width = Int(size.width.rounded())
                height = Int(size.height.rounded())
                duration = length
            } catch let error as RecoveryError {
                throw error
            } catch {
                throw .unreadableMovie(Recorder.brief(error))
            }
        }

        /// A movie's length as a project stores it, never longer than the movie or than a
        /// project allows. `nil` if it has none.
        private static func length(_ time: CMTime) -> MediaTime? {
            guard time.isNumeric, time > .zero else { return nil }
            let longest = CMTime(value: ProjectLimits.maxDuration.nanoseconds, timescale: 1_000_000_000)
            let length = CMTimeConvertScale(min(time, longest), timescale: 1_000_000_000, method: .roundTowardZero)
            return MediaTime(nanoseconds: length.value)
        }
    }
}

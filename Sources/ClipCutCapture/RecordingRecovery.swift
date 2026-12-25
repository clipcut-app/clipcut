import AVFoundation
import ClipCutCore
import Foundation

public enum RecoveryError: Error, Equatable, Sendable, CustomStringConvertible {
    /// There is no package with a recording's folders at the path.
    case notARecording
    /// The package has a project already. A recovery never replaces one.
    case hasProject
    /// The package is being recorded into, or its movie writer was given up in this run of the
    /// app and may still write to it.
    case beingWritten
    /// The recording was cut short before its first frame.
    case noMovie
    case unreadableMovie(String)
    case writeFailed(String)
    case trashFailed(String)

    public var description: String {
        switch self {
        case .notARecording: "there is no recording there"
        case .hasProject: "the recording already has a project"
        case .beingWritten: "the recording may still be written to until ClipCut is opened again"
        case .noMovie: "the recording has no movie"
        case .unreadableMovie(let detail): "the recording's movie could not be read: \(detail)"
        case .writeFailed(let detail): "could not write the project: \(detail)"
        case .trashFailed(let detail): "could not move the recording to the Trash: \(detail)"
        }
    }
}

/// Makes the missing project of a recording that was cut short, by a crash, a full disk or
/// an encoder that stopped answering.
///
/// Such a package holds a movie that plays up to its last whole fragment, mostly pointer
/// events as well, and no `project.json`. The movie is never changed. The events file is
/// changed only if it ends in what is left of an unfinished write and loads without it:
/// then that end is cut off.
public enum RecordingRecovery {
    /// Whether this run of ClipCut is recording into `package`, or gave up on its movie writer,
    /// which may still write to it. `recover` refuses such a package. Changes nothing, and knows
    /// nothing of a recording made by another copy of ClipCut or on another Mac.
    public static func isBeingWritten(_ package: URL) -> Bool { PackageFolder.isBeingWritten(at: package) }

    /// Makes a project for the movie in `package` and writes it there. No project is written
    /// when this throws.
    @discardableResult
    public static func recover(_ package: URL) async throws(RecoveryError) -> Project {
        let folder = try open(package)
        let events = Events(in: folder)
        let project = try await project(in: folder, events: events.all)
        guard let data = try? ProjectFile.encode(project) else { throw .writeFailed("the project cannot be stored") }
        if let cut = events.cut, !folder.cutEvents(from: cut.size, to: cut.length) {
            throw .writeFailed("the unfinished end of the events file could not be cut off")
        }
        do {
            try folder.writeProject(data, replacing: false)
        } catch {
            if folder.hasProject { throw .hasProject }
            if case .writeFailed(let detail, _) = error { throw .writeFailed(detail) }
            throw .writeFailed(error.description)
        }
        return project
    }

    /// Moves a recording that was cut short to the Trash instead, also one without a movie.
    /// Returns where it is then, if macOS says. The recording has not moved when this throws.
    @discardableResult
    public static func moveToTrash(_ package: URL) throws(RecoveryError) -> URL? {
        try openUnfinished(package).moveToTrash()
    }

    /// Opens a package that has no project and that nothing in this run of ClipCut writes to.
    private static func openUnfinished(_ package: URL) throws(RecoveryError) -> PackageFolder {
        guard let folder = PackageFolder(opening: package) else { throw .notARecording }
        // Asked first, because a recording's project is written before the recording ends.
        if folder.isBeingWritten { throw .beingWritten }
        if folder.hasProject { throw .hasProject }
        return folder
    }

    private static func open(_ package: URL) throws(RecoveryError) -> PackageFolder {
        let folder = try openUnfinished(package)
        switch folder.movie {
        case .missing: throw .noMovie
        case .somethingElse: throw .unreadableMovie("it is not a file")
        case .file: break
        }
        return folder
    }

    private static func project(
        in folder: PackageFolder, events: [InputEvent]
    ) async throws(RecoveryError) -> Project {
        let movie = try await Movie(in: folder)
        // As a recording does, only names an events file that has events.
        var project = Project(
            recording: Recording(
                video: Recorder.videoPath, events: events.isEmpty ? nil : Recorder.eventsPath, pixelWidth: movie.width,
                pixelHeight: movie.height),
            duration: movie.duration)
        project.zoom.regions = ZoomPlanner.regions(for: events, in: project)
        // Both files were read by path, so the path must have led to this package throughout.
        guard folder.isAtItsPath, folder.movie == .file else {
            throw .unreadableMovie("the recording was moved while it was being read")
        }
        guard project.validate().isEmpty else {
            throw .unreadableMovie("it does not make a valid project")
        }
        return project
    }

    /// The pointer events a recording left.
    private struct Events {
        /// None if the file does not load, also without an unfinished end. The recording then
        /// opens without a pointer, and the file is left as it is.
        private(set) var all: [InputEvent] = []
        /// Where to cut the file, and the size it had, if it loads only without its end.
        private(set) var cut: (size: Int, length: Int)?

        /// How far from the end of the file an unfinished write is looked for: about a minute
        /// of a pointer that never rests, longer than the system waits to put data on disk.
        private static let reach = 1024 * 1024

        init(in folder: PackageFolder) {
            let file = folder.url.appendingPathComponent(Recorder.eventsPath)
            guard let data = try? BoundedFile.contents(of: file, limit: InputEventLog.maxSize) else { return }
            // Found first, so that a long file is only read once.
            let length = Self.lengthOfWholeLines(in: data)
            guard let events = try? InputEventLog.decode(data.prefix(length ?? data.count)) else { return }
            all = events
            if let length { cut = (data.count, length) }
        }

        /// The length of the file up to the end of its last event, or `nil` if nothing but blank
        /// lines follows that event or there is none within `reach`.
        private static func lengthOfWholeLines(in data: Data) -> Int? {
            let decoder = JSONDecoder()
            var end = data.endIndex
            while data.endIndex - end <= reach {
                let start = data[..<end].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
                let line = data[start..<end]
                if !line.isEmpty, line.count <= InputEventLog.maxLineLength,
                    let event = try? decoder.decode(InputEvent.self, from: line), event.isValid
                {
                    // Blank lines load, so they are no reason to cut.
                    let isWhole = data[end...].allSatisfy { $0 == 0x0A || $0 == 0x0D || $0 == 0x20 }
                    // The line break belongs to the event.
                    return isWhole ? nil : end + 1 - data.startIndex
                }
                guard start > data.startIndex else { return nil }
                end = start - 1
            }
            return nil
        }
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
                guard isSelfContained else { throw RecoveryError.unreadableMovie("it keeps frames in another file") }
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

import AVFoundation
import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// What the recorder does when the package's path stops leading to the folder it made.
@Suite(.movieTurn) struct RecorderPackagePathTests {
    let files = FileManager.default
    let patient = Recorder.Settings(dropsFramesWhenBusy: false)

    func frames(_ count: Int) async throws -> [CaptureFrame] {
        var frames: [CaptureFrame] = []
        let source = try SyntheticCaptureSource(.init(width: 320, height: 180, framesPerSecond: 30, frameCount: count))
        for try await sample in try await source.start() {
            if case .frame(let frame) = sample { frames.append(frame) }
        }
        return frames
    }

    func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = files.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try await body(folder)
    }

    /// An earlier recording's package, with a movie and a project that must not be touched.
    func makeEarlierPackage(in folder: URL) throws -> URL {
        let earlier = folder.appendingPathComponent("earlier.clipcut")
        try files.createDirectory(at: earlier.appendingPathComponent("media"), withIntermediateDirectories: true)
        try Data("MOVIE".utf8).write(to: earlier.appendingPathComponent("media/screen.mov"))
        try Data("PROJECT".utf8).write(to: earlier.appendingPathComponent("project.json"))
        return earlier
    }

    func isUntouched(_ earlier: URL) -> Bool {
        (try? Data(contentsOf: earlier.appendingPathComponent("media/screen.mov"))) == Data("MOVIE".utf8)
            && (try? Data(contentsOf: earlier.appendingPathComponent("project.json"))) == Data("PROJECT".utf8)
            && (try? files.contentsOfDirectory(atPath: earlier.path).count) == 2
    }

    /// As on some network shares, which give a new folder a mode of their own.
    @Test func aFolderThatOpensThePackageToOthersIsLeftWithoutIt() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            #expect(throws: RecordingError.self) {
                try PackageFolder(creatingAt: package, whenMade: { chmod(package.path, 0o755) })
            }
            let left = try files.contentsOfDirectory(atPath: folder.path)
            #expect(left.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aPackageReplacedAsItIsMadeIsNotRemoved(_ byALink: Bool) async throws {
        try await withFolder { folder in
            let earlier = try makeEarlierPackage(in: folder)
            let package = folder.appendingPathComponent("new.clipcut")
            #expect(throws: RecordingError.self) {
                try PackageFolder(
                    creatingAt: package,
                    whenMade: {
                        try? files.removeItem(at: package)
                        if byALink {
                            try? files.createSymbolicLink(at: package, withDestinationURL: earlier)
                        } else {
                            try? files.copyItem(at: earlier, to: package)
                            chmod(package.path, 0o755)
                        }
                    })
            }
            #expect(isUntouched(earlier))
            #expect(isUntouched(package))
        }
    }

    @Test func aFailedStartRemovesNothingOutsideTheNewPackage() async throws {
        try await withFolder { folder in
            let earlier = try makeEarlierPackage(in: folder)
            let package = folder.appendingPathComponent("new.clipcut")
            let aside = folder.appendingPathComponent("aside")
            let source = ScriptedSource(frames: []) { () throws(CaptureError) in
                // While start() waits, the path comes to mean the earlier package.
                try? FileManager.default.moveItem(at: package, to: aside)
                try? FileManager.default.createSymbolicLink(at: package, withDestinationURL: earlier)
                throw .permissionDenied
            }
            await #expect(throws: RecordingError.capture(.permissionDenied)) {
                try await Recorder.record(source, to: package)
            }
            #expect(isUntouched(earlier))
            // The media folder this recording made is gone from where it now is.
            #expect(try files.contentsOfDirectory(atPath: aside.path).isEmpty)
        }
    }

    @Test func theMovieIsNotWrittenIntoAFolderTheRecorderDidNotMake() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let source = ScriptedSource(frames: try await frames(6)) {
                // Before the first frame, a folder made by someone else takes the package's place.
                try? FileManager.default.moveItem(at: package, to: folder.appendingPathComponent("aside"))
                try? FileManager.default.createDirectory(
                    at: package.appendingPathComponent("media"), withIntermediateDirectories: true)
            }
            await #expect(throws: RecordingError.packageMoved) {
                try await Recorder.record(source, to: package, settings: patient)
            }
            #expect(try files.subpathsOfDirectory(atPath: package.path) == ["media"])
        }
    }

    @Test func savingTheProjectReplacesNothingOutsideTheNewPackage() async throws {
        try await withFolder { folder in
            let earlier = try makeEarlierPackage(in: folder)
            let package = folder.appendingPathComponent("new.clipcut")
            let aside = folder.appendingPathComponent("aside.clipcut")
            let source = ScriptedSource(frames: try await frames(6), hookBeforeFrame: 3) {
                // Part-way through, the path comes to mean the earlier package.
                try? FileManager.default.moveItem(at: package, to: aside)
                try? FileManager.default.createSymbolicLink(at: package, withDestinationURL: earlier)
            }
            let outcome = try await Recorder.record(source, to: package, settings: patient)
            #expect(isUntouched(earlier))
            // The recording finished in the folder it started in.
            #expect(outcome.writtenFrames == 6)
            #expect(try ProjectFile.load(package: aside) == outcome.project)
        }
    }

    @Test func renamingThePackageWhileRecordingKeepsOnePackage() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let renamed = folder.appendingPathComponent("renamed.clipcut")
            let source = ScriptedSource(frames: try await frames(6), hookBeforeFrame: 3) {
                try? FileManager.default.moveItem(at: package, to: renamed)
            }
            let outcome = try await Recorder.record(source, to: package, settings: patient)
            #expect(!files.fileExists(atPath: package.path))
            #expect(try ProjectFile.load(package: renamed) == outcome.project)
            #expect(
                try files.subpathsOfDirectory(atPath: renamed.path).sorted() == [
                    "media", "media/screen.mov", "project.json",
                ])
        }
    }

    @Test func aMovieOpenedOutsideThePackageEndsTheRecordingAtItsFirstFrame() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let aside = folder.appendingPathComponent("aside")
            let other = folder.appendingPathComponent("other")
            var settings = patient
            // Another folder is at the package's path only while the writer opens the movie.
            settings.whenMovieOpens = { opened in
                let files = FileManager.default
                if opened {
                    try? files.moveItem(at: package, to: other)
                    try? files.moveItem(at: aside, to: package)
                } else {
                    try? files.moveItem(at: package, to: aside)
                    try? files.createDirectory(
                        at: package.appendingPathComponent("media"), withIntermediateDirectories: true)
                }
            }
            let askedForMore = Mutex(false)
            let source = ScriptedSource(frames: try await frames(6), hookBeforeFrame: 1) {
                askedForMore.withLock { $0 = true }
            }
            await #expect(throws: RecordingError.packageMoved) {
                try await Recorder.record(source, to: package, settings: settings)
            }
            // The recording ended on its first frame, before any more could follow it out.
            #expect(!askedForMore.withLock { $0 })
            #expect(files.fileExists(atPath: other.appendingPathComponent("media").path))
            #expect(!files.fileExists(atPath: package.path))
        }
    }

    @Test func aRecordingEndedBecauseItsPackageMovedRemovesNothingAtThePath() async throws {
        try await withFolder { folder in
            let earlier = try makeEarlierPackage(in: folder)
            let package = folder.appendingPathComponent("new.clipcut")
            let aside = folder.appendingPathComponent("aside")
            var settings = patient
            // Once the movie is open, the path comes to mean the earlier package.
            settings.whenMovieOpens = { opened in
                guard opened else { return }
                try? FileManager.default.moveItem(at: package, to: aside)
                try? FileManager.default.createSymbolicLink(at: package, withDestinationURL: earlier)
            }
            let source = ScriptedSource(frames: try await frames(6))
            await #expect(throws: RecordingError.packageMoved) {
                try await Recorder.record(source, to: package, settings: settings)
            }
            #expect(isUntouched(earlier))
            // The movie this recording made is gone from where its package now is.
            #expect(try files.contentsOfDirectory(atPath: aside.path).isEmpty)
        }
    }

    @Test func theMovieIsAPrivateFileFromItsFirstFrame() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let movie = package.appendingPathComponent(Recorder.videoPath)
            let modeAfterFirstFrame = Mutex<Int?>(nil)
            let source = ScriptedSource(frames: try await frames(6), hookBeforeFrame: 1) {
                let attributes = try? FileManager.default.attributesOfItem(atPath: movie.path)
                modeAfterFirstFrame.withLock { $0 = attributes?[.posixPermissions] as? Int }
            }
            _ = try await Recorder.record(source, to: package, settings: patient)
            #expect(modeAfterFirstFrame.withLock { $0 } == 0o600)
        }
    }

    @Test func aMovieReplacedByALinkStopsTheProjectBeingSaved() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let movie = package.appendingPathComponent(Recorder.videoPath)
            let elsewhere = folder.appendingPathComponent("elsewhere.mov")
            let source = ScriptedSource(frames: try await frames(6), hookBeforeFrame: 3) {
                try? FileManager.default.moveItem(at: movie, to: elsewhere)
                try? FileManager.default.createSymbolicLink(at: movie, withDestinationURL: elsewhere)
            }
            await #expect(throws: RecordingError.packageMoved) {
                try await Recorder.record(source, to: package, settings: patient)
            }
            #expect(!files.fileExists(atPath: package.appendingPathComponent("project.json").path))
        }
    }
}

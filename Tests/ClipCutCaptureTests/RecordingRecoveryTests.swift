import AVFoundation
import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// Making the project of a recording that was cut short.
@Suite(.movieTurn) struct RecordingRecoveryTests {
    let files = FileManager.default
    let patient = Recorder.Settings(dropsFramesWhenBusy: false)
    let videoPath = "media/screen.mov"

    func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = files.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try await body(folder)
    }

    /// Clicks at 0.1 s and 4 s, which plan two zooms.
    func source(
        frames: Int? = 150, pacing: SyntheticCaptureSource.Pacing = .immediate
    ) throws -> SyntheticCaptureSource {
        try SyntheticCaptureSource(
            .init(
                width: 320, height: 180, framesPerSecond: 30, frameCount: frames,
                pointerEvents: [
                    InputEvent(time: .milliseconds(100), kind: .press(.left, x: 10, y: 10)),
                    InputEvent(time: .milliseconds(160), kind: .release(.left, x: 10, y: 10)),
                    InputEvent(time: .milliseconds(4_000), kind: .press(.left, x: 50, y: 10)),
                ], pacing: pacing))
    }

    /// A package with a whole movie and events file, and no project. Returns the project it had.
    func cutShort(_ package: URL, frames: Int = 150) async throws -> Project {
        let outcome = try await Recorder.record(try source(frames: frames), to: package, settings: patient)
        try files.removeItem(at: package.appendingPathComponent("project.json"))
        return outcome.project
    }

    func contents(_ folder: URL) throws -> [String] { try files.subpathsOfDirectory(atPath: folder.path).sorted() }

    func length(_ movie: URL) async throws -> Double { try await AVURLAsset(url: movie).load(.duration).seconds }

    @Test func theProjectIsTheOneTheRecordingWouldHaveSaved() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            let lost = try await cutShort(package)
            // What a crash while the project was being written leaves.
            try Data("{".utf8).write(to: package.appendingPathComponent(".project.json.partial"))

            let project = try await RecordingRecovery.recover(package)
            #expect(try ProjectFile.load(package: package) == project)
            #expect(project.recording == lost.recording)
            #expect(project.recording.events == "events.jsonl")
            #expect(project.zoom.regions.count == 2)
            #expect(project.zoom.regions.map(\.range.start) == lost.zoom.regions.map(\.range.start))
            #expect(project.zoom.isEnabled == lost.zoom.isEnabled)
            #expect(abs(project.timeline.sourceDuration.seconds - lost.timeline.sourceDuration.seconds) < 0.001)
            let saved = package.appendingPathComponent("project.json").path
            #expect(try files.attributesOfItem(atPath: saved)[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func aCopyOfAMovieStillBeingWrittenIsRecovered() async throws {
        try await withFolder { folder in
            let live = folder.appendingPathComponent("live.clipcut")
            let package = folder.appendingPathComponent("killed.clipcut")
            let source = try source(frames: nil, pacing: .realTime)
            var settings = patient
            settings.fragmentInterval = .milliseconds(250)
            let hasEnded = Atomic(false)
            let recording = Task { [settings] in
                defer { hasEnded.store(true, ordering: .relaxed) }
                return try await Recorder.record(source, to: live, settings: settings)
            }

            // The package as it is on disk now is what a killed app would leave.
            let movie = package.appendingPathComponent(videoPath)
            var playable = 0.0
            while playable < 0.5 {
                if hasEnded.load(ordering: .relaxed) {
                    _ = try await recording.value
                    Issue.record("the recording ended before a copy of it played")
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
                try? files.removeItem(at: package)
                guard (try? files.copyItem(at: live, to: package)) != nil else { continue }
                playable = (try? await length(movie)) ?? 0
            }
            // The one being recorded is left alone.
            await #expect(throws: RecoveryError.beingWritten) { try await RecordingRecovery.recover(live) }
            #expect(RecordingRecovery.isBeingWritten(live))
            #expect(!RecordingRecovery.isBeingWritten(package))
            let link = folder.appendingPathComponent("link.clipcut")
            try files.createSymbolicLink(at: link, withDestinationURL: live)
            #expect(RecordingRecovery.isBeingWritten(link))
            await source.stop()
            let whole = try await recording.value.project
            #expect(!RecordingRecovery.isBeingWritten(live))

            let project = try await RecordingRecovery.recover(package)
            #expect(try ProjectFile.load(package: package) == project)
            #expect(project.validate().isEmpty)
            #expect(project.recording.pixelWidth == 320)
            #expect(project.recording.pixelHeight == 180)
            #expect(abs(project.timeline.sourceDuration.seconds - playable) < 0.001)
            #expect(project.timeline.sourceDuration <= whole.timeline.sourceDuration)

            // A movie that ends in part of a fragment plays up to the one before it.
            let torn = folder.appendingPathComponent("torn.clipcut")
            try files.copyItem(at: package, to: torn)
            try files.removeItem(at: torn.appendingPathComponent("project.json"))
            let handle = try FileHandle(forWritingTo: torn.appendingPathComponent(videoPath))
            try handle.truncate(atOffset: try handle.seekToEnd() - 200)
            try handle.close()
            let shorter = try await RecordingRecovery.recover(torn)
            #expect(shorter.timeline.sourceDuration > .zero)
            #expect(shorter.timeline.sourceDuration <= project.timeline.sourceDuration)
        }
    }

    @Test func aProjectThatIsThereIsNeverReplaced() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("whole.clipcut")
            let file = package.appendingPathComponent("project.json")
            _ = try await cutShort(package, frames: 6)
            // A project that cannot be read may be a newer version's. A link may lead to one.
            try Data("newer".utf8).write(to: file)
            await #expect(throws: RecoveryError.hasProject) { try await RecordingRecovery.recover(package) }
            #expect(try Data(contentsOf: file) == Data("newer".utf8))

            let held = try #require(PackageFolder(opening: package))
            #expect(throws: RecordingError.self) { try held.writeProject(Data("{}".utf8), replacing: false) }
            #expect(try Data(contentsOf: file) == Data("newer".utf8))
            #expect(try contents(package) == ["events.jsonl", "media", videoPath, "project.json"])

            try files.removeItem(at: file)
            try files.createSymbolicLink(atPath: file.path, withDestinationPath: "nowhere")
            await #expect(throws: RecoveryError.hasProject) { try await RecordingRecovery.recover(package) }
        }
    }

    @Test func aMovieThatCannotBeReadIsRefusedAndNothingIsWritten() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("bad.clipcut")
            let movie = package.appendingPathComponent(videoPath)
            _ = try await cutShort(package, frames: 6)
            let aside = folder.appendingPathComponent("aside.mov")
            try files.moveItem(at: movie, to: aside)

            await #expect(throws: RecoveryError.noMovie) { try await RecordingRecovery.recover(package) }

            try files.createSymbolicLink(at: movie, withDestinationURL: aside)
            await #expect(throws: RecoveryError.unreadableMovie("it is not a file")) {
                try await RecordingRecovery.recover(package)
            }

            try files.removeItem(at: movie)
            try Data("not a movie".utf8).write(to: movie)
            await expectUnreadable(package)

            // A movie that only lists where another file keeps its frames.
            try files.removeItem(at: movie)
            try Data().write(to: movie)
            let outside = AVURLAsset(url: aside)
            let reference = try AVMutableMovie(settingsFrom: nil, options: nil)
            let whole = CMTimeRange(start: .zero, duration: try await outside.load(.duration))
            try reference.insertTimeRange(whole, of: outside, at: .zero, copySampleData: false)
            try reference.writeHeader(to: movie, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)
            await #expect(throws: RecoveryError.unreadableMovie("it keeps frames in another file")) {
                try await RecordingRecovery.recover(package)
            }
            #expect(try contents(package) == ["events.jsonl", "media", videoPath])
        }
    }

    private func expectUnreadable(_ package: URL) async {
        do {
            try await RecordingRecovery.recover(package)
            Issue.record("a file that is not a movie was recovered")
        } catch .unreadableMovie {
        } catch {
            Issue.record(error)
        }
    }

    @Test func eventsThatDoNotLoadAreLeftOutAndLeftAlone() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            _ = try await cutShort(package)
            let events = package.appendingPathComponent("events.jsonl")
            let whole = String(decoding: try Data(contentsOf: events), as: UTF8.self)
            let lines = whole.split(separator: "\n").map(String.init)
            // The last event has no line break, as another tool may leave it.
            let newer = whole.dropLast().replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
            #expect(newer != whole.dropLast())
            let badInside = ([lines[0], "{}"] + lines.dropFirst()).joined(separator: "\n")
            for text in [
                "not events", newer, newer + "\n{\"t\":12", badInside, badInside + "\n{\"t\":12", lines[0] + "\n{",
            ] {
                try Data(text.utf8).write(to: events)
                let project = try await RecordingRecovery.recover(package)
                #expect(project.recording.events == nil)
                #expect(project.zoom.regions.isEmpty)
                #expect(try Data(contentsOf: events) == Data(text.utf8))
                try files.removeItem(at: package.appendingPathComponent("project.json"))
            }
        }
    }

    @Test func eventsThatEndInAnUnfinishedWriteAreKeptUpToIt() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            let lost = try await cutShort(package)
            let events = package.appendingPathComponent("events.jsonl")
            let whole = try Data(contentsOf: events)
            let ends = [
                Data("{\"t\":123,\"ty".utf8), Data(repeating: 0x78, count: InputEventLog.maxLineLength),
                // Space the file was given for data that never reached the disk.
                Data(count: 100_000), Data(count: 5_000) + Data("\n:10}\n{\"t\"".utf8),
            ]
            for end in ends {
                try (whole + end).write(to: events)
                let project = try await RecordingRecovery.recover(package)
                #expect(project.recording.events == "events.jsonl")
                #expect(project.zoom.regions.count == lost.zoom.regions.count)
                #expect(try Data(contentsOf: events) == whole)
                try files.removeItem(at: package.appendingPathComponent("project.json"))
            }
        }
    }

    @Test func eventsWithBlankLinesAtTheirEndAreLeftAlone() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            _ = try await cutShort(package)
            let events = package.appendingPathComponent("events.jsonl")
            let blank = try Data(contentsOf: events) + Data("\n \r\n".utf8)
            try blank.write(to: events)
            #expect(try await RecordingRecovery.recover(package).recording.events == "events.jsonl")
            #expect(try Data(contentsOf: events) == blank)
        }
    }

    @Test func twoRecoveriesAtOnceMakeOneWholeProject() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            let lost = try await cutShort(package)
            let events = package.appendingPathComponent("events.jsonl")
            let whole = try Data(contentsOf: events)
            try (whole + Data("{\"t\":123,\"ty".utf8)).write(to: events)

            let errors = await withTaskGroup(of: RecoveryError?.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        do throws(RecoveryError) { try await RecordingRecovery.recover(package) } catch { return error }
                        return nil
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            #expect(errors.filter { $0 == nil }.count == 1)
            #expect(errors.filter { $0 == .hasProject }.count == 3)
            let project = try ProjectFile.load(package: package)
            #expect(project.recording == lost.recording)
            #expect(project.zoom.regions.count == lost.zoom.regions.count)
            #expect(try Data(contentsOf: events) == whole)
        }
    }

    @Test func aProjectThatCannotBeWrittenIsSaidOnce() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            _ = try await cutShort(package, frames: 6)
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: package.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package.path) }
            let refused = String(cString: strerror(EACCES))
            await #expect(throws: RecoveryError.writeFailed(refused)) { try await RecordingRecovery.recover(package) }
        }
    }

    @Test func onlyAPackageIsOpened() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("cut.clipcut")
            await #expect(throws: RecoveryError.notARecording) { try await RecordingRecovery.recover(package) }
            _ = try await cutShort(package, frames: 1)

            let other = folder.appendingPathComponent("folder")
            try files.copyItem(at: package, to: other)
            await #expect(throws: RecoveryError.notARecording) { try await RecordingRecovery.recover(other) }

            // A package whose media folder is somewhere else.
            let linked = folder.appendingPathComponent("linked.clipcut")
            try files.createDirectory(at: linked, withIntermediateDirectories: false)
            try files.createSymbolicLink(
                at: linked.appendingPathComponent("media"), withDestinationURL: package.appendingPathComponent("media"))
            await #expect(throws: RecoveryError.notARecording) { try await RecordingRecovery.recover(linked) }

            // A link to a package is a way to the package. Its one frame is enough.
            let link = folder.appendingPathComponent("link.clipcut")
            try files.createSymbolicLink(at: link, withDestinationURL: package)
            #expect(try await RecordingRecovery.recover(link).timeline.sourceDuration > .zero)
            #expect(files.fileExists(atPath: package.appendingPathComponent("project.json").path))
        }
    }

    /// macOS opens a package whatever the capitals in its name.
    @Test(arguments: ["Loud.CLIPCUT", "Mixed.ClipCut"])
    func capitalsInTheExtensionDoNotMatter(name: String) async throws {
        try await withFolder { folder in
            let recorded = folder.appendingPathComponent("recorded.clipcut")
            let lost = try await cutShort(recorded, frames: 6)
            let package = folder.appendingPathComponent(name)
            try files.moveItem(at: recorded, to: package)
            let project = try await RecordingRecovery.recover(package)
            #expect(project.recording == lost.recording)
            #expect(try ProjectFile.load(package: package) == project)
        }
    }

    @Test func aPackageWhoseWriterStoppedAnsweringIsNotRecoveredInTheSameRun() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            defer { stuck.signal() }
            var limited = patient
            limited.finishLimit = .milliseconds(300)
            limited.whenMovieFinishes = { stuck.wait() }
            let settings = limited
            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering", movieKept: true)) {
                try await Recorder.record(try source(frames: 6), to: package, settings: settings)
            }
            await #expect(throws: RecoveryError.beingWritten) { try await RecordingRecovery.recover(package) }
            // Also under another name.
            let renamed = folder.appendingPathComponent("renamed.clipcut")
            try files.moveItem(at: package, to: renamed)
            await #expect(throws: RecoveryError.beingWritten) { try await RecordingRecovery.recover(renamed) }
            #expect(RecordingRecovery.isBeingWritten(renamed))
            #expect(!RecordingRecovery.isBeingWritten(package))
            #expect(!files.fileExists(atPath: renamed.appendingPathComponent("project.json").path))
            #expect(throws: RecoveryError.beingWritten) { try RecordingRecovery.moveToTrash(renamed) }
            #expect(files.fileExists(atPath: renamed.appendingPathComponent(videoPath).path))
        }
    }

    @Test func aCutShortRecordingGoesToTheTrashWhole() async throws {
        try await withFolder { folder in
            // Its own name, to be found by hand if the test fails to remove it.
            let package = folder.appendingPathComponent("ClipCut test \(UUID().uuidString).clipcut")
            _ = try await cutShort(package, frames: 6)
            let before = try contents(package)
            let inTrash = try #require(try RecordingRecovery.moveToTrash(package))
            defer { try? files.removeItem(at: inTrash) }
            #expect(!files.fileExists(atPath: package.path))
            #expect(try contents(inTrash) == before)
            #expect(throws: RecoveryError.notARecording) { try RecordingRecovery.moveToTrash(package) }
        }
    }

    @Test func aRecordingSaysWhereItsPackageIsNow() async throws {
        try await withFolder { folder in
            let recorded = RecordedPackage()
            #expect(recorded.currentURL == nil)
            let package = folder.appendingPathComponent("first.clipcut")
            _ = try await Recorder.record(
                try source(frames: 6), to: package, settings: patient, recorded: recorded)
            #expect(recorded.currentURL?.lastPathComponent == "first.clipcut")
            try files.moveItem(at: package, to: folder.appendingPathComponent("renamed.clipcut"))
            #expect(recorded.currentURL?.lastPathComponent == "renamed.clipcut")
        }
    }

    @Test func aRecordingWithAProjectIsNotMovedToTheTrash() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("whole.clipcut")
            _ = try await Recorder.record(try source(frames: 6), to: package, settings: patient)
            #expect(throws: RecoveryError.hasProject) { try RecordingRecovery.moveToTrash(package) }
            // Held before it was moved, and another one is at its path now.
            try files.removeItem(at: package.appendingPathComponent("project.json"))
            let held = try #require(PackageFolder(opening: package))
            let moved = folder.appendingPathComponent("moved.clipcut")
            try files.moveItem(at: package, to: moved)
            try files.copyItem(at: moved, to: package)
            #expect(throws: RecoveryError.self) { try held.moveToTrash() }
            #expect(try contents(package) == contents(moved))
        }
    }

    @Test func emptyFoldersAreSaidToHaveNoMovie() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("empty.clipcut")
            let media = package.appendingPathComponent("media")
            try files.createDirectory(at: media, withIntermediateDirectories: true)
            await #expect(throws: RecoveryError.noMovie) { try await RecordingRecovery.recover(package) }
            #expect(try contents(package) == ["media"])
            let inTrash = try #require(try RecordingRecovery.moveToTrash(package))
            defer { try? files.removeItem(at: inTrash) }
            #expect(!files.fileExists(atPath: package.path))
        }
    }
}

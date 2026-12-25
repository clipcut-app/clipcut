import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// Throwing a recording away after it has ended.
@Suite(.movieTurn) struct RecordedPackageTests {
    let files = FileManager.default
    let patient = Recorder.Settings(dropsFramesWhenBusy: false)
    let recorded = RecordedPackage()

    func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = files.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try await body(folder)
    }

    /// Six frames and a click, so the package gets every file a recording writes.
    func source() throws -> SyntheticCaptureSource {
        try SyntheticCaptureSource(
            .init(
                width: 320, height: 180, framesPerSecond: 30, frameCount: 6,
                pointerEvents: [
                    InputEvent(time: .milliseconds(20), kind: .press(.left, x: 10, y: 10)),
                    InputEvent(time: .milliseconds(60), kind: .release(.left, x: 10, y: 10)),
                ]))
    }

    let whole = ["events.jsonl", "media", "media/screen.mov", "project.json"]

    func contents(_ folder: URL) throws -> [String] { try files.subpathsOfDirectory(atPath: folder.path).sorted() }

    /// The system names a temporary folder with and without `/private` in front.
    func isSame(_ url: URL?, _ other: URL) -> Bool {
        url?.resolvingSymlinksInPath().path == other.resolvingSymlinksInPath().path
    }

    @Test func nothingIsLeftOfASavedRecording() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            #expect(try contents(package) == whole)
            #expect(recorded.remove() == nil)
            #expect(try contents(folder).isEmpty)
            #expect(recorded.remove() == nil, "again")
        }
    }

    @Test func aRecordingThatWillBeRemovedDoesNotWaitForABusyEncoder() async throws {
        try await withFolder { folder in
            var frames: [CaptureFrame] = []
            for try await sample in try await source().start() {
                if case .frame(let frame) = sample { frames.append(frame) }
            }
            // From the last frame on the encoder is too busy, and the recording is unwanted.
            let encoder = BusyEncoder()
            let timesAsked = Atomic(0)
            var scripted = ScriptedSource(frames: frames, hookBeforeFrame: frames.count - 1)
            scripted.isReadyForHook = { encoder.hasTakenFirst }
            scripted.hook = { [recorded] in
                recorded.willBeRemoved()
                encoder.isBusy.store(true, ordering: .relaxed)
            }
            let source = scripted
            var live = Recorder.Settings()
            live.holdsEncoderBusy = {
                guard encoder.isHeld() else { return false }
                timesAsked.add(1, ordering: .relaxed)
                return true
            }
            let settings = live
            _ = try await Recorder.record(
                source, to: folder.appendingPathComponent("new.clipcut"), settings: settings, recorded: recorded)
            // At most once when the frame came and once at the end: the real encoder can be busy
            // as well, and is then not asked further. Waiting asks every millisecond.
            let asked = timesAsked.load(ordering: .relaxed)
            #expect(asked <= 2)
            #expect(recorded.remove() == nil)
            #expect(try contents(folder).isEmpty)
        }
    }

    @Test func aPackageAlreadyAtTheDestinationIsNotTouched() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("earlier.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient)
            await #expect(throws: RecordingError.destinationExists) {
                try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            }
            #expect(recorded.remove() == nil)
            #expect(try contents(package) == whole)
        }
    }

    @Test func aRenamedPackageIsLeftWhereItIs() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let renamed = folder.appendingPathComponent("renamed.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            try files.moveItem(at: package, to: renamed)
            #expect(isSame(recorded.remove(), renamed))
            // Another recording has the old path by now.
            _ = try await Recorder.record(try source(), to: package, settings: patient)
            #expect(isSame(recorded.remove(), renamed))
            #expect(try contents(renamed) == whole)
            #expect(try contents(package) == whole)
        }
    }

    @Test func aLinkInPlaceOfThePackageIsNotFollowed() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let renamed = folder.appendingPathComponent("renamed.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            try files.moveItem(at: package, to: renamed)
            try files.createSymbolicLink(at: package, withDestinationURL: renamed)
            #expect(isSame(recorded.remove(), renamed))
            #expect(try contents(renamed) == whole)
        }
    }

    @Test func aPackageThatIsAlreadyGoneIsNotReported() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            try files.removeItem(at: package)
            #expect(recorded.remove() == nil)
        }
    }

    @Test func aMovieThatCannotBeRemovedLeavesAWholeRecording() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let media = package.appendingPathComponent("media").path
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            #expect(chmod(media, 0o500) == 0)
            #expect(isSame(recorded.remove(), package))
            #expect(try contents(package) == whole)
            #expect(chmod(media, 0o700) == 0)
            #expect(recorded.remove() == nil)
            #expect(try contents(folder).isEmpty)
        }
    }

    @Test func aFileSomeoneElsePutInThePackageStaysAndIsReported() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            try Data("notes".utf8).write(to: package.appendingPathComponent("notes.txt"))
            #expect(isSame(recorded.remove(), package))
            #expect(try contents(package) == (whole + ["notes.txt"]).sorted())
        }
    }

    @Test func filesTheSystemAddsDoNotKeepThePackage() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            _ = try await Recorder.record(try source(), to: package, settings: patient, recorded: recorded)
            for name in [".DS_Store", "media/.DS_Store", "media/._screen.mov"] {
                try Data("system".utf8).write(to: package.appendingPathComponent(name))
            }
            #expect(recorded.remove() == nil)
            #expect(try contents(folder).isEmpty)
        }
    }

    @Test func aRecordingWithNoFramesLeavesNothingToRemove() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            await #expect(throws: RecordingError.noFrames) {
                try await Recorder.record(ScriptedSource(frames: []), to: package, recorded: recorded)
            }
            #expect(recorded.remove() == nil)
            let left = try contents(folder)
            #expect(left.isEmpty)
        }
    }

    /// The recorder removes its folders when it filmed nothing, but a file the Finder has added
    /// by then keeps the package, without its media folder.
    @Test func aPackageWithNoMediaFolderLeftIsRemoved() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("new.clipcut")
            let made = try PackageFolder(creatingAt: package)
            recorded.hold(made)
            try Data("system".utf8).write(to: package.appendingPathComponent(".DS_Store"))
            made.removeFolders()
            #expect(try contents(package) == [".DS_Store"])
            #expect(recorded.remove() == nil)
            #expect(try contents(folder).isEmpty)
        }
    }

    /// The writer may still open its movie by path, so the path must not come to mean another
    /// recording's package.
    @Test func aPackageWhoseWriterStoppedAnsweringKeepsItsEmptyFolders() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            defer { stuck.signal() }
            var limited = patient
            limited.encoderLimit = .milliseconds(300)
            limited.whenMovieOpens = { opened in if !opened { stuck.wait() } }
            let settings = limited
            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering")) {
                try await Recorder.record(try source(), to: package, settings: settings, recorded: recorded)
            }
            #expect(recorded.remove() == nil)
            let left = try contents(package)
            #expect(left == ["media"])
        }
    }

    @Test func theMovieOfAWriterThatStoppedAnsweringIsRemoved() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            defer { stuck.signal() }
            var limited = patient
            limited.finishLimit = .milliseconds(300)
            limited.whenMovieFinishes = { stuck.wait() }
            let settings = limited
            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering", movieKept: true)) {
                try await Recorder.record(try source(), to: package, settings: settings, recorded: recorded)
            }
            #expect(try contents(package).contains("media/screen.mov"))
            #expect(recorded.remove() == nil)
            let left = try contents(package)
            #expect(left == ["media"])
        }
    }

    /// The writer goes on after the recording has been thrown away, and opens its movie then.
    @Test func aWriterThatAnswersAfterItsRecordingIsRemovedLeavesNoMovie() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            let hasOpened = Atomic(false)
            var limited = patient
            limited.encoderLimit = .milliseconds(300)
            limited.whenMovieOpens = { opened in
                if opened { hasOpened.store(true, ordering: .relaxed) } else { stuck.wait() }
            }
            let settings = limited
            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering")) {
                try await Recorder.record(try source(), to: package, settings: settings, recorded: recorded)
            }
            #expect(recorded.remove() == nil)
            stuck.signal()
            while !hasOpened.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(5)) }
            // The movie is there for a moment. The room is for a busy Mac.
            let opened = ContinuousClock.now
            while try contents(package) != ["media"], ContinuousClock.now - opened < .seconds(30) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let left = try contents(package)
            #expect(left == ["media"])
        }
    }

    @Test func aRenamedPackageWhoseWriterStoppedAnsweringIsLeftAndReported() async throws {
        try await withFolder { folder in
            let package = folder.appendingPathComponent("stuck.clipcut")
            let renamed = folder.appendingPathComponent("renamed.clipcut")
            let stuck = DispatchSemaphore(value: 0)
            defer { stuck.signal() }
            var limited = patient
            limited.finishLimit = .milliseconds(300)
            limited.whenMovieFinishes = { stuck.wait() }
            let settings = limited
            await #expect(throws: RecordingError.writeFailed("the encoder stopped answering", movieKept: true)) {
                try await Recorder.record(try source(), to: package, settings: settings, recorded: recorded)
            }
            try files.moveItem(at: package, to: renamed)
            #expect(isSame(recorded.remove(), renamed))
            #expect(try contents(renamed).contains("media/screen.mov"))
        }
    }
}

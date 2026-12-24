import AppKit
import ClipCutCapture
import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutApp

// One at a time: each test writes a movie in real time, so the CI machine never runs many
// movie writers for this suite at once.
@Suite(.serialized, .timeLimit(.minutes(1)), .traced) @MainActor struct CaptureEngineTests {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "CaptureEngineTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// None of the windows other tests open in this process.
    let ownWindows = OwnWindowSharing { [] }

    func engine(
        _ configuration: SyntheticCaptureSource.Configuration = .init(
            width: 320, height: 200, framesPerSecond: 30, pacing: .realTime)
    ) -> CaptureEngine {
        CaptureEngine(folder: folder, ownWindows: ownWindows) { _ throws(CaptureError) in
            try SyntheticCaptureSource(configuration)
        }
    }

    @Test func namesPackagesAsMacOSNamesScreenshots() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_700_864)  // 2026-12-19 17:21:04 UTC
        #expect(CaptureEngine.packageName(at: date, calendar: calendar) == "ClipCut 2026-12-19 at 17.21.04.clipcut")
    }

    @Test func recordsADisplayIntoANewPackage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(await engine.stop()?.isSaved == true)
        let package = try #require(engine.package)
        #expect(package.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
        #expect(!engine.isRecording)
    }

    @Test func aStopThatCannotFinishTheMovieSaysItWasFilmedButNotSaved() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(300))
        // The movie is taken out of the package while it records, so the project cannot be
        // saved next to it when the recording finishes.
        let movie = package.appending(path: "media/screen.mov")
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: movie.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try FileManager.default.removeItem(at: movie)
        #expect(await engine.stop() == .unsaved(.writeFailed))
        #expect(engine.lastError == .packageMoved)
        #expect(!engine.isRecording)
        // The path no longer leads to what was recorded: Show in Finder opens the folder.
        #expect(engine.package == nil)
        #expect(!FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
    }

    @Test func eachRecordingGoesToTheSaveFolderAsItIsThen() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "CaptureEngineTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clips = folder.appending(path: "Clips", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let saveFolder = SaveFolder(
            standard: folder, defaults: defaults, bookmarks: .files(creating: [], resolving: []),
            limit: SaveFolderTests.noLimit)
        let engine = CaptureEngine(folder: folder, saveFolder: saveFolder, ownWindows: ownWindows) {
            _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        func recordedIn() async throws -> String {
            #expect(await engine.start(.display(1)))
            try await Task.sleep(for: .milliseconds(300))
            #expect(await engine.stop()?.isSaved == true)
            return try #require(engine.package).deletingLastPathComponent().lastPathComponent
        }
        try saveFolder.choose(clips)
        #expect(try await recordedIn() == "Clips")
        #expect(engine.folder.lastPathComponent == "Clips")
        #expect(engine.skippedFolder == nil)
        // Gone by the next recording, which is saved all the same.
        try FileManager.default.removeItem(at: clips)
        #expect(try await recordedIn() == folder.lastPathComponent)
        #expect(engine.skippedFolder?.lastPathComponent == "Clips")
        // Back at the standard folder, nothing is skipped.
        saveFolder.reset()
        #expect(try await recordedIn() == folder.lastPathComponent)
        #expect(engine.skippedFolder == nil)
    }

    @Test func aFolderThatRefusesTheRecordingGivesWayToTheStandardOne() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (saveFolder, clips, forget) = try chosenFolder(remaking: { made in
            // Asked for again once the folder has passed every check, so it turns read-only
            // just before the recording is made in it.
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: made.path)
        })
        defer { forget() }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: clips.path) }
        let engine = CaptureEngine(folder: folder, saveFolder: saveFolder, ownWindows: ownWindows) {
            _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        #expect(await engine.start(.display(1)))
        #expect(engine.folder == folder)
        #expect(engine.skippedFolder?.lastPathComponent == "Clips")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await engine.stop()?.isSaved == true)
        let package = try #require(engine.package)
        #expect(package.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: clips.path).isEmpty)
        #expect(saveFolder.isChosen)
    }

    @Test(arguments: [false, true])
    func calledOffWhileLookingForTheFolderKeepsTheLastRecording(_ quitting: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let answers = DispatchSemaphore(value: 0)
        let (looks, look) = AsyncStream.makeStream(of: Void.self)
        let (saveFolder, _, forget) = try chosenFolder(resolving: {
            look.yield()
            answers.wait()
        })
        defer { forget() }
        defer { answers.signal() }
        let engine = CaptureEngine(folder: folder, saveFolder: saveFolder, ownWindows: ownWindows) {
            _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        answers.signal()
        #expect(await engine.start(.display(1)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(await engine.stop()?.isSaved == true)
        let last = try #require(engine.package)

        // The folder doesn't answer this time.
        let started = Task { await engine.start(.display(1)) }
        var looked = 0
        for await _ in looks {
            looked += 1
            if looked == 2 { break }
        }
        #expect(engine.isRecording)
        if quitting { await engine.finish() } else { #expect(await engine.discard() == nil) }
        #expect(await started.value == false)
        #expect(!engine.isRecording)
        #expect(FileManager.default.fileExists(atPath: last.appending(path: "project.json").path))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: last.deletingLastPathComponent().path)
                == [last.lastPathComponent])
    }

    /// A save folder set to a new "Clips" in `folder`, and what removes its setting again.
    /// It waits for an answer however long that takes.
    private func chosenFolder(
        resolving: @escaping @Sendable () -> Void = {}, remaking: (@Sendable (URL) throws -> Void)? = nil
    ) throws -> (SaveFolder, clips: URL, forget: () -> Void) {
        let suite = "CaptureEngineTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let clips = folder.appending(path: "Clips", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let plain = SaveFolderBookmarks.files(creating: [], resolving: [])
        try SaveFolder(standard: folder, defaults: defaults, bookmarks: plain).choose(clips)
        var bookmarks = plain
        bookmarks.resolve = {
            resolving()
            return (try plain.resolve($0).folder, remaking != nil)
        }
        bookmarks.make = {
            let bookmark = try plain.make($0)
            try remaking?($0)
            return bookmark
        }
        let saveFolder = SaveFolder(
            standard: folder, defaults: defaults, bookmarks: bookmarks, limit: SaveFolderTests.noLimit)
        return (saveFolder, clips, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func measuresDiskSpaceOnlyWhileRecording() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.diskSpace() == nil)
        #expect(await engine.start(.display(1)))
        try await Task.sleep(for: .milliseconds(300))
        let space = try #require(await engine.diskSpace())
        #expect(space.free > 0)
        #expect(space.written >= 0)
        #expect(await engine.stop()?.isSaved == true)
        #expect(await engine.diskSpace() == nil)
        // What a finished package holds counts as written.
        let package = try #require(engine.package)
        let saved = try #require(CaptureEngine.diskSpace(folder: folder, package: package))
        #expect(saved.written > 0)
    }

    @Test func discardRemovesThePackage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        await engine.discard()
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(!engine.isRecording)
    }

    @Test(arguments: [false, true])
    func aDiscardWhileStartingEndsTheRecordingAndLeavesNothing(_ hasPackage: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        let (made, sourceMade) = AsyncStream.makeStream(of: Void.self)
        let (starts, sourceStarts) = AsyncStream.makeStream(of: Void.self)
        let engine = CaptureEngine(folder: folder, ownWindows: ownWindows) { _ in
            sourceMade.yield()
            return HeldStart(inner: inner, asked: sourceStarts)
        }
        let started = Task { await engine.start(.display(1)) }
        // The engine sets up the take right after making the source, before it first waits,
        // so once the source is made the take is there to discard.
        for await _ in made { break }
        #expect(engine.isRecording)
        // Before the take has its package, and once the source is starting in it.
        if hasPackage {
            for await _ in starts { break }
            #expect(FileManager.default.fileExists(atPath: try #require(engine.package).path))
        }
        await engine.discard()
        #expect(await started.value == false)
        #expect(!engine.isRecording)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test func hidingDesktopIconsGoesToTheDisplayAndAreaCapture() {
        let area = CGRect(x: 10, y: 20, width: 300, height: 200)
        for hides in [false, true] {
            let display = CaptureEngine.configuration(for: .display(7), hidesDesktopIcons: hides)
            #expect(display.displayID == 7)
            #expect(display.hidesDesktopIcons == hides)
            let part = CaptureEngine.configuration(for: .area(area, on: 7), hidesDesktopIcons: hides)
            #expect(part.area == area)
            #expect(part.displayID == 7)
            #expect(part.hidesDesktopIcons == hides)
        }
        let window = DisplayCaptureSource.Window(id: 3, processID: 4)
        #expect(CaptureEngine.configuration(for: .window(window), hidesDesktopIcons: true).window == window)
    }

    @Test func aSourceThatFailsToStartReportsFalse() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = CaptureEngine(folder: folder, ownWindows: ownWindows) { _ throws(CaptureError) in
            throw .permissionDenied
        }
        #expect(await engine.start(.display(1)) == false)
        #expect(!engine.isRecording)
    }

    @Test func aSourceThatFailsWhenRecordingStartsReportsFalseAndLeavesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = CaptureEngine(folder: folder, ownWindows: ownWindows) { _ in FailingStart() }
        #expect(await engine.start(.display(1)) == false)
        #expect(engine.lastError == .capture(.permissionDenied))
        #expect(!engine.isRecording)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test(arguments: SelfEnd.all)
    func aTakeThatEndsByItselfIsReportedAndSaved(_ end: SelfEnd) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let failure = end.failure
        let engine = engine(
            .init(
                width: 320, height: 200, framesPerSecond: 30, frameCount: failure == nil ? 10 : nil, pacing: .realTime,
                failure: failure.map { .init(afterFrames: 10, error: $0) }))
        engine.displayIsOnline = { display in
            #expect(display == 1)
            return end.displayOnline
        }
        engine.hasScreenAccess = { end.accessAllowed }
        engine.interruptionSettle = .zero
        let (ends, report) = AsyncStream.makeStream(of: CaptureEnding.self)
        engine.onEnded = { report.yield($0) }
        #expect(await engine.start(.display(1)))
        var ending: CaptureEnding?
        for await value in ends {
            ending = value
            break
        }
        guard case .saved(let reason, let length) = ending else {
            Issue.record("Not saved: \(String(describing: ending))")
            return
        }
        #expect(reason == end.reason)
        #expect(!engine.isRecording)
        let package = try #require(engine.package)
        // The saved movie's length, not the time on the clock. Ten frames at 30 a second, but
        // a frame not yet read when the samples end is left out, so it can run a frame or two
        // short.
        let project = try ProjectFile.load(package: package)
        #expect(length == .nanoseconds(project.timeline.sourceDuration.nanoseconds))
        #expect(length > .zero && length <= .milliseconds(400))
        // Already ended: a later stop has nothing to stop.
        #expect(await engine.stop() == nil)
    }

    @Test func sentencesWriteTheHomeFolderAsATilde() {
        let home = "/Users/someone"
        let movies = URL(filePath: "/Users/someone/Movies/ClipCut", directoryHint: .isDirectory)
        #expect(CaptureEngine.displayPath(movies, home: home) == "~/Movies/ClipCut")
        #expect(CaptureEngine.displayPath(URL(filePath: home, directoryHint: .isDirectory), home: home) == "~")
        // Only a whole folder name counts, and other places keep their path.
        let other = URL(filePath: "/Users/someone2/Movies", directoryHint: .isDirectory)
        #expect(CaptureEngine.displayPath(other, home: home) == "/Users/someone2/Movies")
        #expect(CaptureEngine.displayPath(URL(filePath: "/Volumes/Spare/Clips"), home: home) == "/Volumes/Spare/Clips")
        // The default folder is in the real home, not the sandbox container.
        #expect(CaptureEngine.displayPath(CaptureEngine.moviesFolder) == "~/Movies/ClipCut")
    }

    @Test func aStopWhileLookingIntoAnInterruptionIsAnOrdinaryStop() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(
            .init(
                width: 320, height: 200, framesPerSecond: 30, pacing: .realTime,
                failure: .init(afterFrames: 10, error: .interrupted("stream stopped"))))
        engine.interruptionSettle = .zero
        var ended: CaptureEnding?
        engine.onEnded = { ended = $0 }
        // Stop is pressed while the engine asks whether access is still on.
        let (stops, report) = AsyncStream.makeStream(of: Bool.self)
        engine.hasScreenAccess = { [weak engine] in
            report.yield(await engine?.stop()?.isSaved ?? false)
            return true
        }
        #expect(await engine.start(.display(1)))
        var saved: Bool?
        for await value in stops {
            saved = value
            break
        }
        #expect(saved == true)
        #expect(!engine.isRecording)
        #expect(ended == nil)
        let package = try #require(engine.package)
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
    }

    @Test func namesWhyCaptureStopped() {
        #expect(CaptureEngine.reason(for: .permissionDenied) == .accessTurnedOff)
        #expect(CaptureEngine.reason(for: .sourceUnavailable("gone")) == .displayGone)
        #expect(CaptureEngine.reason(for: .fellBehind) == .other)
        #expect(CaptureEngine.reason(for: .interrupted("system")) == .other)
        #expect(CaptureEngine.reason(for: .ownWindowsNotHidden) == .other)
        #expect(CaptureEngine.reason(for: nil) == .other)
        // ScreenCaptureKit names neither an unplugged display nor access turned off while
        // recording: both arrive as an interruption, and the engine looks for itself.
        #expect(CaptureEngine.reason(for: .interrupted("x"), displayOnline: false, accessAllowed: true) == .displayGone)
        #expect(
            CaptureEngine.reason(for: .interrupted("x"), displayOnline: false, accessAllowed: false) == .accessTurnedOff
        )
        #expect(CaptureEngine.reason(for: .interrupted("x"), displayOnline: true, accessAllowed: true) == .other)
        // Other endings keep their own reason.
        #expect(CaptureEngine.reason(for: .fellBehind, displayOnline: false, accessAllowed: false) == .other)
        #expect(CaptureEngine.reason(for: nil, displayOnline: false, accessAllowed: false) == .other)
        #expect(CaptureEngine.ending(after: .noFrames, kept: false, diskFull: false) == .nothingFilmed)
        #expect(
            CaptureEngine.ending(after: .capture(.permissionDenied), kept: false, diskFull: false) == .nothingFilmed)
        #expect(
            CaptureEngine.ending(after: .writeFailed("no space"), kept: true, diskFull: true) == .unsaved(.diskFull))
        #expect(CaptureEngine.ending(after: .writeFailed("io"), kept: true, diskFull: false) == .unsaved(.writeFailed))
        let recovered = Duration.seconds(58)
        #expect(
            CaptureEngine.ending(after: .writeFailed("no space"), kept: true, diskFull: true, recovered: recovered)
                == .saved(.diskFull, length: recovered))
        #expect(
            CaptureEngine.ending(after: .writeFailed("io"), kept: true, diskFull: false, recovered: recovered)
                == .saved(.writeFailed, length: recovered))
        // The first frame could not be written, so Recorder kept nothing.
        #expect(CaptureEngine.ending(after: .writeFailed("hevc"), kept: false, diskFull: false) == .nothingFilmed)
        // A moved package is never called a full disk.
        #expect(CaptureEngine.ending(after: .packageMoved, kept: true, diskFull: true) == .unsaved(.writeFailed))
    }

    /// An engine whose recording is written like any other and then ends as one whose last
    /// write failed: with its movie and pointer events, and no project.
    func engineWhoseWritingFails(
        _ error: RecordingError, keepsMovie: Bool = true, frameCount: Int = 30
    ) -> CaptureEngine {
        let engine = engine(
            .init(width: 320, height: 200, framesPerSecond: 30, frameCount: frameCount, pacing: .realTime))
        engine.record = { source, package, recorded, report in
            _ = await CaptureEngine.record(source, to: package, recorded: recorded, report: report)
            try? FileManager.default.removeItem(at: package.appending(path: "project.json"))
            if !keepsMovie { try? Data("no movie".utf8).write(to: package.appending(path: "media/screen.mov")) }
            return .failure(error)
        }
        return engine
    }

    func ending(of engine: CaptureEngine) async throws -> CaptureEnding {
        let (endings, ended) = AsyncStream.makeStream(of: CaptureEnding.self)
        engine.onEnded = { ended.yield($0) }
        #expect(await engine.start(.display(1)))
        for await ending in endings { return ending }
        throw CancellationError()
    }

    @Test func aRecordingWhoseWritingFailsOpensWithWhatWasWritten() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engineWhoseWritingFails(.writeFailed("no space", movieKept: true))
        let ending = try await ending(of: engine)
        guard case .saved(let reason, let length) = ending else {
            Issue.record("ended as \(ending)")
            return
        }
        #expect(reason == .writeFailed || reason == .diskFull)
        let package = try #require(engine.package)
        let project = try ProjectFile.load(package: package)
        #expect(length == .nanoseconds(project.timeline.sourceDuration.nanoseconds))
        #expect(length > .milliseconds(900))
        #expect(!engine.isRecording)
    }

    @Test func aStopPressedAsTheWritingFailsOpensWhatWasWrittenToo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engineWhoseWritingFails(.writeFailed("no space", movieKept: true), frameCount: 3_000)
        let reported = Flag()
        engine.onEnded = { _ in reported.raised = true }
        #expect(await engine.start(.display(1)))
        try await Task.sleep(for: .milliseconds(300))
        let ending = try #require(await engine.stop())
        #expect(ending.isSaved)
        let package = try #require(engine.package)
        _ = try ProjectFile.load(package: package)
        #expect(!reported.raised)
    }

    @Test func aRecordingThatCannotBeRecoveredStaysUnsavedInItsPlace() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engineWhoseWritingFails(.writeFailed("no space", movieKept: true), keepsMovie: false)
        let ending = try await ending(of: engine)
        #expect(ending == .unsaved(.writeFailed) || ending == .unsaved(.diskFull))
        let package = try #require(engine.package)
        #expect(!FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
    }

    @Test func aDiskThatDoesNotAnswerAfterAFailureHoldsUpNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engineWhoseWritingFails(.writeFailed("the disk is gone", movieKept: true))
        let answers = DispatchSemaphore(value: 0)
        defer { answers.signal() }
        engine.diskLimit = .milliseconds(100)
        engine.readDisk = { _, _ in
            answers.wait()
            return (false, false)
        }
        // The movie may well be there once the disk is back.
        #expect(try await ending(of: engine) == .unsaved(.writeFailed))
        #expect(engine.package != nil)
        #expect(!engine.isRecording)
    }

    @Test func aStopIsNotReportedAsEndingByItself() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        let reported = Flag()
        engine.onEnded = { _ in reported.raised = true }
        #expect(await engine.start(.display(1)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(await engine.stop()?.isSaved == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!reported.raised)
    }

    @Test func numbersARecordingStartedInTheSameSecond() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_700_864)
        let first = CaptureEngine.unusedPackage(in: folder, at: date, calendar: calendar)
        #expect(first.lastPathComponent == "ClipCut 2026-12-19 at 17.21.04.clipcut")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let second = CaptureEngine.unusedPackage(in: folder, at: date, calendar: calendar)
        #expect(second.lastPathComponent == "ClipCut 2026-12-19 at 17.21.04 2.clipcut")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        #expect(
            CaptureEngine.unusedPackage(in: folder, at: date, calendar: calendar).lastPathComponent
                == "ClipCut 2026-12-19 at 17.21.04 3.clipcut")
    }

    @Test func aDiscardNeverDeletesARecordingAlreadyAtTheName() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSince1970: 1_797_700_864)
        // Every name for that second is taken, so the take's package clashes.
        var taken: [URL] = []
        while true {
            let url = CaptureEngine.unusedPackage(in: folder, at: date)
            if taken.last == url { break }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("earlier".utf8).write(to: url.appending(path: "project.json"))
            taken.append(url)
        }
        let inner = try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        let (made, sourceMade) = AsyncStream.makeStream(of: Void.self)
        let engine = CaptureEngine(
            folder: folder, ownWindows: ownWindows,
            makeSource: { _ in
                sourceMade.yield()
                return HeldStart(inner: inner)
            }, now: { date })
        let started = Task { await engine.start(.display(1)) }
        // The engine sets up the take right after making the source, before it first waits,
        // so once the source is made the take is there to discard.
        for await _ in made { break }
        // Known once the take has found that every name is taken.
        while engine.package == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await engine.discard() == nil)
        #expect(await started.value == false)
        for url in taken {
            #expect(FileManager.default.fileExists(atPath: url.appending(path: "project.json").path))
        }
    }

    @Test func aDiscardedPackageThatWasRenamedIsReportedAndNothingAtItsOldPathIsTouched() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(
            .init(
                width: 320, height: 200, framesPerSecond: 30,
                pointerEvents: [InputEvent(time: .milliseconds(10), kind: .move(x: 1, y: 1))], pacing: .realTime))
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        // Renamed once its first frame is written, and another recording put at its path. The
        // movie's file is there before that, and a movie without a frame is removed. The events
        // file is made for the pointer event that comes after the frame.
        let events = package.appending(path: "events.jsonl")
        while !FileManager.default.fileExists(atPath: events.path) { try await Task.sleep(for: .milliseconds(20)) }
        let renamed = folder.appending(path: "renamed.clipcut", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: package, to: renamed)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try Data("another".utf8).write(to: package.appending(path: "project.json"))

        let left = try #require(await engine.discard())
        #expect(left.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)
        #expect(FileManager.default.fileExists(atPath: renamed.appending(path: "media/screen.mov").path))
        #expect(try Data(contentsOf: package.appending(path: "project.json")) == Data("another".utf8))
        #expect(engine.package == nil)
        #expect(!engine.isRecording)
    }

    @Test func finishingDuringAStopWaitsForTheSave() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        // Stop is under way when the app quits.
        let stopping = Task { await engine.stop() }
        let finishing = Task { await engine.finish() }
        await finishing.value
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
        #expect(!engine.isRecording)
        _ = await stopping.value
    }

    @Test func finishingDuringADiscardWaitsForTheDelete() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        let discarding = Task { await engine.discard() }
        let finishing = Task { await engine.finish() }
        await finishing.value
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(!engine.isRecording)
        _ = await discarding.value
    }

    /// The stop ends the recording first. Quitting then would leave the package half deleted.
    @Test func finishingWaitsForADiscardPressedDuringItsStop() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        let mayRemove = DispatchSemaphore(value: 0)
        engine.removeRecording = {
            mayRemove.wait()
            return $0.remove()
        }
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        let finished = Atomic(false)
        let finishing = Task {
            await engine.finish()
            finished.store(true, ordering: .relaxed)
        }
        let discarding = Task { await engine.discard() }
        while engine.isRecording { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        let finishedEarly = finished.load(ordering: .relaxed)
        #expect(!finishedEarly)
        mayRemove.signal()
        await finishing.value
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(await discarding.value == nil)
    }

    @Test func aDiscardDuringAStopStillRemovesTheRecording() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        // The app quits, and Discard is pressed before it has.
        let finishing = Task { await engine.finish() }
        let discarding = Task { await engine.discard() }
        await finishing.value
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(await discarding.value == nil)
        #expect(!engine.isRecording)
    }

    @Test func finishingWhileRecordingStopsAndSaves() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        await engine.finish()
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
        #expect(!engine.isRecording)
        await engine.finish()  // Nothing left to finish.
    }

    @Test func ownWindowsAreNotSharedWhileItRecords() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let shared = window.sharingType
        #expect(shared != .none)
        var atStart: NSWindow.SharingType?
        let engine = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [window] }) {
            _ throws(CaptureError) in
            let inner = try SyntheticCaptureSource(
                .init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
            return WatchedStart(inner: inner) { atStart = window.sharingType }
        }
        for ending in ["stop", "discard"] {
            atStart = nil
            #expect(await engine.start(.display(1)))
            #expect(atStart == NSWindow.SharingType.none, "before the source starts, for the \(ending)")
            #expect(window.sharingType == .none)
            if ending == "stop" { _ = await engine.stop() } else { await engine.discard() }
            #expect(window.sharingType == shared, "after the \(ending)")
        }

        let endsByItself = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [window] }) {
            _ throws(CaptureError) in
            try SyntheticCaptureSource(
                .init(
                    width: 320, height: 200, framesPerSecond: 30, pacing: .realTime,
                    failure: .init(afterFrames: 10, error: .fellBehind)))
        }
        let (ends, report) = AsyncStream.makeStream(of: NSWindow.SharingType.self)
        endsByItself.onEnded = { _ in report.yield(window.sharingType) }
        #expect(await endsByItself.start(.display(1)))
        #expect(window.sharingType == .none)
        for await atEnd in ends {
            #expect(atEnd == shared, "after a recording that ended by itself")
            break
        }

        // A recording of one window holds nothing else.
        #expect(await engine.start(.window(.init(id: 42, processID: 100))))
        #expect(atStart == shared)
        await engine.discard()

        let failing = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [window] }) { _ in FailingStart() }
        #expect(await failing.start(.display(1)) == false)
        #expect(window.sharingType == shared, "after a failed start")
    }

    @Test func eachTargetMakesItsOwnSource() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [RecordingTarget] = []
        let engine = CaptureEngine(folder: folder, ownWindows: ownWindows) { target throws(CaptureError) in
            asked.append(target)
            return try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        let targets: [RecordingTarget] = [
            .display(2), .area(CGRect(x: 10, y: 20, width: 300, height: 200), on: 2),
            .window(.init(id: 42, processID: 100)),
        ]
        for target in targets {
            #expect(await engine.start(target))
            try await Task.sleep(for: .milliseconds(200))
            #expect(await engine.stop()?.isSaved == true)
        }
        #expect(asked == targets)
    }

    @Test func aWatchedWindowThatClosesIsNamed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(
            .init(
                width: 320, height: 200, framesPerSecond: 30, pacing: .realTime,
                failure: .init(afterFrames: 10, error: .sourceUnavailable("the window closed"))))
        let (ends, report) = AsyncStream.makeStream(of: CaptureEnding.self)
        engine.onEnded = { report.yield($0) }
        #expect(await engine.start(.window(.init(id: 42, processID: 100))))
        var ending: CaptureEnding?
        for await value in ends {
            ending = value
            break
        }
        guard case .saved(let reason, _) = ending else {
            Issue.record("Not saved: \(String(describing: ending))")
            return
        }
        #expect(reason == .windowClosed)
    }

    @Test func anInterruptedWindowThatHasGoneIsNamed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine(
            .init(
                width: 320, height: 200, framesPerSecond: 30, pacing: .realTime,
                failure: .init(afterFrames: 10, error: .interrupted("stream stopped"))))
        engine.interruptionSettle = .zero
        engine.hasScreenAccess = { true }
        engine.windowIsOpen = { window in
            #expect(window == .init(id: 42, processID: 100))
            return false
        }
        let (ends, report) = AsyncStream.makeStream(of: CaptureEnding.self)
        engine.onEnded = { report.yield($0) }
        #expect(await engine.start(.window(.init(id: 42, processID: 100))))
        var ending: CaptureEnding?
        for await value in ends {
            ending = value
            break
        }
        guard case .saved(let reason, _) = ending else {
            Issue.record("Not saved: \(String(describing: ending))")
            return
        }
        #expect(reason == .windowClosed)
    }
}

/// A source that says when it is asked to start, and starts only once the take is called off.
private struct HeldStart: CaptureSource {
    let inner: SyntheticCaptureSource
    var asked: AsyncStream<Void>.Continuation?

    func start() async throws(CaptureError) -> SyntheticCaptureSource.Samples {
        asked?.yield()
        try? await Task.sleep(for: .seconds(3600))
        return try await inner.start()
    }

    func stop() async { await inner.stop() }
}

/// A source that says when it is asked to start.
private struct WatchedStart: CaptureSource {
    let inner: SyntheticCaptureSource
    let asked: @MainActor @Sendable () -> Void

    func start() async throws(CaptureError) -> SyntheticCaptureSource.Samples {
        await asked()
        return try await inner.start()
    }

    func stop() async { await inner.stop() }
}

/// A source that cannot start once the recording has created its package.
private struct FailingStart: CaptureSource {
    func start() async throws(CaptureError) -> SyntheticCaptureSource.Samples {
        throw .permissionDenied
    }

    func stop() async {}
}

@MainActor private final class Flag {
    var raised = false
}

/// A capture that ends by itself, what the engine then finds, and the reason it gives.
struct SelfEnd: Sendable, CustomTestStringConvertible {
    var failure: CaptureError?
    var displayOnline = true
    var accessAllowed = true
    var reason: StopNotice.Reason

    var testDescription: String { "\(String(describing: failure)) online \(displayOnline) access \(accessAllowed)" }

    static let all = [
        SelfEnd(failure: nil, reason: .other),
        SelfEnd(failure: .sourceUnavailable("unplugged"), reason: .displayGone),
        SelfEnd(failure: .interrupted("stream stopped"), reason: .other),
        SelfEnd(failure: .interrupted("stream stopped"), displayOnline: false, reason: .displayGone),
        SelfEnd(failure: .interrupted("stream stopped"), accessAllowed: false, reason: .accessTurnedOff),
    ]
}

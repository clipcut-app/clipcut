import AVFoundation
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp
@testable import ClipCutCapture

/// Opening a recording that has its movie and no project.
@MainActor @Suite(.movieTurn) struct CutShortRecordingTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CutShort-\(UUID().uuidString)")
    let package: URL
    var movie: URL { package.appendingPathComponent(Recorder.videoPath) }
    var project: URL { package.appendingPathComponent(ProjectFile.fileName) }

    init() async throws {
        package = folder.appendingPathComponent("cut.clipcut")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try SyntheticCaptureSource(
            .init(
                width: 320, height: 180, framesPerSecond: 30, frameCount: 90,
                pointerEvents: [InputEvent(time: .milliseconds(100), kind: .press(.left, x: 10, y: 10))],
                pacing: .immediate))
        _ = try await Recorder.record(source, to: package, settings: .init(dropsFramesWhenBusy: false))
        try FileManager.default.removeItem(at: project)
        try age(by: 120)
    }

    /// As if the recording's files were last written to `seconds` ago.
    func age(by seconds: TimeInterval, _ paths: [String] = [Recorder.videoPath, Recorder.eventsPath]) throws {
        for path in paths {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -seconds)],
                ofItemAtPath: package.appendingPathComponent(path).path)
        }
    }

    func files() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: package.path) {
            files[path] = FileManager.default.contents(atPath: package.appendingPathComponent(path).path)
        }
        return files
    }

    @Test func aMovieWithNoProjectSaysHowMuchIsThere() async throws {
        guard case .recoverable(let length) = await CutShortRecording.state(of: package) else {
            Issue.record("not recoverable")
            return
        }
        #expect(abs(length.seconds - 3) < 0.05)
        // The length in the question is the length the project gets.
        #expect(try await RecordingRecovery.recover(package).timeline.sourceDuration == length)
        #expect(await CutShortRecording.state(of: package) == nil)
    }

    /// Records into `live` and copies it as it is on disk once `isReady`: what a killed app
    /// would leave.
    func copyWhileRecording(
        to copy: URL, fragments: MediaTime, when isReady: (URL) async throws -> Bool
    ) async throws {
        let live = folder.appendingPathComponent("live.clipcut")
        let source = try SyntheticCaptureSource(
            .init(width: 320, height: 180, framesPerSecond: 30, frameCount: 900, pacing: .realTime))
        var settings = Recorder.Settings(dropsFramesWhenBusy: false)
        settings.fragmentInterval = fragments
        let recording = Task { [settings] in try await Recorder.record(source, to: live, settings: settings) }
        let files = FileManager.default
        let clock = ContinuousClock()
        let end = clock.now + .seconds(20)
        var isCopied = false
        while !isCopied, clock.now < end {
            try await Task.sleep(for: .milliseconds(100))
            try? files.removeItem(at: copy)
            guard (try? files.copyItem(at: live, to: copy)) != nil else { continue }
            isCopied = try await isReady(copy.appendingPathComponent(Recorder.videoPath))
        }
        await source.stop()
        _ = try await recording.value
        try #require(isCopied, "no copy was ready")
        #expect(!files.fileExists(atPath: copy.appendingPathComponent(ProjectFile.fileName).path))
    }

    /// The other tests use recordings that ended, whose movie can be laid out differently.
    @Test func aMovieCutShortWhileRecordingSaysHowMuchIsThere() async throws {
        let killed = folder.appendingPathComponent("killed.clipcut")
        try await copyWhileRecording(to: killed, fragments: .milliseconds(250)) { movie in
            let length = try? await AVURLAsset(url: movie).load(.duration).seconds
            return (length ?? 0) >= 0.5
        }
        // One that ends in part of a fragment plays up to the one before it.
        let torn = folder.appendingPathComponent("torn.clipcut")
        try FileManager.default.copyItem(at: killed, to: torn)
        let handle = try FileHandle(forWritingTo: torn.appendingPathComponent(Recorder.videoPath))
        try handle.truncate(atOffset: try handle.seekToEnd() - 200)
        try handle.close()

        let later = Date(timeIntervalSinceNow: 120)
        for package in [killed, torn] {
            #expect(await CutShortRecording.state(of: package) == .mayBeRecording)
            let state = await CutShortRecording.state(of: package, now: later)
            let length = try await RecordingRecovery.recover(package).timeline.sourceDuration
            #expect(length > .zero)
            #expect(state == .recoverable(length: length), "\(package.lastPathComponent)")
        }
    }

    @Test func aMovieCutShortBeforeItsFirstFragmentIsEmpty() async throws {
        let killed = folder.appendingPathComponent("killed.clipcut")
        var tries = 0
        try await copyWhileRecording(to: killed, fragments: .milliseconds(60_000)) { _ in
            // A second in, with the movie's file there and frames on their way.
            tries += 1
            return tries == 10
        }
        let later = Date(timeIntervalSinceNow: 120)
        #expect(await CutShortRecording.state(of: killed, now: later) == .empty)
        await #expect(throws: RecoveryError.self) { try await RecordingRecovery.recover(killed) }
    }

    @Test(arguments: [Recorder.videoPath, Recorder.eventsPath])
    func filesThatChangedAMomentAgoMayStillBeWritten(path: String) async throws {
        try age(by: 30, [path])
        #expect(await CutShortRecording.state(of: package) == .mayBeRecording)
        // The clock of a shared drive can be ahead.
        try age(by: -30, [path])
        #expect(await CutShortRecording.state(of: package) == .mayBeRecording)
        try age(by: 61, [path])
        #expect(await CutShortRecording.state(of: package) != .mayBeRecording)
    }

    @Test func aMovieWithNothingToPlayIsEmpty() async throws {
        let whole = try Data(contentsOf: movie)
        // What is there before the first fragment is written: a header, and frames nothing
        // can find yet.
        let header = whole.prefix(Int(whole[whole.startIndex + 3]))
        let frames = Data([0, 0, 0, 0]) + Data("mdat".utf8) + Data(count: 400)
        let halfAnIndex = Data([0, 0, 2, 0]) + Data("moov".utf8) + Data(count: 100)
        for bytes in [Data(), header, header + frames, header + frames.prefix(5)] {
            try bytes.write(to: movie)
            try age(by: 120)
            #expect(await CutShortRecording.state(of: package) == .empty, "\(bytes.count) bytes")
        }
        // With an index there may be something to play, also if it can't be read, or if it
        // comes after frames that nothing says the length of.
        for bytes in [header + halfAnIndex, header + frames + halfAnIndex] {
            try bytes.write(to: movie)
            try age(by: 120)
            #expect(await CutShortRecording.state(of: package) == nil, "\(bytes.count) bytes")
        }
        try FileManager.default.removeItem(at: movie)
        // The folder changed just now: a recording that has yet to get its first frame looks the same.
        #expect(await CutShortRecording.state(of: package) == .mayBeRecording)
        #expect(await CutShortRecording.state(of: package, now: Date(timeIntervalSinceNow: 120)) == .empty)
        try FileManager.default.removeItem(at: movie.deletingLastPathComponent())
        #expect(await CutShortRecording.state(of: package) == nil)
    }

    @Test func aFileThatIsNoMovieIsNotARecording() async throws {
        try Data("not a movie, only some text".utf8).write(to: movie)
        try age(by: 120)
        #expect(await CutShortRecording.state(of: package) == nil)
    }

    @Test func aLinkInTheProjectsPlaceIsLeftAlone() async throws {
        try FileManager.default.createSymbolicLink(atPath: project.path, withDestinationPath: "nowhere")
        #expect(await CutShortRecording.state(of: package) == nil)
    }

    @Test func recoveringOpensTheEditorWithALineAboutIt() async throws {
        var asked: [CutShortRecording.State] = []
        let windows = EditorWindows(showsWindows: false) { state, _ in
            asked.append(state)
            return .recover
        }
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(asked.count == 1)
        #expect(controller.model.project.zoom.regions.count == 1)
        #expect(controller.timeline.status == .cutShort(length: "0:03", spoken: "3 seconds"))
        #expect(controller.timeline.status?.text == "This recording was cut short. Everything up to 0:03 is here.")
        #expect(
            controller.timeline.status?.spoken == "This recording was cut short. Everything up to 3 seconds is here.")
        // It gives way to a line about something the person has just done.
        controller.timeline.markSpan(from: .zero, to: controller.model.project.timeline.sourceDuration)
        #expect(controller.timeline.status == .tooLittleLeft)
    }

    /// As Stop opens a recording whose project was made of what had been written.
    @Test func aRecordingWithItsProjectOpensWithTheLineToo() async throws {
        try await RecordingRecovery.recover(package)
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package, wasCutShort: true)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(controller.timeline.status == .cutShort(length: "0:03", spoken: "3 seconds"))
    }

    @Test func leavingItChangesNothing() async throws {
        let before = try files()
        let windows = EditorWindows(showsWindows: false) { _, _ in .leave }
        await windows.open(package)
        #expect(windows.controller(for: package) == nil)
        #expect(try files() == before)
    }

    /// Whatever the question offers: between two writes nothing in the package changes.
    @Test func aYesDoesNotRecoverWhatMayStillBeRecording() async throws {
        try age(by: 30)
        let before = try files()
        var asked: [CutShortRecording.State] = []
        let windows = EditorWindows(showsWindows: false) { state, _ in
            asked.append(state)
            return .recover
        }
        await windows.open(package)
        #expect(asked == [.mayBeRecording])
        #expect(windows.controller(for: package) == nil)
        #expect(try files() == before)
    }

    @Test func anotherRecordingPutInItsPlaceDuringTheQuestionIsLeftAlone() async throws {
        let copy = folder.appendingPathComponent("copy.clipcut")
        try FileManager.default.copyItem(at: package, to: copy)
        var asked: [CutShortRecording.State] = []
        let windows = EditorWindows(showsWindows: false) { [self] state, _ in
            asked.append(state)
            if asked.count == 1 {
                try? FileManager.default.moveItem(at: package, to: folder.appendingPathComponent("moved.clipcut"))
                try? FileManager.default.moveItem(at: copy, to: package)
            }
            return .recover
        }
        await windows.open(package)
        #expect(asked.count == 2)
        #expect(asked.last == .mayBeRecording)
        #expect(!FileManager.default.fileExists(atPath: project.path))
    }

    /// The clock of a shared drive can be far out, so the time alone does not say whether
    /// something is still recording.
    @Test func aMovieThatGrewDuringTheQuestionIsLeftAlone() async throws {
        var asked: [CutShortRecording.State] = []
        let windows = EditorWindows(showsWindows: false) { [self] state, _ in
            asked.append(state)
            try? FileHandle(forWritingTo: movie).truncate(atOffset: 4_000_000)
            try? age(by: 120)
            return .recover
        }
        await windows.open(package)
        #expect(asked.count == 2)
        #expect(asked.last == .mayBeRecording)
        #expect(!FileManager.default.fileExists(atPath: project.path))
    }

    /// A project can be made while the question is on screen: the recording ended, or
    /// another ClipCut recovered it.
    @Test(arguments: [EditorWindows.CutShortAnswer.recover, .leave])
    func aProjectMadeDuringTheQuestionIsOpened(answer: EditorWindows.CutShortAnswer) async throws {
        weak var opener: EditorWindows?
        let windows = EditorWindows(showsWindows: false) { [self] _, _ in
            _ = try? await RecordingRecovery.recover(package)
            await opener?.open(package)
            return answer
        }
        opener = windows
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(controller.timeline.status == nil)
    }

    /// Opened from Finder while it records, and then by a Stop whose writing failed.
    @Test(arguments: [EditorWindows.CutShortAnswer.recover, .leave])
    func aRecordingCutShortDuringTheQuestionIsOpenedWithTheLine(answer: EditorWindows.CutShortAnswer) async throws {
        weak var opener: EditorWindows?
        let windows = EditorWindows(showsWindows: false) { [self] _, _ in
            _ = try? await RecordingRecovery.recover(package)
            await opener?.open(package, wasCutShort: true)
            return answer
        }
        opener = windows
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(controller.timeline.status == .cutShort(length: "0:03", spoken: "3 seconds"))
    }

    @Test func aProjectThatCannotBeWrittenIsSaid() async throws {
        var asked: [CutShortRecording.State] = []
        let windows = EditorWindows(showsWindows: false) { state, _ in
            asked.append(state)
            return .recover
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: package.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package.path) }
        await windows.open(package)
        #expect(asked.last == .notWritten)
        #expect(windows.controller(for: package) == nil)
    }

    @Test func onlyWhatARecoveryTakesIsOffered() async throws {
        let upper = folder.appendingPathComponent("Other.CLIPCUT")
        try FileManager.default.moveItem(at: package, to: upper)
        #expect(await CutShortRecording.state(of: upper) == nil)
        try FileManager.default.moveItem(at: upper, to: package)
        let elsewhere = folder.appendingPathComponent("elsewhere.mov")
        try FileManager.default.moveItem(at: movie, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: movie, withDestinationURL: elsewhere)
        #expect(await CutShortRecording.state(of: package, now: Date(timeIntervalSinceNow: 120)) == nil)
    }

    @Test func aRecordingOpenedLaterHasNoSuchLine() async throws {
        try await RecordingRecovery.recover(package)
        let windows = EditorWindows(showsWindows: false) { _, _ in
            Issue.record("asked about a recording that has its project")
            return .leave
        }
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(controller.timeline.status == nil)
    }

    @Test func aLengthUnderASecondIsNeverZero() {
        #expect(EditorModel.savedLength(.milliseconds(400)) == "0.4 s")
        #expect(EditorModel.savedLength(.milliseconds(58_000)) == "0:58")
    }
}

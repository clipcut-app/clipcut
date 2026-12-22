import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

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
        for bytes in [Data(), header, header + frames, header + frames.prefix(5), header + halfAnIndex] {
            try bytes.write(to: movie)
            try age(by: 120)
            #expect(await CutShortRecording.state(of: package) == .empty, "\(bytes.count) bytes")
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
        #expect(controller.timeline.status == .cutShort(length: "0:03"))
        #expect(controller.timeline.status?.text == "This recording was cut short. Everything up to 0:03 is here.")
        // It gives way to a line about something the person has just done.
        controller.timeline.markSpan(from: .zero, to: controller.model.project.timeline.sourceDuration)
        #expect(controller.timeline.status == .tooLittleLeft)
    }

    @Test func leavingItChangesNothing() async throws {
        let before = try files()
        let windows = EditorWindows(showsWindows: false) { _, _ in .leave }
        await windows.open(package)
        #expect(windows.controller(for: package) == nil)
        #expect(try files() == before)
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

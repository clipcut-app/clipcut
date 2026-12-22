import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

/// Quitting ends a recording and writes the edits still waiting, and doesn't wait for ever.
@MainActor @Suite(.timeLimit(.minutes(1))) struct QuittingTests {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "QuittingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let engine: CaptureEngine
    let app: AppDelegate
    /// Holds up the delete of a discarded recording until it is signalled.
    let mayRemove = DispatchSemaphore(value: 0)
    /// Ends once that delete has begun.
    let removing: AsyncStream<Void>

    init() throws {
        engine = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [] }) { _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        let (removing, begun) = AsyncStream.makeStream(of: Void.self)
        self.removing = removing
        engine.removeRecording = { [mayRemove] in
            begun.finish()
            mayRemove.wait()
            return $0.remove()
        }
        app = AppDelegate(engine: engine, editors: EditorWindows(showsWindows: false))
    }

    /// An open editor with a value being typed in it, which only closing or quitting applies.
    private func editorWithTyping() async throws -> (package: URL, model: EditorModel) {
        let package = folder.appending(path: "Edited.clipcut", directoryHint: .isDirectory)
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000))
        try ProjectFile.save(project, package: package)
        let media = package.appending(path: "media", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appending(path: "screen.mov"))
        await app.editors.open(package)
        let model = try #require(app.editors.controller(for: package)).model
        model.applyTyping = { [weak model] in try? model?.apply(.setPadding(0)) }
        return (package, model)
    }

    /// A recording whose delete is under way, and held up.
    private func discarding() async throws -> (package: URL, discard: Task<URL?, Never>) {
        #expect(await engine.start(.display(1)))
        let package = try #require(engine.package)
        let discard = Task { await engine.discard() }
        for await _ in removing {}
        return (package, discard)
    }

    @Test func editsAreWrittenWhileTheRecorderIsStillBusy() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (edited, model) = try await editorWithTyping()
        let before = model.project
        let (discarded, discard) = try await discarding()
        let quitting = Task { await app.finishWork(within: .seconds(60)) }
        while try ProjectFile.load(package: edited) == before { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try ProjectFile.load(package: edited) == model.project)
        // It still waits for the recorder.
        #expect(FileManager.default.fileExists(atPath: discarded.path))
        mayRemove.signal()
        await quitting.value
        #expect(!FileManager.default.fileExists(atPath: discarded.path))
        _ = await discard.value
    }

    @Test func aRecorderThatTakesTooLongIsLeft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (discarded, discard) = try await discarding()
        await app.finishWork(within: .milliseconds(100))
        #expect(FileManager.default.fileExists(atPath: discarded.path))
        mayRemove.signal()
        _ = await discard.value
    }

    @Test func withNothingToRecordItWaitsForTheEdits() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (edited, model) = try await editorWithTyping()
        await app.finishWork(within: .seconds(60))
        #expect(try ProjectFile.load(package: edited) == model.project)
        #expect(model.project.style.padding == 0)
    }
}

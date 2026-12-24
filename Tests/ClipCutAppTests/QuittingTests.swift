import ClipCutCapture
import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutApp

/// Quitting ends a recording and writes the edits still waiting, and doesn't wait for ever.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct QuittingTests {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "QuittingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let engine: CaptureEngine
    let app: AppDelegate
    /// Holds up the delete of a discarded recording until it is signalled.
    let mayRemove = DispatchSemaphore(value: 0)
    /// Ends once that delete has begun.
    let removing: AsyncStream<Void>
    /// Whether that delete is over.
    let hasRemoved = Flag()

    final class Flag: Sendable {
        private let state = Mutex(false)
        var isSet: Bool { state.withLock { $0 } }
        func set() { state.withLock { $0 = true } }
    }

    init() throws {
        engine = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [] }) { _ throws(CaptureError) in
            try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        }
        let (removing, begun) = AsyncStream.makeStream(of: Void.self)
        self.removing = removing
        engine.removeRecording = { [mayRemove, hasRemoved] in
            begun.finish()
            mayRemove.wait()
            defer { hasRemoved.set() }
            return $0.remove()
        }
        app = AppDelegate(engine: engine, editors: EditorWindows(showsWindows: false))
    }

    /// An open editor with a value being typed in it, which only closing or quitting applies.
    private func editorWithTyping() async throws -> (package: URL, model: EditorModel) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let package = folder.appending(path: "Edited.clipcut", directoryHint: .isDirectory)
        // A real movie, because an editor takes no edits once its movie could not be read.
        let movie = try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, frameCount: 6))
        _ = try await Recorder.record(movie, to: package, settings: .init(dropsFramesWhenBusy: false))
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
        let quitting = Task {
            await app.finishWork(within: .seconds(600))
            // It waits for the recorder too.
            #expect(hasRemoved.isSet)
        }
        while try ProjectFile.load(package: edited) == before { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try ProjectFile.load(package: edited) == model.project)
        #expect(!hasRemoved.isSet)
        mayRemove.signal()
        await quitting.value
        #expect(!FileManager.default.fileExists(atPath: discarded.path))
        _ = await discard.value
    }

    @Test func aRecorderThatTakesTooLongIsLeft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, discard) = try await discarding()
        await app.finishWork(within: .milliseconds(100))
        #expect(!hasRemoved.isSet)
        mayRemove.signal()
        _ = await discard.value
    }

    /// Its window closed while the file was on the way to a disk that doesn't answer.
    @Test func anMP4ThatTakesTooLongToMoveIsLeft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = MP4SaverTests.FakeExport()
        let editors = EditorWindows(
            showsWindows: false,
            makeModel: { opened, _ in
                EditorModel(
                    opened, exporting: fake.make(), savesTo: { [folder] in .folder(folder, "~/Movies/ClipCut") })
            })
        let app = AppDelegate(engine: engine, editors: editors)
        let (package, _) = try await editorWithTyping()
        await editors.open(package)
        let controller = try #require(editors.controller(for: package))
        controller.model.saveMP4()
        while fake.progress == nil { try await Task.sleep(for: .milliseconds(5)) }
        fake.progress?(.moving)
        while controller.model.saver.canStop { try await Task.sleep(for: .milliseconds(5)) }
        controller.window.close()

        await app.finishWork(within: .milliseconds(100))
        #expect(fake.isRunning)
        fake.end(.failure(.writeFailed("gone")))
        await app.finishWork(within: .seconds(600))
        #expect(!fake.isRunning)
        self.app.editors.controller(for: package)?.window.close()
    }

    @Test func withNothingToRecordItWaitsForTheEdits() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (edited, model) = try await editorWithTyping()
        await app.finishWork(within: .seconds(600))
        #expect(try ProjectFile.load(package: edited) == model.project)
        #expect(model.project.style.padding == 0)
    }
}

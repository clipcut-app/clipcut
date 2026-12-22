import AppKit
import ClipCutCapture
import Foundation
import Testing

@testable import ClipCutApp

/// The screen is not read until the person has been told macOS will ask about it. Runs on
/// the macOS CI jobs, as LaunchTests does: the toolbar goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct ScreenAskTests {
    /// Never films: each start is counted and turned down.
    final class Engine: RecordingEngine {
        var starts = 0
        func start(_ target: RecordingTarget) async -> Bool {
            starts += 1
            return false
        }
        func stop() async -> CaptureEnding? { nil }
        func discard() async -> URL? { nil }
        var onEnded: (@MainActor (CaptureEnding) -> Void)?
        var package: URL? { nil }
        var folder: URL { FileManager.default.temporaryDirectory }
        func diskSpace() async -> (free: Int64, written: Int64)? { nil }
    }

    @MainActor final class Reads {
        var count = 0
        var answer = RecorderToolbarController.ScreenAnswer.allowed
        /// Runs while the read waits for its answer.
        var meanwhile: () -> Void = {}
    }

    let engine = Engine()
    let reads = Reads()
    let toolbar: RecorderToolbarController

    init() throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "ScreenAskTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        model.countdownOn = false
        toolbar = RecorderToolbarController(model: model, defaults: defaults)
        toolbar.engine = engine
        // An area on every display, for the tests that use Area mode.
        for id in NSScreen.screens.compactMap(\.displayIdentifier) {
            AreaMemory(defaults: defaults).save(CGRect(x: 100, y: 100, width: 400, height: 300), forDisplay: id)
        }
        toolbar.readScreen = { [reads] in
            reads.count += 1
            reads.meanwhile()
            return reads.answer
        }
        toolbar.show(takingFocus: false)
    }

    func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    @Test func recordExplainsFirstThenReadsThenFilms() async throws {
        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == .screenAsk)
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 0)
        #expect(engine.starts == 0)

        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == .screenAsking)
        try await wait { engine.starts == 1 }
        #expect(reads.count == 1)
        toolbar.hide()
    }

    @Test func continueReadsThenFilms() async throws {
        toolbar.toggleRecording()
        toolbar.pressStatusButton()
        #expect(toolbar.model.status.shown == .screenAsking)
        try await wait { engine.starts == 1 }
        #expect(reads.count == 1)
        toolbar.hide()
    }

    @Test func continueConfirmsAnOpenAreaAsRecordDoes() async throws {
        toolbar.model.stepMode(by: -1)
        try #require(toolbar.model.mode == .area && toolbar.model.canRecord)
        toolbar.toggleRecording()
        toolbar.model.choose(.area)
        #expect(toolbar.model.status.shown == .screenAsk)
        toolbar.pressStatusButton()
        #expect(toolbar.model.status.shown == .screenAsking)
        try await wait { engine.starts == 1 }
        #expect(reads.count == 1)
        toolbar.hide()
    }

    @Test func aModeChangeWhileMacOSIsAskingMeansNothingIsFilmed() async throws {
        // On to Area and back, so there is something to film when the yes comes.
        reads.meanwhile = { [toolbar] in
            toolbar.model.stepMode(by: -1)
            toolbar.model.stepMode(by: 1)
        }
        toolbar.toggleRecording()
        toolbar.pressStatusButton()
        try await wait { reads.count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(toolbar.model.canRecord)
        #expect(engine.starts == 0)
        #expect(toolbar.model.status.shown == nil)
        toolbar.hide()
    }

    @Test func aModeChangeLetsAnAccessCheckFinish() async throws {
        toolbar.toggleRecording()
        toolbar.model.hasScreenAccess = false
        toolbar.pressStatusButton()
        #expect(toolbar.model.status.shown == .screenAsking)
        toolbar.model.stepMode(by: 1)
        #expect(toolbar.model.status.shown == .permissionNeeded)
        try await wait { toolbar.model.hasScreenAccess }
        #expect(toolbar.model.status.shown == nil)
        #expect(reads.count == 1)
        #expect(engine.starts == 0)
        toolbar.hide()
    }

    @Test func nothingIsFilmedWhenMacOSIsToldNo() async throws {
        reads.answer = .refused
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { toolbar.model.status.shown == .screenRefused }
        #expect(engine.starts == 0)
        // Record stays on: the next press asks again, without the sentence.
        #expect(toolbar.model.canRecord)
        reads.answer = .allowed
        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == nil)
        try await wait { engine.starts == 1 }
        #expect(reads.count == 2)
        toolbar.hide()
    }

    @Test func anyErrorWhileMacOSIsAskingCountsAsNo() async throws {
        reads.answer = .failed
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { toolbar.model.status.shown == .screenRefused }
        #expect(engine.starts == 0)
        toolbar.hide()
    }

    @Test func anErrorOnALaterRecordingIsAFailedStart() async throws {
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        // The engine turns the first recording down, which leaves the same sentence.
        try await wait { toolbar.model.status.shown == .startFailed }
        reads.answer = .failed
        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == nil)
        try await wait { toolbar.model.status.shown == .startFailed }
        #expect(reads.count == 2)
        #expect(engine.starts == 1)
        toolbar.hide()
    }

    @Test func aModeChangeDropsTheSentence() async throws {
        toolbar.toggleRecording()
        toolbar.model.stepMode(by: 1)
        #expect(toolbar.model.status.shown == nil)
        toolbar.model.stepMode(by: -1)
        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == .screenAsk)
        #expect(reads.count == 0)
        toolbar.hide()
        #expect(toolbar.model.status.shown == nil)
    }
}

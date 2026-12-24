import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// What the toolbar does when writing a recording has failed. Runs on the macOS CI jobs, as
/// LaunchTests does: the toolbar goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct RecordingEndTests {
    /// Films nothing, and ends as the test says.
    final class Engine: RecordingEngine {
        var stopsAs: CaptureEnding?
        func start(_ target: RecordingTarget) async -> Bool { true }
        func stop() async -> CaptureEnding? { stopsAs }
        func discard() async -> URL? { nil }
        var onEnded: (@MainActor (CaptureEnding) -> Void)?
        var package: URL? = URL(filePath: "/Movies/ClipCut/Demo.clipcut")
        var folder: URL { FileManager.default.temporaryDirectory }
        func diskSpace() async -> (free: Int64, written: Int64)? { nil }
    }

    @MainActor final class Opened {
        var editors: [[Bool]] = []
    }

    let engine = Engine()
    let opened = Opened()
    let toolbar: RecorderToolbarController

    init() throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "RecordingEndTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        model.countdownOn = false
        toolbar = RecorderToolbarController(model: model, defaults: defaults)
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.onOpenEditor = { [opened] in opened.editors.append([$0, $1]) }
        toolbar.show(takingFocus: false)
    }

    func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    func record() async throws {
        // Once for the sentence about macOS's question, and once to go on from it.
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { toolbar.model.phase == .recording }
    }

    @Test func oneThatEndsByItselfWithNothingToOpenSaysSoUnderTheToolbar() async throws {
        try await record()
        engine.onEnded?(.unsaved(.diskFull))
        let shown = try #require(toolbar.model.status.shown)
        #expect(shown == .saveFailed(try #require(engine.package), diskFull: true))
        #expect(shown.buttonTitle == "Show in Finder")
        #expect(toolbar.model.phase == .idle)
        #expect(toolbar.model.stopNotice == nil)
        #expect(opened.editors.isEmpty)
        toolbar.hide()
    }

    @Test(arguments: [(StopNotice.Reason.diskFull, true), (.writeFailed, true), (.other, false)])
    func afterStopTheEditorIsToldWhetherTheEndIsMissing(reason: StopNotice.Reason, isMissing: Bool) async throws {
        try await record()
        engine.stopsAs = .saved(reason, length: .seconds(58))
        toolbar.toggleRecording()
        try await wait { !opened.editors.isEmpty }
        #expect(opened.editors == [[true, isMissing]])
        #expect(toolbar.model.status.shown == nil)
        toolbar.hide()
    }

    @Test func oneThatEndsByItselfAndOpensIsNamedOnTheStripOnly() async throws {
        try await record()
        engine.onEnded?(.saved(.diskFull, length: .seconds(58)))
        #expect(toolbar.model.stopNotice?.sentence == "Disk full. Saved up to 0:58.")
        #expect(opened.editors == [[false, false]])
        toolbar.hide()
    }
}

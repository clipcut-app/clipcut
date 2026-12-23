import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// The display the toolbar is on is unplugged before a recording. A CI Mac has one display,
/// so the toolbar is told that it was on another, which is not connected.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct DisplayGoneTests {
    let engine = ScreenAskTests.Engine()
    let toolbar: RecorderToolbarController
    let main: NSScreen
    let gone: StatusMessage

    init() throws {
        _ = NSApplication.shared
        main = try #require(NSScreen.screens.first)
        gone = .displayGone(switchedTo: main.localizedName)
        let defaults = try #require(UserDefaults(suiteName: "DisplayGoneTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        toolbar = RecorderToolbarController(model: model, defaults: defaults)
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.show(takingFocus: false)
        try #require(toolbar.barDisplay != nil)
        // The toolbar explains macOS's question once, and access can be off on this Mac.
        toolbar.model.status = StatusMessages()
    }

    func displaysChange() {
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    @Test func theToolbarMovesToTheMainDisplayAndSaysSo() async throws {
        toolbar.displayGoneLasts = .milliseconds(300)
        toolbar.model.mode = .area
        toolbar.barDisplay = "unplugged"
        toolbar.model.displayName = "Unplugged"
        displaysChange()
        #expect(toolbar.model.status.all.contains(gone))
        #expect(toolbar.model.mode == .display)
        #expect(toolbar.model.displayName == main.localizedName)
        #expect(toolbar.barDisplay == main.displayIdentifier)
        try await wait { !toolbar.model.status.all.contains(gone) }
        toolbar.hide()
    }

    @Test func aModeOrRecordEndsTheSentence() {
        toolbar.barDisplay = "unplugged"
        displaysChange()
        toolbar.model.stepMode(by: 1)
        #expect(!toolbar.model.status.all.contains(gone))
        toolbar.hide()
    }

    @Test func aWindowStaysChosen() {
        toolbar.model.mode = .window
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(toolbar.model.mode == .window)
        #expect(toolbar.model.status.all.contains(gone))
        toolbar.hide()
    }

    @Test func aChangeThatKeepsTheDisplaySaysNothing() {
        toolbar.model.mode = .area
        displaysChange()
        #expect(!toolbar.model.status.all.contains(gone))
        #expect(toolbar.model.mode == .area)
        toolbar.hide()
    }

    @Test func aHiddenToolbarSaysNothing() {
        toolbar.model.mode = .area
        toolbar.hide()
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(!toolbar.model.status.all.contains(gone))
        #expect(toolbar.model.mode == .area)
    }

    @Test func aCountdownEndsAndNothingIsFilmed() async throws {
        toolbar.model.countdownOn = true
        // The first press explains macOS's question, the second one reads the screen.
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait {
            if case .countdown = toolbar.model.phase { true } else { false }
        }
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(toolbar.model.phase == .idle)
        #expect(toolbar.model.status.all.contains(gone))
        try await Task.sleep(for: .seconds(3.5))
        #expect(engine.starts == 0)
        toolbar.hide()
    }

    @Test func aRecordingWaitingForMacOSIsNotFilmedElsewhere() async throws {
        toolbar.model.countdownOn = false
        let reads = ScreenAskTests.Reads()
        toolbar.readScreen = { await withCheckedContinuation { reads.held.append($0) } }
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { !reads.held.isEmpty }
        toolbar.barDisplay = "unplugged"
        displaysChange()
        for read in reads.held { read.resume(returning: .allowed) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(engine.starts == 0)
        toolbar.hide()
    }
}

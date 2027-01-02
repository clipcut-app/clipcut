import AppKit
import Foundation
import Testing

@testable import SymlApp

/// The display the toolbar is on is unplugged before a recording. A CI Mac has one display,
/// so the toolbar is told that it was on another, which is not connected.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct DisplayGoneTests {
    let engine = ScreenAskTests.Engine()
    let toolbar: RecorderToolbarController
    let main: NSScreen
    let gone: StatusMessage
    /// Not the one that every other toolbar and picker in the process listens to.
    let notifications = NotificationCenter()

    init() throws {
        _ = NSApplication.shared
        main = try #require(NSScreen.screens.first)
        gone = .displayGone(switchedTo: main.localizedName)
        let defaults = try #require(UserDefaults(suiteName: "DisplayGoneTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        AreaMemory(defaults: defaults).save(
            CGRect(x: 100, y: 100, width: 400, height: 300), forDisplay: try #require(main.displayIdentifier))
        toolbar = RecorderToolbarController(model: model, defaults: defaults, notifications: notifications)
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.show(takingFocus: false)
        try #require(toolbar.barDisplay != nil)
        // The toolbar explains macOS's question once, and access can be off on this Mac.
        toolbar.model.status = StatusMessages()
    }

    func displaysChange() {
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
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

    @Test func aModeRecordOrHidingEndsTheSentence() {
        let presses: [@MainActor () -> Void] = [
            { toolbar.model.stepMode(by: 1) }, { toolbar.toggleRecording() }, { toolbar.hide() },
        ]
        for press in presses {
            toolbar.show(takingFocus: false)
            toolbar.model.mode = .display
            toolbar.barDisplay = "unplugged"
            displaysChange()
            #expect(toolbar.model.status.all.contains(gone))
            press()
            #expect(!toolbar.model.status.all.contains(gone))
        }
    }

    /// The display goes after the countdown, when capture is already starting.
    @Test func aStartThatFailsBecauseTheDisplayWentSaysThat() async throws {
        toolbar.model.countdownOn = false
        toolbar.model.mode = .area
        try #require(toolbar.model.canRecord)
        toolbar.barDisplay = "unplugged"
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { engine.starts == 1 && toolbar.model.phase == .idle }
        #expect(toolbar.model.status.all.contains(gone))
        #expect(!toolbar.model.status.all.contains(.startFailed))
        // Another press films the display it names, not an area drawn on it before.
        #expect(toolbar.model.mode == .display)
        toolbar.hide()
    }

    @Test func aRecordingThatCouldNotBeDeletedIsStillNamed() {
        let left = StatusMessage.discardFailed(URL(filePath: "/tmp/a.syml"), moved: false)
        toolbar.model.mode = .area
        var errors: [ReportedError] = []
        toolbar.model.onError = { errors.append($0) }
        toolbar.model.status.set(left)
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(errors == [.notDeleted], "told of once")
        #expect(toolbar.model.status.all.contains(left))
        #expect(toolbar.model.status.all.contains(gone))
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

    /// Displays that share a name are numbered from the left.
    @Test func theReadoutKeepsUpWithTheNumbers() throws {
        let here = try #require(BarDisplay(main))
        var twin = here
        twin.id = "twin"
        twin.frame.origin.x -= twin.frame.width
        let left = twin
        toolbar.displays = { [here, left] }
        displaysChange()
        #expect(toolbar.model.displayName == "\(here.name) (2)")
        toolbar.displays = { [here] }
        displaysChange()
        #expect(toolbar.model.displayName == here.name)
        toolbar.hide()
    }

    /// It could name another display than the one chosen next.
    @Test func openingTheDisplayPickerEndsTheSentence() throws {
        let here = try #require(BarDisplay(main))
        var other = here
        other.id = "other"
        other.frame.origin.x += other.frame.width
        let right = other
        toolbar.displays = { [here, right] }
        toolbar.model.mode = .display
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(toolbar.model.status.all.contains { if case .displayGone = $0 { true } else { false } })
        toolbar.model.choose(.display, byKeyboard: true)
        #expect(toolbar.displayPicker.isOpen)
        #expect(!toolbar.model.status.all.contains { if case .displayGone = $0 { true } else { false } })
        // So does choosing from the list.
        toolbar.displayPicker.cancel()
        toolbar.barDisplay = "unplugged"
        displaysChange()
        #expect(toolbar.model.status.all.contains { if case .displayGone = $0 { true } else { false } })
        toolbar.displayMenu(byKeyboard: true).performActionForItem(at: 1)
        #expect(toolbar.barDisplay == right.id)
        #expect(!toolbar.model.status.all.contains { if case .displayGone = $0 { true } else { false } })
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

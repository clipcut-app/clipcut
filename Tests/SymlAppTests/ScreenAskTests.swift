import AppKit
import Foundation
import SymlCapture
import Testing

@testable import SymlApp

/// The screen is not read until the person has been told macOS will ask about it. Runs on
/// the macOS CI jobs, as LaunchTests does: the toolbar goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct ScreenAskTests {
    /// Never films: each start is counted and turned down.
    final class Engine: RecordingEngine {
        var starts = 0
        var target: RecordingTarget?
        func prepare() {}
        func start(_ target: RecordingTarget) async -> Bool {
            starts += 1
            self.target = target
            return false
        }
        func stop() async -> CaptureEnding? { nil }
        func discard() async -> URL? { nil }
        var onEnded: (@MainActor (CaptureEnding) -> Void)?
        var package: URL? { nil }
        var folder: URL { FileManager.default.temporaryDirectory }
        var skippedFolder: URL? { nil }
        func diskSpace() async -> (free: Int64, written: Int64)? { nil }
    }

    @MainActor final class Reads {
        var count = 0
        var answer = RecorderToolbarController.ScreenAnswer.allowed
        /// Runs while the read waits for its answer.
        var meanwhile: () -> Void = {}
        /// While set, reads get no answer until the test gives one.
        var holds = false
        var held: [CheckedContinuation<RecorderToolbarController.ScreenAnswer, Never>] = []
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
            if reads.holds { return await withCheckedContinuation { reads.held.append($0) } }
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

    /// Settings closes then: at the press, and again if it was opened while macOS asked.
    @Test func recordSaysSoBeforeAnythingIsFilmed() async throws {
        var said: [Int] = []
        toolbar.onWillRecord = { [engine] in said.append(engine.starts) }
        toolbar.toggleRecording()
        #expect(said == [0])
        toolbar.toggleRecording()
        try await wait { engine.starts == 1 }
        #expect(said == [0, 0, 0])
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

    @Test func reportTakesTheSentenceAwayAndOpensTheReport() async throws {
        var reports: [ReportedError] = []
        toolbar.onReport = { reports.append($0) }
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { toolbar.model.status.shown == .startFailed }
        toolbar.pressStatusButton()
        #expect(toolbar.model.status.shown == nil)
        #expect(reports == [.startFailed])
        toolbar.hide()
    }

    /// As on a Mac where the sentence before macOS asks has been seen.
    func seeTheSentence() throws {
        try #require(!toolbar.model.mayReadScreen() && toolbar.model.mayReadScreen())
        toolbar.model.status.dropScreenAsk()
    }

    @Test func theShortcutFilmsTheAreaBeingChosen() async throws {
        try seeTheSentence()
        toolbar.model.choose(.area)
        try #require(toolbar.isPicking && toolbar.model.canRecord)
        toolbar.toggleRecording()
        #expect(!toolbar.isPicking)
        try await wait { engine.starts == 1 }
        toolbar.hide()
    }

    @Test func theShortcutFilmsTheWindowChosenBefore() async throws {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        try seeTheSentence()
        toolbar.model.choose(.window)
        let choice = WindowChoice(
            id: UInt32(window.windowNumber), processID: ProcessInfo.processInfo.processIdentifier, app: "Tests",
            title: "Test")
        // The window server lists a new window a moment later, and Record drops one it doesn't.
        try await wait { WindowPickerController.exists(choice) }
        toolbar.model.window = choice
        try #require(toolbar.isPicking)
        toolbar.toggleRecording()
        #expect(!toolbar.isPicking)
        try await wait { engine.starts == 1 }
        toolbar.hide()
    }

    @Test(arguments: [RecordingMode.area, .window])
    func theShortcutLeavesThePickerOpenWithNothingChosen(_ mode: RecordingMode) async throws {
        try seeTheSentence()
        toolbar.model.choose(mode)
        toolbar.model.area = nil
        toolbar.model.window = nil
        toolbar.toggleRecording()
        try await Task.sleep(for: .milliseconds(200))
        #expect(toolbar.isPicking)
        #expect(engine.starts == 0)
        #expect(reads.count == 0)
        toolbar.hide()
        #expect(!toolbar.isPicking)
    }

    @Test func theShortcutLeavesThePickerOpenWhenTheChosenWindowHasClosed() async throws {
        try seeTheSentence()
        toolbar.model.choose(.window)
        toolbar.model.window = WindowChoice(
            id: .max, processID: ProcessInfo.processInfo.processIdentifier, app: "Tests", title: "Closed")
        toolbar.toggleRecording()
        try await Task.sleep(for: .milliseconds(200))
        #expect(toolbar.isPicking)
        #expect(toolbar.model.window == nil)
        #expect(engine.starts == 0)
        toolbar.hide()
    }

    /// A Mac where macOS never answers.
    func recordWithoutAnAnswer() throws {
        try seeTheSentence()
        toolbar.answerWait = .milliseconds(300)
        reads.holds = true
        toolbar.toggleRecording()
    }

    @Test func aReadWithoutAnAnswerSaysSoAndRecordReadsAgain() async throws {
        try recordWithoutAnAnswer()
        // Too soon: the press changes nothing. Before any await, so the wait can't be over.
        #expect(toolbar.model.status.shown == nil)
        toolbar.toggleRecording()
        try await wait { toolbar.model.status.shown == .screenWaiting }
        #expect(reads.count == 1)

        toolbar.toggleRecording()
        #expect(toolbar.model.status.shown == .screenWaiting)
        try await wait { reads.held.count == 2 }
        // The dropped read's yes comes late and starts nothing.
        reads.held[0].resume(returning: .allowed)
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.starts == 0)
        #expect(toolbar.model.status.shown == .screenWaiting)

        reads.held[1].resume(returning: .allowed)
        try await wait { engine.starts == 1 }
        #expect(!toolbar.model.status.all.contains(.screenWaiting))
        toolbar.hide()
    }

    @Test func hidingTheToolbarEndsTheWait() async throws {
        try recordWithoutAnAnswer()
        try await wait { toolbar.model.status.shown == .screenWaiting }
        toolbar.hide()
        #expect(toolbar.model.status.shown == nil)
        reads.held[0].resume(returning: .allowed)
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.starts == 0)
    }

    @Test func comingBackLeavesAnAccessCheckAlone() async throws {
        toolbar.answerWait = .milliseconds(50)
        reads.holds = true
        toolbar.toggleRecording()
        toolbar.model.hasScreenAccess = false
        toolbar.pressStatusButton()
        toolbar.model.stepMode(by: 1)
        try await wait { reads.held.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        // The access sentence stays: its button is the way on.
        #expect(toolbar.model.status.shown == .permissionNeeded)
        toolbar.checkScreenAccess()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 1)
        reads.held[0].resume(returning: .allowed)
        try await wait { toolbar.model.hasScreenAccess }
        #expect(toolbar.model.status.shown == nil)
        toolbar.hide()
    }

    @Test func theFirstSentenceStaysWhileMacOSIsAsking() async throws {
        toolbar.answerWait = .milliseconds(50)
        reads.holds = true
        toolbar.toggleRecording()
        toolbar.pressStatusButton()
        try await wait { reads.held.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(toolbar.model.status.shown == .screenAsking)
        // Record reads again here too, still beside the same sentence.
        toolbar.toggleRecording()
        try await wait { reads.held.count == 2 }
        #expect(toolbar.model.status.shown == .screenAsking)
        reads.held[0].resume(returning: .allowed)
        reads.held[1].resume(returning: .refused)
        try await wait { toolbar.model.status.shown == .screenRefused }
        #expect(engine.starts == 0)
        toolbar.hide()
    }

    /// macOS's prompt has its own way to System Settings, and stays up until one of its
    /// buttons is pressed.
    @Test func systemSettingsOpensOnlyOnceMacOSHasAsked() async throws {
        let did = replaceAccess(identity: "a new build")
        turnAccessOff()
        #expect(toolbar.model.status.shown == .accessAsk)
        toolbar.pressStatusButton()
        #expect(did.steps == ["ask"])
        #expect(toolbar.model.status.shown == .permissionNeeded)
        // The second half of a double click. Before any await, so it can't come late.
        toolbar.pressStatusButton()
        #expect(did.steps == ["ask"])
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval) + .milliseconds(50))
        toolbar.pressStatusButton()
        #expect(did.steps == ["ask", "open"])
        toolbar.hide()
    }

    @Test func aBuildMacOSDoesNotKnowIsAskedAboutAgain() {
        _ = replaceAccess(identity: "one build")
        turnAccessOff()
        toolbar.pressStatusButton()
        turnAccessOff()
        #expect(toolbar.model.status.shown == .permissionNeeded)
        _ = replaceAccess(identity: "the next build")
        turnAccessOff()
        #expect(toolbar.model.status.shown == .accessAsk)
        toolbar.hide()
    }

    /// Turned off later: macOS has its answer already and would show no prompt.
    @Test func systemSettingsOpensAtOnceWhenAccessWasOnBefore() async throws {
        let did = replaceAccess(identity: "a build that was let in")
        toolbar.toggleRecording()
        toolbar.model.hasScreenAccess = false
        toolbar.pressStatusButton()
        try await wait { toolbar.model.hasScreenAccess }
        turnAccessOff()
        #expect(toolbar.model.status.shown == .permissionNeeded)
        toolbar.pressStatusButton()
        #expect(did.steps == ["open"])
        toolbar.hide()
    }

    @MainActor final class Steps { var steps: [String] = [] }

    /// macOS's prompt, turned down, brings Syml back to the front. Reading the screen then
    /// could bring the prompt straight back.
    @Test func comingBackReadsOnlyAfterSystemSettings() async throws {
        try seeTheSentence()
        reads.answer = .refused
        _ = replaceAccess(identity: "a new build")
        turnAccessOff()
        toolbar.pressStatusButton()
        toolbar.checkScreenAccess()
        toolbar.cameToFront("com.apple.accessibility.universalAccessAuthWarn")
        toolbar.checkScreenAccess()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 0)
        #expect(toolbar.model.status.shown == .permissionNeeded)

        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { reads.count == 1 }
        // Refused: coming back from anywhere else doesn't read again.
        try await Task.sleep(for: .milliseconds(100))
        toolbar.checkScreenAccess()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 1)

        reads.answer = .allowed
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { toolbar.model.hasScreenAccess }
        #expect(reads.count == 2)
        #expect(toolbar.model.status.shown == nil)
        toolbar.hide()
    }

    /// A Mac where macOS has asked, and its own answer stays "off" in the running app.
    private func askMacOS(settingsInFront: @escaping () -> Bool = { false }) throws {
        try seeTheSentence()
        _ = replaceAccess(identity: "a new build")
        toolbar.access.settingsInFront = settingsInFront
        turnAccessOff()
        toolbar.pressStatusButton()
    }

    @Test func aVisitBeforeMacOSAskedDoesNotCount() async throws {
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        try askMacOS()
        toolbar.checkScreenAccess()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 0)
        toolbar.hide()
    }

    /// The toolbar takes a click without leaving System Settings, so nothing says it came back.
    @Test func systemSettingsStillInFrontReadsAtEachClick() async throws {
        reads.answer = .refused
        try askMacOS(settingsInFront: { true })
        toolbar.checkScreenAccess()
        try await wait { reads.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        reads.answer = .allowed
        toolbar.checkScreenAccess()
        try await wait { toolbar.model.hasScreenAccess }
        #expect(reads.count == 2)
        // Turned off again before leaving.
        reads.answer = .refused
        toolbar.access.settingsInFront = { false }
        toolbar.checkScreenAccess()
        try await wait { reads.count == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!toolbar.model.hasScreenAccess)
        toolbar.hide()
    }

    @Test func accessFoundOnStaysOn() async throws {
        try askMacOS()
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { toolbar.model.hasScreenAccess }
        // Shown again, or back from another app, without a visit in between. Record works at
        // once: ⇧⌘2 shows a hidden toolbar and starts in the same press.
        toolbar.checkScreenAccess()
        #expect(toolbar.model.hasScreenAccess)
        #expect(reads.count == 1)
        #expect(toolbar.model.status.shown == nil)
        // After another visit it is checked again.
        reads.answer = .refused
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { reads.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!toolbar.model.hasScreenAccess)
        toolbar.hide()
    }

    @Test func aFailedCheckAfterAVisitIsMadeAgain() async throws {
        try askMacOS()
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { toolbar.model.hasScreenAccess }
        reads.answer = .failed
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { reads.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!toolbar.model.hasScreenAccess)
        reads.answer = .allowed
        toolbar.checkScreenAccess()
        try await wait { toolbar.model.hasScreenAccess }
        #expect(reads.count == 3)
        toolbar.hide()
    }

    @Test func hidingDuringTheCheckChecksAgainLater() async throws {
        try askMacOS()
        reads.holds = true
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await wait { reads.held.count == 1 }
        toolbar.hide()
        reads.held[0].resume(returning: .allowed)
        reads.holds = false
        toolbar.show(takingFocus: false)
        try await wait { toolbar.model.hasScreenAccess }
        #expect(reads.count == 2)
        toolbar.hide()
    }

    /// System Settings is often open for something else.
    @Test func systemSettingsAloneReadsNothing() async throws {
        try seeTheSentence()
        _ = replaceAccess(identity: "a new build")
        toolbar.cameToFront(ScreenRecordingAccess.systemSettings)
        toolbar.checkScreenAccess()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.count == 0)
        #expect(toolbar.model.status.shown == .accessAsk)
        toolbar.hide()
    }

    /// Notes what would be asked and opened, and does neither. Access is off.
    private func replaceAccess(identity: String) -> Steps {
        let did = Steps()
        toolbar.access = ScreenRecordingAccess(
            defaults: toolbar.access.defaults, identity: identity, isOn: { false },
            settingsInFront: { false }, askMacOS: { did.steps.append("ask") }, openList: { did.steps.append("open") })
        return did
    }

    /// A mode change says again what is needed.
    private func turnAccessOff() {
        toolbar.model.hasScreenAccess = false
        toolbar.model.stepMode(by: 1)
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

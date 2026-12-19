import Foundation
import Testing

@testable import ClipCutApp

@Suite struct RecordingFlowTests {
    /// Runs the first wait among `effects`, as the controller would once its delay passes.
    func fireWait(_ flow: inout RecordingFlow, from effects: [RecordingFlow.Effect]) -> [RecordingFlow.Effect] {
        for case .wait(_, let event, let step) in effects {
            return flow.handle(event, step: step)
        }
        Issue.record("No wait in \(effects)")
        return []
    }

    @Test func countsDownThreeTwoOneThenFlashesAndStarts() {
        var flow = RecordingFlow()
        var effects = flow.record(countdown: 3, reduceMotion: false)
        #expect(flow.phase == .countdown(3))
        #expect(effects.contains(.showToolbar(false)))
        #expect(effects.contains(.announce("3")))
        #expect(effects.contains(.wait(.seconds(1), .countdownTick, step: flow.step)))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .countdown(2))
        #expect(effects.contains(.announce("2")))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .countdown(1))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .flash)
        #expect(effects == [.wait(RecordingFlow.flashLength, .flashEnded, step: flow.step)])
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .starting)
        #expect(effects == [.startCapture])
        #expect(flow.captureStarted() == [.announce("Recording")])
        #expect(flow.phase == .recording)
    }

    @Test func reduceMotionCutsStraightFromOneToCapture() {
        var flow = RecordingFlow()
        var effects = flow.record(countdown: 3, reduceMotion: true)
        for _ in 0..<3 { effects = fireWait(&flow, from: effects) }
        #expect(flow.phase == .starting)
        #expect(effects == [.startCapture])
    }

    @Test func countdownOffStartsOnThePress() {
        var flow = RecordingFlow()
        #expect(flow.record(countdown: nil, reduceMotion: false) == [.showToolbar(false), .startCapture])
        #expect(flow.phase == .starting)
    }

    @Test func escDuringTheCountdownGoesBackAndItsTicksAreIgnored() {
        var flow = RecordingFlow()
        let first = flow.record(countdown: 3, reduceMotion: false)
        #expect(flow.escape() == [.showToolbar(true)])
        #expect(flow.phase == .idle)
        // A new countdown, then the old one's tick arrives late.
        _ = flow.record(countdown: 3, reduceMotion: false)
        #expect(fireWait(&flow, from: first).isEmpty)
        #expect(flow.phase == .countdown(3))
    }

    @Test func discardAsksFirstAndTheRowClosesItselfAfterSixSeconds() {
        var flow = recording()
        let effects = flow.askToDiscard()
        #expect(flow.phase == .confirmingDiscard)
        #expect(effects == [.wait(.seconds(6), .confirmTimedOut, step: flow.step)])
        _ = fireWait(&flow, from: effects)
        #expect(flow.phase == .recording)
    }

    @Test func keepAndEscCloseTheConfirmRow() {
        var flow = recording()
        let effects = flow.askToDiscard()
        #expect(flow.keep().isEmpty)
        #expect(flow.phase == .recording)
        // The old row's timeout does nothing to a second question.
        _ = flow.askToDiscard()
        #expect(fireWait(&flow, from: effects).isEmpty)
        #expect(flow.phase == .confirmingDiscard)
        _ = flow.escape()
        #expect(flow.phase == .recording)
    }

    @Test func discardThrowsTheRecordingAwayAndBringsTheToolbarBack() {
        var flow = recording()
        _ = flow.askToDiscard()
        #expect(flow.confirmDiscard() == [.discardCapture])
        #expect(flow.phase == .discarding)
        #expect(flow.captureEnded(openEditor: false) == [.showToolbar(true)])
        #expect(flow.phase == .idle)
    }

    @Test func stopShowsSavingOnlyAfter400Milliseconds() {
        var flow = recording()
        let effects = flow.stop()
        #expect(effects == [.stopCapture, .wait(.milliseconds(400), .savingSlow, step: flow.step)])
        #expect(flow.phase == .stopping(showsSaving: false))
        _ = fireWait(&flow, from: effects)
        #expect(flow.phase == .stopping(showsSaving: true))
        #expect(flow.captureEnded(openEditor: true) == [.openEditor])
        #expect(flow.phase == .idle)
    }

    @Test func aQuickSaveNeverShowsSaving() {
        var flow = recording()
        let effects = flow.stop()
        _ = flow.captureEnded(openEditor: true)
        #expect(fireWait(&flow, from: effects).isEmpty)
        #expect(flow.phase == .idle)
    }

    @Test func shiftCommandTwoStartsAndStops() {
        var flow = RecordingFlow()
        #expect(flow.toggle(countdown: nil, reduceMotion: false) == [.showToolbar(false), .startCapture])
        // Pressed again before capture runs: nothing to stop yet.
        #expect(flow.toggle(countdown: nil, reduceMotion: false).isEmpty)
        _ = flow.captureStarted()
        #expect(flow.toggle(countdown: nil, reduceMotion: false).first == .stopCapture)
        // Stop also works from the confirm row.
        var asking = recording()
        _ = asking.askToDiscard()
        #expect(asking.toggle(countdown: 3, reduceMotion: false).first == .stopCapture)
    }

    @Test func pressesOutOfTurnDoNothing() {
        var flow = RecordingFlow()
        #expect(flow.stop().isEmpty)
        #expect(flow.askToDiscard().isEmpty)
        #expect(flow.confirmDiscard().isEmpty)
        #expect(flow.escape().isEmpty)
        #expect(flow.captureStarted().isEmpty)
        #expect(flow.captureEnded(openEditor: true).isEmpty)
        var running = recording()
        #expect(running.record(countdown: 3, reduceMotion: false).isEmpty)
        #expect(running.escape().isEmpty)
    }

    @Test func captureThatFailsToStartBringsTheToolbarBack() {
        var flow = RecordingFlow()
        _ = flow.record(countdown: nil, reduceMotion: false)
        #expect(flow.captureEnded(openEditor: false) == [.showToolbar(true)])
        #expect(flow.phase == .idle)
    }

    func recording() -> RecordingFlow {
        var flow = RecordingFlow()
        _ = flow.record(countdown: nil, reduceMotion: false)
        _ = flow.captureStarted()
        return flow
    }

    // MARK: Times

    @Test func stripAlwaysShowsHours() {
        #expect(Timecode.strip(.seconds(0)) == "00:00:00")
        #expect(Timecode.strip(.seconds(252)) == "00:04:12")
        #expect(Timecode.strip(.seconds(3600 * 25 + 61)) == "25:01:01")
        #expect(Timecode.strip(.milliseconds(1999)) == "00:00:01")
    }

    @Test func messagesUseMinutesUnderAnHour() {
        #expect(Timecode.message(.seconds(42)) == "0:42")
        #expect(Timecode.message(.seconds(3599)) == "59:59")
        #expect(Timecode.message(.seconds(3600)) == "1:00:00")
        #expect(Timecode.discardQuestion(.seconds(42)) == "Discard this recording? 0:42 will be lost.")
    }

    @Test func voiceOverReadsTheTimeInWords() {
        #expect(Timecode.spoken(.seconds(252)) == "Recording, 4 minutes 12 seconds")
        #expect(Timecode.spoken(.seconds(1)) == "Recording, 1 second")
        #expect(Timecode.spoken(.seconds(3661)) == "Recording, 1 hour 1 minute 1 second")
    }
}

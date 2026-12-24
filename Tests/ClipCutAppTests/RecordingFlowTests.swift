import Foundation
import Testing

@testable import ClipCutApp

@Suite struct RecordingFlowTests {
    /// One refresh at 60 Hz and at 120 Hz.
    let sixty = Duration.nanoseconds(16_666_667)
    let oneTwenty = Duration.nanoseconds(8_333_333)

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
        var effects = flow.record(countdown: 3, reduceMotion: false, refresh: sixty)
        #expect(flow.phase == .countdown(3))
        // The toolbar stays where it is through the countdown.
        #expect(effects == [.announce("3"), .wait(.seconds(1), .countdownTick, step: flow.step)])
        #expect(effects.contains(.wait(.seconds(1), .countdownTick, step: flow.step)))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .countdown(2))
        #expect(effects.contains(.announce("2")))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .countdown(1))
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .flash)
        #expect(effects == [.wait(sixty, .flashEnded, step: flow.step)])
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .starting)
        #expect(effects == [.startCapture(1)])
        // The toolbar folds into the strip once capture runs.
        #expect(flow.captureStarted(1) == [.fold, .announce("Recording")])
        #expect(flow.phase == .recording)
    }

    @Test func theFlashLastsOneRefreshOfTheCountdownsDisplay() {
        var flow = RecordingFlow()
        var effects = flow.record(countdown: 1, reduceMotion: false, refresh: oneTwenty)
        effects = fireWait(&flow, from: effects)
        #expect(flow.phase == .flash)
        #expect(effects == [.wait(oneTwenty, .flashEnded, step: flow.step)])
    }

    @Test func reduceMotionCutsStraightFromOneToCapture() {
        var flow = RecordingFlow()
        var effects = flow.record(countdown: 3, reduceMotion: true, refresh: sixty)
        for _ in 0..<3 { effects = fireWait(&flow, from: effects) }
        #expect(flow.phase == .starting)
        #expect(effects == [.startCapture(1)])
    }

    @Test func countdownOffStartsOnThePress() {
        var flow = RecordingFlow()
        #expect(flow.record(countdown: nil, reduceMotion: false, refresh: sixty) == [.startCapture(1)])
        #expect(flow.phase == .starting)
    }

    @Test func escDuringTheCountdownGoesBackAndItsTicksAreIgnored() {
        var flow = RecordingFlow()
        let first = flow.record(countdown: 3, reduceMotion: false, refresh: sixty)
        #expect(flow.escape().isEmpty)
        #expect(flow.phase == .idle)
        // A new countdown, then the old one's tick arrives late.
        _ = flow.record(countdown: 3, reduceMotion: false, refresh: sixty)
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
        #expect(flow.confirmDiscard() == [.discardCapture(1)])
        #expect(flow.phase == .discarding)
        #expect(flow.captureEnded(1, saved: false) == [.unfold])
        #expect(flow.phase == .idle)
    }

    @Test func stopShowsSavingOnlyAfter400Milliseconds() {
        var flow = recording()
        let effects = flow.stop()
        #expect(effects == [.stopCapture(1), .wait(.milliseconds(400), .savingSlow, step: flow.step)])
        #expect(flow.phase == .stopping(showsSaving: false))
        #expect(fireWait(&flow, from: effects) == [.announce("Saving…")])
        #expect(flow.phase == .stopping(showsSaving: true))
        #expect(flow.captureEnded(1, saved: true) == [.openEditor(wasCutShort: false)])
        #expect(flow.phase == .idle)
    }

    @Test func aStopThatSavedNothingGoesBackToTheToolbar() {
        var flow = recording()
        _ = flow.stop()
        #expect(flow.captureEnded(1, saved: false) == [.unfold])
    }

    @Test func captureThatEndsByItselfOpensTheEditor() {
        var flow = recording()
        #expect(flow.captureEnded(1, saved: true) == [.openEditor(wasCutShort: false)])
        var asking = recording()
        _ = asking.askToDiscard()
        #expect(asking.captureEnded(1, saved: true) == [.openEditor(wasCutShort: false)])
    }

    @Test func captureThatStopsByItselfSaysWhyThenTheStripGoes() {
        var flow = recording()
        let effects = flow.captureStopped(1, .saved(.displayGone, length: .seconds(243)))
        #expect(
            effects == [
                .showStopNotice(.displayGone, length: .seconds(243)), .openEditorBehindStrip,
                .wait(StopNotice.lasts, .stopNoticeEnded, step: flow.step),
            ])
        #expect(flow.phase == .stopNotice)
        #expect(!flow.isRecording)
        // Presses while the notice shows do nothing.
        #expect(flow.stop() == [])
        #expect(flow.toggle(countdown: nil, reduceMotion: false, refresh: sixty) == [])
        #expect(fireWait(&flow, from: effects) == [.hideStrip])
        #expect(flow.phase == .idle)
    }

    @Test func theNoticeShowsWhileTheDiscardQuestionIsUpToo() {
        var flow = recording()
        _ = flow.askToDiscard()
        #expect(
            flow.captureStopped(1, .saved(.other, length: .seconds(9))).first
                == .showStopNotice(.other, length: .seconds(9)))
    }

    /// Nothing says "Saved up to" about a recording that can't be opened.
    @Test func aStopThatCouldNotBeSavedBringsTheToolbarBackAtOnce() {
        var flow = recording()
        #expect(flow.captureStopped(1, .unsaved(.diskFull)) == [.unfold])
        #expect(flow.phase == .idle)
    }

    @Test(arguments: [StopNotice.Reason.diskFull, .writeFailed])
    func aStopWhoseWritingFailedHasTheEditorSayThatTheEndIsMissing(reason: StopNotice.Reason) {
        var flow = recording()
        _ = flow.stop()
        #expect(flow.stopFinished(1, .saved(reason, length: .seconds(58))) == [.openEditor(wasCutShort: true)])
        // Writing that failed by itself in the same moment.
        var both = recording()
        _ = both.stop()
        #expect(both.captureStopped(1, .saved(reason, length: .seconds(58))) == [.openEditor(wasCutShort: true)])
        // The strip has said it.
        var alone = recording()
        #expect(alone.captureStopped(1, .saved(reason, length: .seconds(58))).contains(.openEditorBehindStrip))
    }

    @Test func shiftCommandTwoEndsTheNoticeEarlySoANewRecordingCanStart() {
        var flow = recording()
        let effects = flow.captureStopped(1, .saved(.other, length: .seconds(5)))
        #expect(flow.endStopNotice() == [.hideStrip])
        #expect(flow.phase == .idle)
        // The notice's own end, later, is ignored.
        #expect(fireWait(&flow, from: effects) == [])
        #expect(flow.record(countdown: nil, reduceMotion: false, refresh: sixty) == [.startCapture(2)])
    }

    @Test func aStopWithNothingFilmedIsAFailedStart() {
        var flow = recording()
        #expect(flow.captureStopped(1, .nothingFilmed) == [.unfold, .startFailed])
        #expect(flow.phase == .idle)
    }

    @Test func aStopByItselfDuringAStopEndsAsTheStopDoes() {
        var flow = recording()
        _ = flow.stop()
        #expect(flow.captureStopped(1, .saved(.other, length: .seconds(1))) == [.openEditor(wasCutShort: false)])
        var late = recording()
        #expect(late.captureStopped(2, .saved(.other, length: .seconds(1))) == [])
    }

    @Test func aStopThatCouldNotFinishTheMovieOpensTheToolbarAgain() {
        var flow = recording()
        let stopping = flow.stop()
        #expect(flow.stopFinished(1, .unsaved(.diskFull)) == [.unfold])
        #expect(flow.phase == .idle)
        // "Saving…" never comes after.
        #expect(fireWait(&flow, from: stopping) == [])
    }

    @Test func aStopThatSavedOpensTheEditorAndOneThatFilmedNothingIsAFailedStart() {
        var saved = recording()
        _ = saved.stop()
        #expect(saved.stopFinished(1, .saved(.other, length: .seconds(3))) == [.openEditor(wasCutShort: false)])
        var empty = recording()
        _ = empty.stop()
        #expect(empty.stopFinished(1, .nothingFilmed) == [.unfold, .startFailed])
        // An old capture's end is ignored.
        var late = recording()
        _ = late.stop()
        #expect(late.stopFinished(2, .nothingFilmed) == [])
        #expect(late.phase == .stopping(showsSaving: false))
    }

    @Test func aQuickSaveNeverShowsSaving() {
        var flow = recording()
        let effects = flow.stop()
        _ = flow.captureEnded(1, saved: true)
        #expect(fireWait(&flow, from: effects).isEmpty)
        #expect(flow.phase == .idle)
    }

    @Test func shiftCommandTwoStartsAndStops() {
        var flow = RecordingFlow()
        #expect(flow.toggle(countdown: nil, reduceMotion: false, refresh: sixty) == [.startCapture(1)])
        // Pressed again before capture runs: nothing to stop yet.
        #expect(flow.toggle(countdown: nil, reduceMotion: false, refresh: sixty).isEmpty)
        _ = flow.captureStarted(1)
        #expect(flow.toggle(countdown: nil, reduceMotion: false, refresh: sixty).first == .stopCapture(1))
        // Stop also works from the confirm row.
        var asking = recording()
        _ = asking.askToDiscard()
        #expect(asking.toggle(countdown: 3, reduceMotion: false, refresh: sixty).first == .stopCapture(1))
        // During the countdown and the flash it does nothing.
        var counting = RecordingFlow()
        let effects = counting.record(countdown: 1, reduceMotion: false, refresh: sixty)
        #expect(counting.toggle(countdown: 1, reduceMotion: false, refresh: sixty).isEmpty)
        _ = fireWait(&counting, from: effects)
        #expect(counting.phase == .flash)
        #expect(counting.toggle(countdown: 1, reduceMotion: false, refresh: sixty).isEmpty)
    }

    @Test func pressesOutOfTurnDoNothing() {
        var flow = RecordingFlow()
        #expect(flow.stop().isEmpty)
        #expect(flow.askToDiscard().isEmpty)
        #expect(flow.confirmDiscard().isEmpty)
        #expect(flow.escape().isEmpty)
        #expect(flow.captureStarted(1).isEmpty)
        #expect(flow.captureEnded(1, saved: true).isEmpty)
        var running = recording()
        #expect(running.record(countdown: 3, reduceMotion: false, refresh: sixty).isEmpty)
        #expect(running.escape().isEmpty)
    }

    @Test func captureThatFailsToStartBringsTheToolbarBack() {
        var flow = RecordingFlow()
        _ = flow.record(countdown: nil, reduceMotion: false, refresh: sixty)
        #expect(flow.captureEnded(1, saved: false) == [.startFailed])
        #expect(flow.phase == .idle)
        #expect(
            RecordingFlow.startFailedSentence
                == "Could not start filming. Try again, or restart ClipCut if it keeps happening.")
    }

    @Test func escWhileCaptureStartsThrowsItAway() {
        var flow = RecordingFlow()
        _ = flow.record(countdown: nil, reduceMotion: false, refresh: sixty)
        #expect(flow.escape() == [.discardCapture(1)])
        #expect(flow.phase == .discarding)
        // A start that returns after Esc is ignored; the strip never showed.
        #expect(flow.captureStarted(1).isEmpty)
        #expect(flow.captureEnded(1, saved: false).isEmpty)
        #expect(flow.phase == .idle)
    }

    @Test func aLateEndFromTheLastRecordingLeavesTheNextOneAlone() {
        // The stream fails while Stop is in flight, so recording 1 reports its end twice.
        var flow = recording()
        _ = flow.stop()
        #expect(flow.captureEnded(1, saved: true) == [.openEditor(wasCutShort: false)])
        // ⇧⌘2 from the editor starts a countdown, then the late end arrives.
        let ticks = flow.record(countdown: 3, reduceMotion: false, refresh: sixty)
        #expect(flow.captureEnded(1, saved: false).isEmpty)
        #expect(flow.phase == .countdown(3))
        // And while recording 2 runs.
        var effects = ticks
        for _ in 0..<4 { effects = fireWait(&flow, from: effects) }
        #expect(effects == [.startCapture(2)])
        #expect(flow.captureStarted(1).isEmpty)
        _ = flow.captureStarted(2)
        #expect(flow.captureEnded(1, saved: false).isEmpty)
        #expect(flow.phase == .recording)
        #expect(flow.stop().first == .stopCapture(2))
    }

    func recording() -> RecordingFlow {
        var flow = RecordingFlow()
        _ = flow.record(countdown: nil, reduceMotion: false, refresh: sixty)
        _ = flow.captureStarted(1)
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
        #expect(Timecode.spoken(.seconds(240)) == "Recording, 4 minutes")
        #expect(Timecode.spoken(.seconds(3605)) == "Recording, 1 hour 5 seconds")
        #expect(Timecode.spoken(.seconds(7200)) == "Recording, 2 hours")
        #expect(Timecode.spoken(.zero) == "Recording, 0 seconds")
    }
}

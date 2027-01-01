import Foundation
import Testing

@testable import ClipCutApp

@Suite struct StatusMessageTests {
    @Test func theSlipShowsTheMessageThatMattersMost() {
        var messages = StatusMessages()
        #expect(messages.shown == nil)
        messages.set(.displayGone(switchedTo: "Built-in Display"))
        messages.set(.startFailed)
        #expect(messages.shown == .startFailed)
        messages.set(.permissionNeeded)
        #expect(messages.shown == .permissionNeeded)
        messages.clear { $0 == .permissionNeeded }
        #expect(messages.shown == .startFailed)
        messages.clearAfterPress()
        #expect(messages.shown == .displayGone(switchedTo: "Built-in Display"))
        messages.clearDisplayGone()
        #expect(messages.shown == nil)
    }

    @Test func aFailedDiscardShowsAfterAccessAndBeforeAFailedStart() {
        let package = URL(filePath: "/Users/me/Movies/ClipCut/ClipCut 2026-12-19 at 17.21.04.clipcut")
        var messages = StatusMessages()
        messages.set(.startFailed)
        messages.set(.discardFailed(package, moved: false))
        #expect(messages.shown == .discardFailed(package, moved: false))
        messages.set(.permissionNeeded)
        #expect(messages.shown == .permissionNeeded)
        messages.clearAfterPress()
        #expect(messages.all == [.permissionNeeded])
    }

    @Test func aNewDisplayNoticeReplacesTheOld() {
        var messages = StatusMessages()
        messages.set(.displayGone(switchedTo: "Studio Display"))
        messages.set(.displayGone(switchedTo: "Built-in Display"))
        #expect(messages.all == [.displayGone(switchedTo: "Built-in Display")])
    }

    @Test func theSentenceBeforeMacOSAsksTakesThePlaceOfTheAccessOne() {
        var messages = StatusMessages()
        messages.set(.permissionNeeded)
        messages.set(.screenAsk)
        #expect(messages.all == [.screenAsk])
        // Record goes on from it; only a mode change or hiding the bar ends it.
        messages.clearAfterPress()
        #expect(messages.shown == .screenAsk)
        messages.dropScreenAsk()
        #expect(messages.shown == nil)
        messages.set(.screenRefused)
        #expect(messages.shown?.sentence == StatusMessage.permissionNeeded.sentence)
        messages.clearAfterPress()
        #expect(messages.shown == nil)
    }

    @Test func waitingForMacOSOutlastsAPressAndGoesWithTheQuestion() {
        var messages = StatusMessages()
        messages.set(.screenWaiting)
        messages.set(.startFailed)
        #expect(messages.shown == .screenWaiting)
        messages.clearAfterPress()
        #expect(messages.all == [.screenWaiting])
        messages.dropScreenAsk()
        #expect(messages.shown == nil)
    }

    @Test func wordsMatchTheSpec() {
        #expect(
            StatusMessage.screenAsk.sentence
                == "macOS will ask about your screen and audio. ClipCut records the screen only, never sound.")
        #expect(StatusMessage.screenAsk.buttonTitle == "Continue")
        #expect(StatusMessage.screenAsking.sentence == StatusMessage.screenAsk.sentence)
        #expect(StatusMessage.screenAsking.buttonTitle == nil)
        #expect(StatusMessage.screenWaiting.sentence == "Waiting for macOS to answer.")
        #expect(StatusMessage.screenWaiting.buttonTitle == nil)
        #expect(StatusMessage.permissionNeeded.sentence == "ClipCut needs Screen Recording access.")
        #expect(StatusMessage.permissionNeeded.buttonTitle == "Open System Settings")
        #expect(StatusMessage.accessAsk.sentence == StatusMessage.permissionNeeded.sentence)
        #expect(StatusMessage.accessAsk.buttonTitle == "Continue")
        #expect(
            StatusMessage.startFailed.sentence
                == "Could not start filming. Try again, or restart ClipCut if it keeps happening.")
        #expect(StatusMessage.startFailed.buttonTitle == nil)
        let package = URL(filePath: "/tmp/a.clipcut")
        #expect(
            StatusMessage.discardFailed(package, moved: false).sentence
                == "Could not delete the recording. It is still in /tmp.")
        let standard = CaptureEngine.home + "/Movies/ClipCut"
        #expect(
            StatusMessage.discardFailed(URL(filePath: standard + "/a.clipcut"), moved: false).sentence
                == "Could not delete the recording. It is still in ~/Movies/ClipCut.")
        // Renamed in the folder it was recorded in, it is still there.
        let folder = URL(filePath: "/tmp", directoryHint: .isDirectory)
        #expect(StatusMessage.discardLeft(package, recordedIn: folder) == .discardFailed(package, moved: false))
        let elsewhere = StatusMessage.discardLeft(URL(filePath: "/Users/Shared/a.clipcut"), recordedIn: folder)
        #expect(elsewhere.sentence == "Could not delete the recording. It was moved to another folder.")
        #expect(StatusMessage.discardFailed(package, moved: false).buttonTitle == "Show in Finder")
        #expect(
            StatusMessage.saveFailed(package, diskFull: false).sentence
                == "Could not finish saving the recording. It is in /tmp.")
        // One that was moved is not known by its path any more, only by its folder.
        #expect(
            StatusMessage.saveFailed(URL(filePath: "/Volumes/Archive/Clips"), diskFull: false).sentence
                == "Could not finish saving the recording. It is in Archive/Clips.")
        #expect(
            StatusMessage.saveFailed(package, diskFull: true).sentence
                == "Disk full. Could not finish saving the recording.")
        #expect(StatusMessage.saveFailed(package, diskFull: true).buttonTitle == "Show in Finder")
        #expect(
            StatusMessage.displayGone(switchedTo: "Built-in Display").sentence
                == "That display is gone. Switched to Built-in Display.")
    }

    @Test func aFailedSaveStandsWithAFailedDiscardAndGoesAfterAPress() {
        let package = URL(filePath: "/tmp/a.clipcut")
        var messages = StatusMessages()
        messages.set(.displayGone(switchedTo: "Studio Display"))
        messages.set(.startFailed)
        messages.set(.saveFailed(package, diskFull: false))
        #expect(messages.shown == .saveFailed(package, diskFull: false))
        // The newer of the two that stand as high shows.
        messages.set(.discardFailed(package, moved: false))
        #expect(messages.shown == .discardFailed(package, moved: false))
        messages.set(.saveFailed(package, diskFull: true))
        messages.set(.permissionNeeded)
        #expect(messages.shown == .permissionNeeded)
        messages.clearAfterPress()
        #expect(messages.all == [.displayGone(switchedTo: "Studio Display"), .permissionNeeded])
    }
}

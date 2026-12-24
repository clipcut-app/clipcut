import Foundation
import Testing

@testable import ClipCutApp

@Suite struct StopNoticeTests {
    func notice(_ reason: StopNotice.Reason, _ time: Duration = .seconds(243)) -> StopNotice {
        StopNotice(reason: reason, savedUpTo: time, folder: SaveFolderName(URL(filePath: "/Volumes/Archive/Clips")))
    }

    @Test func wordsMatchTheSpec() {
        #expect(notice(.accessTurnedOff).sentence == "Recording stopped. Screen Recording access was turned off.")
        #expect(notice(.displayGone).sentence == "Display disconnected at 4:03. Recording stopped.")
        #expect(notice(.windowClosed, .seconds(72)).sentence == "The window closed at 1:12. Recording stopped.")
        #expect(notice(.diskFull, .seconds(23 * 60 + 41)).sentence == "Disk full. Saved up to 23:41.")
        #expect(notice(.writeFailed, .seconds(58)).sentence == "Could not write to Archive/Clips. Saved up to 0:58.")
        #expect(notice(.other).sentence == "Recording stopped. Saved up to 4:03.")
    }

    @Test func timesPastAnHourShowHours() {
        #expect(notice(.other, .seconds(3_725)).sentence == "Recording stopped. Saved up to 1:02:05.")
    }

    @Test func onlyAWriteFailureHasAButton() {
        #expect(notice(.writeFailed).buttonTitle == "Show in Finder")
        for reason in [StopNotice.Reason.accessTurnedOff, .displayGone, .windowClosed, .diskFull, .other] {
            #expect(notice(reason).buttonTitle == nil)
        }
    }

    @MainActor @Test func showInFinderIsTheStripsOnlyTabStopWhileTheNoticeShows() {
        let model = RecorderToolbarModel(defaults: UserDefaults(suiteName: "StopNoticeTests-\(UUID())")!)
        model.phase = .stopNotice
        model.stopNotice = notice(.writeFailed)
        #expect(model.tabParts == [.noticeButton])
        model.stopNotice = notice(.diskFull)
        #expect(model.tabParts == [])
    }
}

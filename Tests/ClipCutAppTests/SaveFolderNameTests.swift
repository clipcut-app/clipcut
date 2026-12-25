import AppKit
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

@Suite struct SaveFolderNameTests {
    func name(_ path: String) -> SaveFolderName {
        SaveFolderName(URL(filePath: path, directoryHint: .isDirectory), home: "/Users/someone")
    }

    /// `path` in at most `count` characters.
    func shortened(_ path: String, to count: Int) -> String {
        name(path).shortened { $0.count <= count }
    }

    @Test func homeIsATildeAndADiskStartsWithItsName() {
        #expect(name("/Users/someone/Movies/ClipCut").full == "~/Movies/ClipCut")
        #expect(name("/Users/someone").full == "~")
        #expect(name("/Volumes/Archive/Clips").full == "Archive/Clips")
        #expect(name("/Volumes/Archive").full == "Archive")
        // Only a whole folder name counts, and other places keep their path.
        #expect(name("/Users/someone2/Movies").full == "/Users/someone2/Movies")
        #expect(name("/Users/Shared").full == "/Users/Shared")
        #expect(name("/").full == "/")
    }

    @MainActor @Test func lineBreaksAndHiddenMarksNeverReachASentence() {
        #expect(name("/Volumes/Archive/Clips\nof \u{202E}May").full == "Archive/Clips of May")
        for kept in ["Vidéos 動画", "👨‍👩‍👧 Clips", "می‌خواهم"] {
            #expect(name("/Volumes/Archive/" + kept).full == "Archive/" + kept)
        }
        let notice = RecordingStripView.folderNotice(
            URL(filePath: "/Volumes/Archive/Clips\u{2028}A", directoryHint: .isDirectory),
            savingTo: name("/Users/someone/Movies/ClipCut"))
        #expect(notice.text == "Clips A is not available. Saving to ~/Movies/ClipCut.")
    }

    @Test func theMiddleFoldersGoFirst() {
        let path = "/Volumes/Archive/2026/Clients/Clips"
        #expect(shortened(path, to: 40) == "Archive/2026/Clients/Clips")
        #expect(shortened(path, to: 25) == "Archive/…/Clips")
        #expect(shortened(path, to: 15) == "Archive/…/Clips")
        #expect(shortened("/Users/someone/Work/2026/Clips", to: 10) == "~/…/Clips")
        #expect(shortened("/Users/Shared/Work/Clips", to: 16) == "/Users/…/Clips")
    }

    @Test func thenTheLastNameIsCutInTheMiddle() {
        let path = "/Volumes/Archive/2026/Northwind onboarding recordings"
        #expect(shortened(path, to: 30) == "Archive/…/Northwind …ecordings")
        #expect(shortened("/Users/someone/Northwind onboarding", to: 12) == "~/North…ding")
    }

    @Test func aLongDiskNameGivesWayToo() {
        let path = "/Volumes/Northwind onboarding archive/2026/Clips of the week"
        let short = shortened(path, to: 24)
        #expect(short == "Nort…hive/…/Clips … week")
        // Nothing that fits: what is left still shows both ends.
        #expect(shortened(path, to: 3) == "Nort…hive/…/C…k")
    }

    @Test func aNameAloneIsCutInTheMiddle() {
        #expect(SaveFolderName.cut("Clips") { $0.count <= 5 } == "Clips")
        #expect(SaveFolderName.cut("Onboarding") { $0.count <= 7 } == "Onb…ing")
        #expect(SaveFolderName.cut("Ab") { _ in false } == "Ab")
    }

    /// The slip is as wide as the toolbar at most, and its button stays whole.
    @MainActor @Test func onlyTheFolderGivesWayInASentence() {
        let deep = URL(filePath: "/Volumes/Archive/2026/Clients/Northwind/Onboarding recordings for the spring release")
        let message = StatusMessage.saveFailed(deep, diskFull: false)
        let shown = StatusSlipView.sentence(of: message)
        #expect(shown.text.hasPrefix("Could not finish saving the recording. It is in Archive/…/Onb"))
        #expect(shown.text.hasSuffix("release."))
        #expect(shown.tooltip == "Archive/2026/Clients/Northwind/Onboarding recordings for the spring release")
        #expect(message.sentence.contains("Archive/2026/Clients/Northwind/"))
        let slip = NSHostingView(
            rootView: StatusSlipView(model: RecorderToolbarModel(), message: message, onButton: {}))
        #expect(slip.fittingSize.width <= ToolbarPlacement.barSize.width)

        let short = StatusSlipView.sentence(of: .saveFailed(CaptureEngine.moviesFolder, diskFull: false))
        #expect(short.text == "Could not finish saving the recording. It is in ~/Movies/ClipCut.")
        #expect(short.tooltip == nil)
    }
}

import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// What the toolbar says about where a recording goes, and when writing it has failed. Runs on the macOS CI jobs, as
/// LaunchTests does: the toolbar goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct RecordingEndTests {
    /// Films nothing, and ends as the test says.
    final class Engine: RecordingEngine {
        var stopsAs: CaptureEnding?
        func prepare() {}
        /// Set while a start is not to end before the recording is thrown away.
        var isStarting: CheckedContinuation<Bool, Never>?
        var holdsStart = false
        func start(_ target: RecordingTarget) async -> Bool {
            holdsStart ? await withCheckedContinuation { isStarting = $0 } : true
        }
        /// Set while a stop is not to end before the test lets it.
        var isStopping: CheckedContinuation<Void, Never>?
        var holdsStop = false
        func stop() async -> CaptureEnding? {
            if holdsStop { await withCheckedContinuation { isStopping = $0 } }
            return stopsAs
        }
        /// Where a discard finds the recording's folder, and leaves the recording.
        var foundLate: URL?
        func discard() async -> URL? {
            isStarting?.resume(returning: false)
            isStarting = nil
            guard let foundLate else { return nil }
            folder = foundLate
            return foundLate.appending(path: "Demo.clipcut")
        }
        var onEnded: (@MainActor (CaptureEnding) -> Void)?
        var package: URL? = URL(filePath: "/Movies/ClipCut/Demo.clipcut")
        var folder = FileManager.default.temporaryDirectory
        var skippedFolder: URL?
        var free: Int64?
        var written: Int64 = 0
        func diskSpace() async -> (free: Int64, written: Int64)? { free.map { ($0, written) } }
    }

    @MainActor final class Opened {
        var editors: [[Bool]] = []
        /// What VoiceOver was given to read.
        var said: [String] = []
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
        toolbar.postAnnouncement = { [opened] text, _ in opened.said.append(text) }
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

    @Test func theStripSaysForAWhileThatTheChosenFolderIsNotAvailable() async throws {
        engine.skippedFolder = URL(filePath: "/Volumes/Archive/2026/Clips", directoryHint: .isDirectory)
        engine.folder = CaptureEngine.moviesFolder
        toolbar.folderNoticeLasts = .milliseconds(300)
        try await record()
        #expect(toolbar.model.folderNotice?.text == "Clips is not available. Saving to ~/Movies/ClipCut.")
        #expect(toolbar.model.folderNotice?.skipped == nil)
        try await wait { toolbar.model.folderNotice == nil }
        #expect(toolbar.model.phase == .recording)

        // And not again for one that goes to its folder.
        engine.skippedFolder = nil
        engine.stopsAs = .unsaved(.writeFailed)
        toolbar.toggleRecording()
        try await wait { toolbar.model.phase == .idle }
        toolbar.toggleRecording()
        try await wait { toolbar.model.phase == .recording }
        #expect(toolbar.model.folderNotice == nil)
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    @Test func aLongFolderNameIsCutInTheMiddle() async throws {
        let name = "Northwind onboarding recordings for the spring release"
        engine.skippedFolder = URL(filePath: "/Volumes/Archive/" + name, directoryHint: .isDirectory)
        engine.folder = CaptureEngine.moviesFolder
        try await record()
        let notice = try #require(toolbar.model.folderNotice)
        #expect(notice.text.hasPrefix("North"))
        #expect(notice.text.contains("…"))
        #expect(notice.text.contains("ease is not available."))
        // The tooltip and VoiceOver have the whole name.
        let whole = "\(name) is not available. Saving to ~/Movies/ClipCut."
        #expect(notice.skipped == name)
        try await wait { opened.said.contains(whole) }
        #expect(!opened.said.contains(notice.text))
        #expect(RecordingStripView.spoken(.seconds(5), toolbar.model).contains(whole))
        engine.onEnded?(.nothingFilmed)
        #expect(toolbar.model.folderNotice == nil)
        toolbar.hide()
    }

    /// The low disk line after the notice needs less room, and the strip gives it back.
    @Test func theStripGetsNarrowerWhenTheNoticeGivesWayToTheLowDiskLine() async throws {
        engine.skippedFolder = URL(
            filePath: "/Volumes/Archive/Northwind onboarding recordings", directoryHint: .isDirectory)
        engine.folder = CaptureEngine.moviesFolder
        engine.free = 1_800_000_000
        toolbar.folderNoticeLasts = .milliseconds(500)
        try await record()
        try await wait { toolbar.model.diskWarning != nil }
        let wide = toolbar.barFrame.width
        try await wait { toolbar.model.folderNotice == nil }
        try await wait { toolbar.barFrame.width < wide - 20 }
        #expect(opened.said.last == "1.8 GB free.")
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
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

    @Test func oneThatCannotBeDeletedWhileStartingIsNotCalledMoved() async throws {
        engine.holdsStart = true
        engine.foundLate = URL(filePath: "/Movies/Clips", directoryHint: .isDirectory)
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        try await wait { engine.isStarting != nil }
        toolbar.escapeCountdown()
        try await wait { toolbar.model.phase == .idle }
        let left = try #require(engine.foundLate?.appending(path: "Demo.clipcut"))
        #expect(toolbar.model.status.shown == .discardFailed(left, moved: false))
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

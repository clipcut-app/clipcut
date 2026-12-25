import AppKit
import ClipCutCore
import ClipCutDesign
import ClipCutExport
import Foundation
import Testing

@testable import ClipCutApp

extension ExportProgress {
    /// The file is complete and moves into place.
    static let moving = ExportProgress(framesDone: 1_000, frameCount: 1_000, isMovingIntoPlace: true)
}

/// Save MP4 without the encoder: a stand-in export that the test moves along by hand.
@MainActor @Suite struct MP4SaverTests {
    let folder = URL(fileURLWithPath: "/Users/someone/Movies/ClipCut")
    let project = Project(
        createdAt: Date(timeIntervalSince1970: 1_797_689_520),  // 2026-12-19 14:12 UTC
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
        duration: .milliseconds(31_000))
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Stands in for the export: records what it was asked, reports progress when told,
    /// and ends when the test says how.
    @MainActor final class FakeExport {
        var asked: [(folder: URL, name: String)] = []
        var projects: [Project] = []
        var progress: (@Sendable (ExportProgress) -> Void)?
        private var ending: CheckedContinuation<Result<MP4Saver.Saved, ExportError>, Never>?
        var free: Int64? = 1_000_000_000
        /// A folder whose disk has stopped answering.
        var silent: URL?
        /// What is free once the leftovers are cleared, if they take up space.
        var freeOnceCleared: Int64?
        var cleared: [URL] = []
        var estimate = 9_000_000
        /// Holds the estimate until `finishEstimate()`, as reading a long movie would.
        var holdsEstimate = false
        private var estimating: CheckedContinuation<Void, Never>?

        func make() -> MP4Saver.Exporting {
            MP4Saver.Exporting(
                estimate: { [self] _ in
                    if holdsEstimate { await withCheckedContinuation { estimating = $0 } }
                    return estimate
                },
                freeSpace: { [self] folder async throws(ExportError) -> Int64? in
                    if folder == silent { throw .destinationUnavailable("no answer") }
                    return free
                },
                clearLeftovers: { [self] in
                    cleared.append($0)
                    free = freeOnceCleared ?? free
                },
                export: { [self] (project, folder, name, progress) async throws(ExportError) -> MP4Saver.Saved in
                    asked.append((folder, name))
                    projects.append(project)
                    self.progress = progress
                    let result = await withCheckedContinuation { ending = $0 }
                    return try result.get()
                })
        }

        var isRunning: Bool { ending != nil }

        func finishEstimate() {
            estimating?.resume()
            estimating = nil
        }

        func end(_ result: Result<MP4Saver.Saved, ExportError>) {
            ending?.resume(returning: result)
            ending = nil
        }
    }

    func saved(_ name: String = "recording-2026-12-19-14-12.mp4") -> MP4Saver.Saved {
        MP4Saver.Saved(
            url: folder.appendingPathComponent(name), width: 1920, height: 1080, duration: .milliseconds(31_000),
            bytes: 9_800_000)
    }

    /// Lets the saver's task and its hops to the main actor run.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func fileName(_ recordingName: String) -> String {
        MP4Saver.fileName(recordingName: recordingName, recordedAt: project.createdAt, calendar: Self.utc)
    }

    @Test func namesTheFileAfterTheRecordingInLowerCaseWithHyphens() {
        #expect(fileName("Signup bug") == "signup-bug")
        #expect(fileName("Recording 2026-12-19 14.12") == "recording-2026-12-19-14-12")
        #expect(fileName("ClipCut 2026-12-19 at 17.21.04") == "clipcut-2026-12-19-at-17-21-04")
        #expect(fileName("  --Bug #12!! ") == "bug-12")
        #expect(fileName("Café crème") == "café-crème")
        // The same letters typed with separate accents save under the same name.
        #expect(fileName("Cafe\u{301} cre\u{300}me") == "café-crème")
        #expect(fileName("日本語 デモ") == "日本語-デモ")
    }

    @Test func aNameCanNeverLeaveTheFolderOrHideTheFile() {
        #expect(fileName("../.hidden/evil") == "hidden-evil")
        #expect(fileName(".mp4") == "mp4")
        #expect(fileName("a\\b:c") == "a-b-c")
        // Control and format characters, including ones that reverse text or hide in a letter.
        #expect(fileName("a\u{0}b\nc\u{202E}d\u{200D}e\u{FEFF}f") == "a-b-c-d-e-f")
        // An accent with no letter before it is dropped.
        #expect(fileName("\u{301}x") == "x")
    }

    @Test func aLongNameIsCutShort() {
        let name = fileName(String(repeating: "word ", count: 60))
        #expect(name.utf8.count <= MP4Saver.maxNameBytes)
        #expect(name.hasPrefix("word-word"))
        #expect(!name.hasSuffix("-"))
        let wide = fileName(String(repeating: "語", count: 60))
        #expect(wide.utf8.count <= MP4Saver.maxNameBytes)
        #expect(wide == String(repeating: "語", count: 33))
    }

    @Test func aNameWithNoLettersOrDigitsSavesUnderWhenItWasRecorded() {
        #expect(fileName("!!! ...") == "recording-2026-12-19-14-12")
        #expect(fileName("") == "recording-2026-12-19-14-12")
        let morning = Date(timeIntervalSince1970: 1_797_656_640)  // 2026-12-19 05:04 UTC
        #expect(MP4Saver.fileName(recordedAt: morning, calendar: Self.utc) == "recording-2026-12-19-05-04")
    }

    @Test func savesUnderTheNameTheRecordingHasNow() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.map(\.name) == ["signup-bug"])
        #expect(saver.status?.text == "Saving signup-bug.mp4 to ~/Movies/ClipCut")
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
    }

    @Test func sizesReadLikeFinders() {
        #expect(MP4Saver.size(820_000) == "820 KB")
        #expect(MP4Saver.size(9_800_000) == "9.8 MB")
        #expect(MP4Saver.size(14_200_000) == "14 MB")
        #expect(MP4Saver.size(999_400_000) == "999 MB")
        #expect(MP4Saver.size(1_240_000_000) == "1.2 GB")
        #expect(MP4Saver.size(0) == "0 KB")
        // Rounded first, then named, so a size never reads 1000 of anything.
        #expect(MP4Saver.size(999_700) == "1 MB")
        #expect(MP4Saver.size(9_960_000) == "10 MB")
        #expect(MP4Saver.size(9_000_000) == "9 MB")
    }

    @Test func needsTheEstimateAndATenthMoreFree() {
        #expect(MP4Saver.needed(estimate: 10_000_000) == 11_000_000)
        #expect(MP4Saver.hasRoom(estimate: 10_000_000, free: 11_000_000))
        #expect(!MP4Saver.hasRoom(estimate: 10_000_000, free: 10_999_999))
        #expect(MP4Saver.hasRoom(estimate: 10_000_000, free: nil))
    }

    @Test func savesUnderTheRecordingsNameAndSaysWhatItSaved() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        #expect(saver.state == .saving(file: "recording-2026-12-19-14-12.mp4", fraction: 0))
        #expect(saver.status == .saving(file: "recording-2026-12-19-14-12.mp4", folder: "~/Movies/ClipCut"))
        await settle()
        #expect(fake.asked.map(\.name) == ["recording-2026-12-19-14-12"])
        #expect(fake.asked.map(\.folder) == [folder])

        fake.end(.success(saved()))
        await settle()
        #expect(saver.state == .idle)
        #expect(saver.lastSaved == saved())
        #expect(saver.status == .saved(length: "0:31", width: 1920, height: 1080, size: "9.8 MB"))
        #expect(saver.status?.text == "Saved. 0:31, 1920 × 1080, 9.8 MB.")
    }

    @Test func theRulerFollowsTheFramesWrittenThenTheFileIsMovedIntoPlace() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        let progress = try #require(fake.progress)
        progress(ExportProgress(framesDone: 420, frameCount: 1_000))
        await settle()
        #expect(saver.state == .saving(file: "recording-2026-12-19-14-12.mp4", fraction: 0.42))
        // Every frame written, but the file is not complete yet, so Stop still ends the save.
        progress(ExportProgress(framesDone: 1_000, frameCount: 1_000))
        await settle()
        #expect(saver.state == .saving(file: "recording-2026-12-19-14-12.mp4", fraction: 1))
        #expect(saver.canStop)
        // The file is being moved into place, which can't be stopped.
        progress(.moving)
        await settle()
        #expect(saver.state == .finishing(file: "recording-2026-12-19-14-12.mp4"))
        #expect(!saver.canStop)
        saver.stop()
        await settle()
        #expect(fake.isRunning)
        fake.end(.success(saved()))
        await settle()
        // A report that arrives after the save ended changes nothing.
        progress(ExportProgress(framesDone: 10, frameCount: 1_000))
        await settle()
        #expect(saver.state == .idle)
    }

    @Test func stopEndsTheSaveAndSaysNothingWasSaved() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.canStop)
        saver.stop()
        // Exporter.export throws .cancelled once its task is cancelled.
        fake.end(.failure(.cancelled))
        await settle()
        #expect(saver.state == .idle)
        #expect(saver.lastSaved == nil)
        #expect(saver.status?.text == "Stopped. No file was saved.")
    }

    @Test func stopWhileTheMovieIsReadForTheEstimateSaysStopped() async throws {
        let fake = FakeExport()
        fake.holdsEstimate = true
        fake.free = 0
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        saver.stop()
        fake.finishEstimate()
        await settle()
        #expect(fake.asked.isEmpty)
        #expect(saver.state == .idle)
        #expect(saver.status?.text == "Stopped. No file was saved.")
    }

    @Test func closingWhileSavingAsksFirst() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        #expect(!saver.askToClose())
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        #expect(saver.isAskingToClose)
        // Keep saving: the save goes on and nothing closes.
        saver.keepSaving()
        #expect(!saver.isAskingToClose)
        #expect(saver.isSaving)
        fake.end(.success(saved()))
        await settle()
        #expect(closed == 0)
    }

    @Test func stopAndCloseClosesOnceTheSaveHasEnded() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        saver.confirmClose()
        #expect(closed == 0)
        fake.end(.failure(.cancelled))
        await settle()
        #expect(closed == 1)
        #expect(saver.status?.text == "Stopped. No file was saved.")
        // The next save that ends does not close again.
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        fake.end(.success(saved()))
        await settle()
        #expect(closed == 1)
    }

    @Test func stopAndCloseWhileTheFileMovesIntoPlaceClosesOnceItIsSaved() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        let progress = try #require(fake.progress)
        #expect(saver.askToClose())
        #expect(saver.closeQuestion == .stopSaving)
        // The question that is up keeps its words.
        progress(.moving)
        await settle()
        #expect(saver.askToClose())
        #expect(saver.closeQuestion == .stopSaving)
        saver.confirmClose()
        #expect(fake.isRunning)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 1)
        #expect(saver.lastSaved == saved("signup-bug.mp4"))
    }

    @Test func aSaveThatEndsWhileTheQuestionIsUpCloses() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 1)
        #expect(!saver.isAskingToClose)
        #expect(saver.lastSaved == saved("signup-bug.mp4"))
    }

    @Test func aSaveThatFailsWhileTheQuestionIsUpSaysWhy() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose(quitting: true))
        fake.end(.failure(.diskFull))
        await settle()
        #expect(closed == 0)
        #expect(!saver.isAskingToClose)
        #expect(saver.status == .diskFull(needed: "9.9 MB"))
        // Nothing is being saved, so closing asks nothing.
        #expect(!saver.askToClose())
    }

    @Test func aSaveToAnotherFolderWhileTheQuestionIsUpSaysWhere() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: chosen(found: false).destination)
        await settle()
        #expect(saver.askToClose())
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 0)
        #expect(!saver.isAskingToClose)
        #expect(saver.status?.text == "Archive/Clips is not available. Saved to ~/Movies/ClipCut instead.")
    }

    @Test func aSaveThatWasStoppedClosesWhileTheQuestionIsUp() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        saver.stop()
        #expect(saver.askToClose())
        fake.end(.failure(.cancelled))
        await settle()
        #expect(closed == 1)
    }

    @Test func stopAndCloseClosesAfterItsLimitIfTheSaveDoesNotEnd() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.closeLimit = .milliseconds(20)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        saver.confirmClose()
        // The export never answers, as on a disk that has stopped.
        for _ in 0..<200 where closed == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(closed == 1)
        fake.end(.failure(.cancelled))
        await settle()
        #expect(closed == 1)
    }

    /// A save whose file has started to move into place.
    func moving(
        _ fake: FakeExport, within limit: Duration, to destination: MP4Saver.Destination? = nil
    ) async throws -> MP4Saver {
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        #expect(saver.moveLimit == .seconds(5))
        saver.moveLimit = limit
        saver.save(project, named: "Signup bug", to: destination ?? .folder(folder, "~/Movies/ClipCut"))
        await settle()
        let progress = try #require(fake.progress)
        progress(.moving)
        await settle()
        #expect(!saver.canStop)
        return saver
    }

    func waitUntil(_ isTrue: () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isTrue())
    }

    @Test func aFileThatMovesInTimeIsNotWaitedForInWords() async throws {
        let fake = FakeExport()
        var saver = try await moving(fake, within: .seconds(600))
        #expect(saver.status?.text == "Saving signup-bug.mp4 to ~/Movies/ClipCut")
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()

        // Nor after the save has ended, once the limit passes.
        saver = try await moving(fake, within: .milliseconds(20))
        fake.end(.success(saved("signup-bug.mp4")))
        try await Task.sleep(for: .milliseconds(60))
        #expect(saver.status?.text == "Saved. 0:31, 1920 × 1080, 9.8 MB.")
    }

    @Test func stopStillEndsASaveWhoseFramesAreAllWritten() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        let progress = try #require(fake.progress)
        progress(ExportProgress(framesDone: 1_000, frameCount: 1_000))
        await settle()
        saver.stop()
        fake.end(.failure(.cancelled))
        await settle()
        #expect(saver.status?.text == "Stopped. No file was saved.")
    }

    @Test(
        arguments: [
            (nil, "Saved. 0:31, 1920 × 1080, 9.8 MB."),
            (.writeFailed("gone"), "Could not write to Archive/Clips. Nothing was saved."),
            (.diskFull, "Save stopped: the disk is full. Free about 9.9 MB and try again."),
        ] as [(ExportError?, String)])
    func aFileThatTakesLongToMoveSaysWhatItWaitsFor(error: ExportError?, message: String) async throws {
        let fake = FakeExport()
        let saver = try await moving(fake, within: .milliseconds(20), to: chosen(found: true).destination)
        try await waitUntil { saver.status == .waiting(folder: "Archive/Clips") }
        #expect(
            saver.status?.text
                == "Waiting for Archive/Clips to store the MP4. This can't be stopped, but you can close the window.")
        #expect(saver.status?.showsInFinder == false)
        #expect(saver.isSaving)
        fake.end(error.map { .failure($0) } ?? .success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.status?.text == message)
        #expect(saver.state == .idle)
    }

    @Test func closeWaitsForTheMoveAndKeepWaitingStaysOpen() async throws {
        let fake = FakeExport()
        let saver = try await moving(fake, within: .seconds(600))
        var closed = 0
        saver.onClose = { closed += 1 }
        #expect(saver.askToClose())
        #expect(saver.closeQuestion?.text == "Close before the MP4 is saved?")
        #expect(saver.closeQuestion?.keep == "Keep waiting")
        #expect(saver.closeQuestion?.close == "Close")
        saver.keepSaving()
        #expect(!saver.isAskingToClose)

        // Quitting can lose the file, so it has words of its own, also over the other question.
        #expect(saver.askToClose())
        #expect(saver.askToClose(quitting: true))
        #expect(saver.closeQuestion?.text == "Quit before the MP4 is saved?")
        #expect(saver.closeQuestion?.keep == "Keep waiting")
        #expect(saver.closeQuestion?.close == "Quit")
        #expect(saver.askToClose())
        #expect(saver.closeQuestion == .closeBeforeSaved)
        saver.confirmClose()
        await settle()
        #expect(closed == 0)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 1)
        #expect(saver.lastSaved == saved("signup-bug.mp4"))
    }

    @Test func closeClosesAtOnceWhenTheMoveIsKnownToBeSlow() async throws {
        let fake = FakeExport()
        let saver = try await moving(fake, within: .milliseconds(20))
        saver.closeLimit = .seconds(600)
        var closed = 0
        saver.onClose = { closed += 1 }
        try await waitUntil { saver.status == .waiting(folder: "~/Movies/ClipCut") }
        #expect(saver.askToClose())
        #expect(closed == 0)
        saver.confirmClose()
        try await waitUntil { closed == 1 }
        // The move goes on without the window.
        #expect(fake.isRunning)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.lastSaved == saved("signup-bug.mp4"))
        #expect(closed == 1)
    }

    /// Close is waiting for the move when quitting asks. Keep waiting then keeps the window too.
    @Test func aNewQuestionTakesBackTheAnswerToTheOneBefore() async throws {
        let fake = FakeExport()
        let saver = try await moving(fake, within: .milliseconds(300))
        var closed = 0
        saver.onClose = { closed += 1 }
        #expect(saver.askToClose())
        saver.confirmClose()
        #expect(saver.askToClose(quitting: true))
        try await waitUntil { saver.status == .waiting(folder: "~/Movies/ClipCut") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(closed == 0)
        #expect(saver.closeQuestion == .quitBeforeSaved)
        saver.keepSaving()
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 0)
    }

    /// Stop and close has a wait of its own, which a slow move doesn't cut short.
    @Test func stopAndCloseKeepsItsOwnLimitWhenTheFileStartsToMove() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.moveLimit = .milliseconds(20)
        saver.closeLimit = .seconds(600)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        let progress = try #require(fake.progress)
        progress(.moving)
        await settle()
        saver.confirmClose()
        try await waitUntil { saver.status == .waiting(folder: "~/Movies/ClipCut") }
        #expect(closed == 0)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(closed == 1)
    }

    /// A second Return or Esc can come just after the answer.
    @Test func keepSavingAfterStopAndCloseIsTooLate() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var closed = 0
        saver.onClose = { closed += 1 }
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(saver.askToClose())
        saver.confirmClose()
        saver.keepSaving()
        fake.end(.failure(.cancelled))
        await settle()
        #expect(closed == 1)
    }

    @Test func aSecondSaveWhileOneRunsIsIgnored() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.count == 1)
        fake.end(.success(saved()))
        await settle()
    }

    @Test func doesNotStartWithoutRoomForTheFile() async throws {
        let fake = FakeExport()
        fake.estimate = 12_700_000
        fake.free = 6_000_000
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.isEmpty)
        #expect(saver.state == .idle)
        #expect(saver.status?.text == "Not enough space to save. Needs about 14 MB, 6 MB free.")
    }

    @Test func whatACrashLeftDoesNotKeepTheNextSaveOut() async {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        // With room to spare, the save does not wait for it.
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.count == 1)
        #expect(fake.cleared.isEmpty)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()

        fake.free = 6_000_000
        fake.freeOnceCleared = 2_000_000_000
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.cleared == [folder])
        #expect(fake.asked.count == 2)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
    }

    @Test func aZeroFromMacOSAloneDoesNotStopASave() async throws {
        let fake = FakeExport()
        fake.free = FreeSpace.bytes(importantUsage: 0, plain: 1_000_000_000)
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Signup bug", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.count == 1)
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()

        // The real exporter reads the disk, which has room here, the same way.
        let temporary = FileManager.default.temporaryDirectory
        let free = try #require(try await MP4Saver.Exporting.exporter(package: { temporary }).freeSpace(temporary))
        #expect(free > 0)
    }

    @Test(arguments: [
        (ExportError.diskFull, "Save stopped: the disk is full. Free about 9.9 MB and try again."),
        (.encodeFailed("x"), "Save stopped: the video could not be encoded. Try again."),
        (.renderFailed("x"), "Save stopped: the video could not be encoded. Try again."),
        (.destinationUnavailable("x"), "Could not write to ~/Movies/ClipCut. Nothing was saved."),
        (.destinationChanged, "Could not write to ~/Movies/ClipCut. Nothing was saved."),
        (.writeFailed("x"), "Could not write to ~/Movies/ClipCut. Nothing was saved."),
        (.namesTaken, "Could not write to ~/Movies/ClipCut. Nothing was saved."),
        (.unreadableRecording("x"), "Save stopped: the recording in this project can't be read."),
        (.stalled, "Save stopped: no progress for a minute. Quit and reopen ClipCut, then try again."),
    ])
    func aFailedSaveSaysWhy(error: ExportError, message: String) async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        fake.end(.failure(error))
        await settle()
        #expect(saver.state == .idle)
        #expect(saver.lastSaved == nil)
        #expect(saver.status?.text == message)
    }

    @Test func onlyAFolderItCouldNotWriteOffersShowInFinder() {
        #expect(EditorStatus.cantWrite(folder: "~/Movies/ClipCut").showsInFinder)
        #expect(!EditorStatus.encoderFailed.showsInFinder)
        #expect(!EditorStatus.stopped.showsInFinder)
    }

    @Test func aSaveAfterAFailedOneStartsAfresh() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        fake.end(.failure(.encodeFailed("x")))
        await settle()
        saver.save(project, named: "Recording 2026-12-19 14.12", to: folder, folderName: "~/Movies/ClipCut")
        await settle()
        #expect(fake.asked.count == 2)
        #expect(saver.status == .saving(file: "recording-2026-12-19-14-12.mp4", folder: "~/Movies/ClipCut"))
        fake.end(.success(saved()))
        await settle()
        #expect(saver.status?.text == "Saved. 0:31, 1920 × 1080, 9.8 MB.")
    }

    /// ~/Movies/ClipCut, and a folder on another disk that may or may not be there.
    func chosen(found: Bool) -> (folder: URL, destination: MP4Saver.Destination) {
        let clips = URL(fileURLWithPath: "/Volumes/Archive/Clips")
        let standard = URL(fileURLWithPath: CaptureEngine.home + "/Movies/ClipCut")
        return (
            clips,
            MP4Saver.Destination(
                name: SaveFolderName(clips), standard: standard,
                find: { found ? .init(url: clips, skipped: nil) : .init(url: standard, skipped: clips) })
        )
    }

    @Test func savesToTheChosenFolder() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (folder, destination) = chosen(found: true)
        saver.save(project, named: "Signup bug", to: destination)
        #expect(saver.status?.text == "Saving signup-bug.mp4 to Archive/Clips")
        await settle()
        #expect(fake.asked.map(\.folder) == [folder])
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.status?.text == "Saved. 0:31, 1920 × 1080, 9.8 MB.")
    }

    @Test func aRenamedFolderIsNamedAsItIsNow() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        var (_, destination) = chosen(found: true)
        let renamed = URL(fileURLWithPath: "/Volumes/Archive/Films")
        destination.find = { .init(url: renamed, skipped: nil) }
        saver.save(project, named: "Signup bug", to: destination)
        #expect(saver.status?.text == "Saving signup-bug.mp4 to Archive/Clips")
        await settle()
        #expect(saver.status?.text == "Saving signup-bug.mp4 to Archive/Films")
        fake.end(.failure(.writeFailed("gone")))
        await settle()
        #expect(saver.status?.text == "Could not write to Archive/Films. Nothing was saved.")
    }

    @Test func aFolderThatIsNotThereIsSkippedAndNamed() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (_, destination) = chosen(found: false)
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        #expect(fake.asked.map(\.folder) == [destination.standard])
        #expect(saver.status?.text == "Saving signup-bug.mp4 to ~/Movies/ClipCut")
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.status?.text == "Archive/Clips is not available. Saved to ~/Movies/ClipCut instead.")
        #expect(saver.lastSaved != nil)
        #expect(saver.state == .idle)
    }

    @Test func aFolderThatTakesNoFilesIsSkippedToo() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (folder, destination) = chosen(found: true)
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        fake.end(.failure(.destinationUnavailable("read only")))
        await settle()
        #expect(fake.asked.map(\.folder) == [folder, destination.standard])
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.status?.text == "Archive/Clips is not available. Saved to ~/Movies/ClipCut instead.")

        // Neither takes it.
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        fake.end(.failure(.destinationUnavailable("read only")))
        await settle()
        fake.end(.failure(.destinationUnavailable("read only")))
        await settle()
        #expect(
            saver.status?.text
                == "Archive/Clips is not available. Could not write to ~/Movies/ClipCut. Nothing was saved.")
        #expect(saver.status?.showsInFinder == true)
        #expect(saver.folder == destination.standard)
        #expect(saver.state == .idle)
    }

    /// The folder in the setting may be on a disk with room, so the line says which one is full.
    @Test func aFullDiskAfterASkippedFolderNamesBoth() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (_, destination) = chosen(found: false)
        fake.free = 1_200_000
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        #expect(
            saver.status?.text
                == "Archive/Clips is not available. Not enough space in ~/Movies/ClipCut: needs about 9.9 MB, 1.2 MB free."
        )
        #expect(saver.status?.showsInFinder == false)

        fake.free = 1_000_000_000
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        fake.end(.failure(.diskFull))
        await settle()
        let full = try #require(saver.status)
        #expect(
            full.text
                == "Archive/Clips is not available. Saving to ~/Movies/ClipCut stopped: the disk is full. Free about 9.9 MB and try again."
        )
        // Even the longest leaves a folder its name. Measured in the app's own font: a test
        // has no app bundle, so FittedSentence would use the wider system font here.
        let line = full.sentence { _ in "Archive/…/Work clips" }
        let style = Typography.label
        let font = try #require(
            DesignFonts.font(DesignFonts.sans, in: DesignFontsTests.fonts, size: style.size, weight: style.weight))
        let width = NSAttributedString(string: line, attributes: [.font: font as NSFont, .kern: style.tracking])
            .size().width
        #expect(width <= 760, "\(width)")

        // What has nothing to do with the folder stays as it is.
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        fake.end(.failure(.encodeFailed("x")))
        await settle()
        #expect(saver.status == .encoderFailed)
    }

    @Test func aDiskThatStopsAnsweringIsSkippedToo() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (folder, destination) = chosen(found: true)
        fake.silent = folder
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        #expect(fake.asked.map(\.folder) == [destination.standard])
        fake.end(.success(saved("signup-bug.mp4")))
        await settle()
        #expect(saver.status?.text == "Archive/Clips is not available. Saved to ~/Movies/ClipCut instead.")
    }

    /// The disk answers only once the test is over.
    @Test func theSaveDoesNotWaitForADiskThatDoesNotAnswer() async throws {
        let answer = DispatchSemaphore(value: 0)
        defer { for _ in 0..<2 { answer.signal() } }
        await #expect(throws: ExportError.destinationUnavailable("its disk does not answer")) {
            try await MP4Saver.Exporting.askDisk(limit: .milliseconds(50)) {
                answer.wait()
                return 1
            }
        }
        // Stop ends the wait at once, long before the limit.
        let asking = Task {
            await #expect(throws: ExportError.cancelled) {
                try await MP4Saver.Exporting.askDisk(limit: .seconds(600)) {
                    answer.wait()
                    return 1
                }
            }
        }
        asking.cancel()
        _ = await asking.value
        let free = try await MP4Saver.Exporting.askDisk { 7 }
        #expect(free == 7)
    }

    /// A save that fails half way says so. It isn't begun again somewhere else.
    @Test func aSaveThatFailsInTheChosenFolderEndsThere() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (folder, destination) = chosen(found: true)
        saver.save(project, named: "Signup bug", to: destination)
        await settle()
        fake.end(.failure(.writeFailed("gone")))
        await settle()
        #expect(fake.asked.map(\.folder) == [folder])
        #expect(saver.status?.text == "Could not write to Archive/Clips. Nothing was saved.")
        #expect(saver.folder == folder)
    }

    @Test func stoppingWhileTheFolderIsLookedForSavesNothing() async throws {
        let fake = FakeExport()
        let saver = MP4Saver(exporting: fake.make(), calendar: Self.utc)
        let (folder, name) = (self.folder, SaveFolderName(self.folder))
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        saver.save(
            project, named: "Signup bug",
            to: MP4Saver.Destination(
                name: name, standard: folder,
                find: {
                    for await _ in answers { break }
                    return .init(url: folder, skipped: nil)
                }))
        await settle()
        saver.stop()
        answer.yield()
        await settle()
        #expect(fake.asked.isEmpty)
        #expect(saver.status == .stopped)
        #expect(saver.state == .idle)
    }
}

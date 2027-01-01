import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct EditorModelTests {
    let disk = DiskStandIn()
    let gate = Gate()
    let package: URL
    let opened: EditorPackage.Opened

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "EditorModelTests-\(UUID().uuidString)")
        package = folder.appendingPathComponent("Recording 2026-12-19 14.12.clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_400))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        opened = try EditorPackage.open(package)
    }

    func makeModel(_ opened: EditorPackage.Opened? = nil) -> EditorModel {
        let autosave = ProjectAutosave(write: { [disk] in try disk.write($0) }, wait: { [gate] in await gate.wait() })
        return EditorModel(opened ?? self.opened, autosave: autosave, folderName: "~/Movies/ClipCut")
    }

    func range(_ start: Int64, _ end: Int64) -> TimeRange {
        TimeRange(start: .milliseconds(start), end: .milliseconds(end))
    }

    @Test func namesTheRecordingAfterItsPackage() {
        #expect(makeModel().name == "Recording 2026-12-19 14.12")
    }

    @Test func aRenamedRecordingIsCalledThat() async throws {
        let model = makeModel()
        #expect(await model.rename(to: " Signup/bug ").value == .renamed(name: "Signup-bug", savedFile: .none))
        #expect(model.name == "Signup-bug")
        #expect(FileManager.default.fileExists(atPath: sibling("Signup-bug.clipcut").path))
        #expect(!model.canUndo)
        #expect(await model.rename(to: "Signup-bug").value == .unchanged)
        // Emptied, it goes back to when it was recorded.
        let dated = RecordingName.dated(model.project.createdAt)
        #expect(await model.rename(to: "  ").value == .renamed(name: dated, savedFile: .none))
    }

    @Test func renamesHappenInTurnAndClosingWaitsForThem() async throws {
        let model = makeModel()
        let first = model.rename(to: "one")
        let second = model.rename(to: "two")
        await gate.open()
        await model.close()
        #expect(model.name == "two")
        #expect(await first.value == .renamed(name: "one", savedFile: .none))
        #expect(await second.value == .renamed(name: "two", savedFile: .none))
    }

    @Test func aRecordingThatCannotBeRenamedKeepsItsName() async throws {
        let model = makeModel()
        try FileManager.default.removeItem(at: package)
        #expect(await model.rename(to: "after").value == .failed)
        #expect(model.name == "Recording 2026-12-19 14.12")
    }

    #if canImport(Darwin)
        @Test func aRenameMadeInFinderIsFollowed() async throws {
            let model = makeModel()
            try FileManager.default.moveItem(at: package, to: sibling("By hand: one.clipcut"))
            await model.checkName()
            #expect(model.name == "By hand: one")
            // Nothing was typed, so what can't be typed stays.
            #expect(await model.rename(to: "By hand- one").value == .unchanged)
        }
    #endif

    func sibling(_ name: String) -> URL { package.deletingLastPathComponent().appendingPathComponent(name) }

    @Test func headerShowsTheRecordedLengthThenTheFinishedOne() throws {
        let model = makeModel()
        #expect(model.lengthReadout == "0:42")
        try model.apply(.cut(range(10_000, 21_000)))
        #expect(model.lengthReadout == "0:42 → 0:31")
        try model.apply(.trim(range(0, 41_000)))
        #expect(model.lengthReadout == "0:42 → 0:30")
    }

    @Test func voiceOverReadsTheLengthsInWords() throws {
        let model = makeModel()
        #expect(model.lengthAccessibilityLabel == "42 seconds")
        try model.apply(.cut(range(10_000, 21_000)))
        #expect(model.lengthAccessibilityLabel == "42 seconds, 31 seconds after edits")
        #expect(EditorModel.spokenLength(.milliseconds(1_000)) == "1 second")
        #expect(EditorModel.spokenLength(.milliseconds(65_000)) == "1 minute 5 seconds")
        #expect(EditorModel.spokenLength(.milliseconds(120_000)) == "2 minutes")
    }

    @Test func lengthsRoundToTheNearestSecond() {
        #expect(EditorModel.length(.zero) == "0:00")
        #expect(EditorModel.length(.milliseconds(9_499)) == "0:09")
        #expect(EditorModel.length(.milliseconds(9_500)) == "0:10")
        #expect(EditorModel.length(.milliseconds(725_000)) == "12:05")
        #expect(EditorModel.length(.milliseconds(5_400_000)) == "90:00")
    }

    @Test func editsAreSavedAfterThePause() async throws {
        let model = makeModel()
        try model.apply(.setPadding(0))
        #expect(disk.written.isEmpty)
        await gate.open()
        await model.settle()
        #expect(disk.written == [model.project])
    }

    @Test func anEditThatWouldBreakTheProjectChangesNothing() async throws {
        let model = makeModel()
        let before = model.project
        #expect(throws: EditError.self) { try model.apply(.setPadding(-1)) }
        await gate.open()
        await model.settle()
        #expect(model.project == before)
        #expect(disk.written.isEmpty)
    }

    @Test func aFailedSaveShowsInTheStatusLineUntilASaveWorks() async throws {
        let model = makeModel()
        await gate.open()
        disk.setFailing(true)
        try model.apply(.setPadding(0))
        await model.settle()
        #expect(model.status == .editsNotKept(folder: "~/Movies/ClipCut"))
        #expect(
            model.status?.text
                == "Could not save your edits to ~/Movies/ClipCut. They stay in this window until it closes.")

        disk.setFailing(false)
        await model.retrySaving()
        #expect(model.status == nil)
        #expect(disk.written == [model.project])
    }

    @Test func aRetryThatFailsAgainIsNewsToReadOut() async throws {
        let model = makeModel()
        await gate.open()
        disk.setFailing(true)
        #expect(model.statusNews == 0)
        try model.apply(.setPadding(0))
        await model.settle()
        #expect(model.statusNews == 1)
        #expect(!model.isNewsOfRetry)

        await model.retrySaving()
        #expect(model.isNewsOfRetry)
        #expect(model.status == .editsNotKept(folder: "~/Movies/ClipCut"))
        #expect(model.statusNews == 2)

        disk.setFailing(false)
        await model.retrySaving()
        #expect(model.status == nil)
        #expect(model.statusNews == 2)
    }

    @Test func closingSavesWhatIsNotWrittenYet() async throws {
        let model = makeModel()
        try model.apply(.setPadding(0))
        await model.close()
        #expect(disk.written == [model.project])
    }

    @Test func savesToThePackageOnDisk() async throws {
        let model = EditorModel(opened)
        try model.apply(.setPadding(0))
        await model.close()
        #expect(try ProjectFile.load(package: package) == model.project)
    }

    @Test func aRecordingWithoutItsMovieCannotBeEdited() throws {
        #expect(makeModel().canEdit)
        var missing = opened
        missing.isMediaMissing = true
        let model = makeModel(missing)
        #expect(!model.canEdit)
        // Nothing would move the playhead, so Play is off too.
        #expect(!model.canPlay)
        let before = model.project
        try model.apply(.setPadding(0))
        #expect(model.project == before)
    }

    @Test func aMovieThePreviewCannotReadStopsEditing() throws {
        let model = makeModel()
        try model.apply(.setPadding(0))
        #expect(model.canUndo)
        model.playback?.togglePlay(clock: 0)
        model.movieCouldNotBeRead()
        #expect(model.playback?.isPlaying == false)
        #expect(model.isMovieUnreadable)
        #expect(!model.canEdit && !model.canUndo && !model.canPlay)
        let before = model.project
        try model.apply(.setPadding(0.1))
        #expect(model.project == before)
    }

    @Test func aPreviewThatFailsLeavesEditingAndSaving() async throws {
        let model = makeModel()
        model.setRecordingFramesPerSecond(30)
        model.playback?.togglePlay(clock: 0)
        // Also when the movie, which was open before, can't be opened again.
        model.movieCouldNotBeRead()
        #expect(model.hasPreviewFailed && !model.isMovieUnreadable)
        #expect(model.playback?.isPlaying == false)
        #expect(model.canEdit && model.canSave && model.canPlay)
        try model.apply(.setPadding(0.1))
        #expect(model.hasPreviewFailed)
        try model.apply(.cut(range(10_000, 21_000)))
        try await waitForAnotherTry(of: model)
        model.previewFailed()
        #expect(model.hasPreviewFailed)
        model.openPreviewAgain()
        #expect(!model.hasPreviewFailed)
        #expect(model.previewFailures == 2)
    }

    private func waitForAnotherTry(of model: EditorModel) async throws {
        for _ in 0..<10_000 where model.hasPreviewFailed { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!model.hasPreviewFailed)
    }

    @Test func aFailedPreviewIsTriedAgainOnceATrimIsOver() async throws {
        let model = makeModel()
        model.setRecordingFramesPerSecond(60)
        model.previewFailed()
        for step in 1...8 {
            try model.apply(.trim(range(Int64(step) * 1_000, 42_000)), mergingWithLast: step > 1)
            #expect(model.hasPreviewFailed)
        }
        try await waitForAnotherTry(of: model)

        // Play doesn't wait, and the try that an edit asked for is then not made any more.
        model.previewFailed()
        try model.apply(.cut(range(30_000, 31_000)))
        model.openPreviewAgain()
        model.previewFailed()
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.hasPreviewFailed)
    }

    @Test func undoTakesBackTheLastEditAndSavesTheProjectBeforeIt() async throws {
        let model = makeModel()
        let original = model.project
        #expect(!model.canUndo)
        #expect(!model.canRedo)
        try model.apply(.cut(range(10_000, 21_000)))
        let cut = model.project
        #expect(model.canUndo)

        model.undo()
        #expect(model.project == original)
        #expect(model.lengthReadout == "0:42")
        #expect(!model.canUndo)
        #expect(model.canRedo)
        await gate.open()
        await model.settle()
        #expect(disk.written == [original])

        model.redo()
        #expect(model.project == cut)
        #expect(!model.canRedo)
        await model.settle()
        #expect(disk.written == [original, cut])
    }

    @Test func aWholeGestureIsOneStep() throws {
        let model = makeModel()
        let original = model.project
        try model.apply(.setPadding(0.1))
        try model.apply(.setPadding(0.2), mergingWithLast: true)
        try model.apply(.setPadding(0.25), mergingWithLast: true)
        model.undo()
        #expect(model.project == original)
        #expect(!model.canUndo)
    }

    @Test func aNewEditAfterUndoCannotBeRedone() throws {
        let model = makeModel()
        try model.apply(.setPadding(0.1))
        model.undo()
        try model.apply(.setPadding(0.2))
        #expect(!model.canRedo)
        model.redo()
        #expect(model.project.style.padding == 0.2)
    }

    @Test func undoAndRedoWithNothingToDoWriteNothing() async throws {
        let model = makeModel()
        model.undo()
        model.redo()
        await gate.open()
        await model.settle()
        #expect(disk.written.isEmpty)
    }

    @Test func theMenuUndoesTheEditorInFrontAndIsOffWithoutOne() throws {
        let focus = EditorFocus()
        #expect(!focus.canUndo)
        #expect(!focus.canRedo)
        focus.undo()

        let model = makeModel()
        let original = model.project
        try model.apply(.setPadding(0.1))
        focus.model = model
        #expect(focus.canUndo)
        #expect(!focus.canRedo)
        focus.undo()
        #expect(model.project == original)
        #expect(!focus.canUndo)
        #expect(focus.canRedo)
        focus.redo()
        #expect(model.project.style.padding == 0.1)

        focus.model = nil
        #expect(!focus.canUndo)
    }

    @Test func aRecordingWithoutItsMovieHasNothingToUndo() throws {
        var missing = opened
        missing.isMediaMissing = true
        let model = makeModel(missing)
        model.undo()
        #expect(!model.canUndo)
        #expect(!model.canRedo)
    }

    @Test func aSaveWaitsForTheRenameBeforeIt() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        let renaming = model.rename(to: "Signup bug")
        model.saveMP4()
        #expect(!model.canRename)
        #expect(await model.rename(to: "too late").value == .unchanged)
        #expect(await renaming.value == .renamed(name: "Signup bug", savedFile: .none))
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.asked.map(\.name) == ["Signup bug"])
        #expect(model.saver.state == .saving(file: "Signup bug.mp4", fraction: 0))
        fake.end(.failure(.cancelled))
    }

    @Test func theMP4SavedLastIsRenamedToo() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        let url = sibling("Recording 2026-12-19 14.12.mp4")
        try Data("video".utf8).write(to: url)
        model.saveMP4()
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        fake.end(
            .success(.init(url: url, width: 1920, height: 1080, duration: .milliseconds(42_400), bytes: 5)))
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }

        try model.apply(.setPadding(0))
        #expect(await model.rename(to: "Signup bug").value == .renamed(name: "Signup bug", savedFile: .renamed))
        #expect(model.fileChip?.name == "Signup bug.mp4")
        #expect(model.fileChip?.isBeforeLastEdit == true)
        #expect(FileManager.default.fileExists(atPath: sibling("Signup bug.mp4").path))

        // Once it has been moved it keeps its name, and the chip lets go of it.
        try FileManager.default.moveItem(at: sibling("Signup bug.mp4"), to: sibling("elsewhere.mp4"))
        #expect(await model.rename(to: "another").value == .renamed(name: "another", savedFile: .none))
        #expect(model.fileChip == nil)
        #expect(FileManager.default.fileExists(atPath: sibling("elsewhere.mp4").path))
    }

    /// A model that saved an MP4, whose disk then takes until `answer` is signalled to rename it.
    private func makeSlowModel(_ fake: MP4SaverTests.FakeExport, until answer: DispatchSemaphore) async throws
        -> EditorModel
    {
        var exporting = fake.make()
        exporting.rename = { (file, name) throws(FileRename.Failure) in
            answer.wait()
            return try file.renamed(to: name)
        }
        let model = makeSavingModel(fake, exporting)
        let url = sibling("Recording 2026-12-19 14.12.mp4")
        try Data("video".utf8).write(to: url)
        model.saveMP4()
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        fake.end(
            .success(.init(url: url, width: 1920, height: 1080, duration: .milliseconds(42_400), bytes: 5)))
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        return model
    }

    @Test func aRenameOnASlowDiskHoldsUpASaveForSoLongAndStillHappens() async throws {
        let fake = MP4SaverTests.FakeExport()
        let answer = DispatchSemaphore(value: 0)
        let model = try await makeSlowModel(fake, until: answer)
        let renaming = model.rename(to: "Signup bug")
        for _ in 0..<500 where model.name != "Signup bug" { try await Task.sleep(for: .milliseconds(10)) }

        // Stop ends the wait.
        model.renameLimit = .seconds(600)
        model.saveMP4()
        model.stopSaving()
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.saver.status == .stopped)
        #expect(fake.asked.count == 1)

        model.renameLimit = .milliseconds(10)
        model.saveMP4()
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.asked.last?.name == "Signup bug")
        fake.end(.failure(.cancelled))
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }

        answer.signal()
        #expect(await renaming.value == .renamed(name: "Signup bug", savedFile: .renamed))
        #expect(model.fileChip?.name == "Signup bug.mp4")
    }

    /// The MP4 is on a disk that has stopped answering. The recording is not.
    @Test func anMP4ThatCannotBeRenamedYetHoldsUpNeitherAnotherNameNorClosing() async throws {
        let fake = MP4SaverTests.FakeExport()
        let answer = DispatchSemaphore(value: 0)
        let model = try await makeSlowModel(fake, until: answer)
        let first = model.rename(to: "Signup bug")
        for _ in 0..<500 where model.name != "Signup bug" { try await Task.sleep(for: .milliseconds(10)) }
        let second = model.rename(to: "Login bug")
        for _ in 0..<500 where model.name != "Login bug" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.name == "Login bug")

        model.renameLimit = .milliseconds(10)
        let closing = Task { await model.close() }
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            Issue.record("closing waits for the MP4")
            answer.signal()
            answer.signal()
        }
        await closing.value
        limit.cancel()
        #expect(model.fileChip?.name == "Recording 2026-12-19 14.12.mp4")

        // The disk is back: both happen, in order.
        answer.signal()
        answer.signal()
        #expect(await first.value == .renamed(name: "Signup bug", savedFile: .renamed))
        #expect(await second.value == .renamed(name: "Login bug", savedFile: .renamed))
        #expect(model.fileChip?.name == "Login bug.mp4")
    }

    @Test func aFileIsNotTakenForGoneWhileItIsRenamed() async throws {
        let fake = MP4SaverTests.FakeExport()
        let answer = DispatchSemaphore(value: 0)
        let model = try await makeSlowModel(fake, until: answer)
        let renaming = model.rename(to: "Signup bug")
        for _ in 0..<500 where model.name != "Signup bug" { try await Task.sleep(for: .milliseconds(10)) }
        // Its old place is empty for as long as the rename isn't known to have worked.
        let (old, aside) = (sibling("Recording 2026-12-19 14.12.mp4"), sibling("aside.mp4"))
        try FileManager.default.moveItem(at: old, to: aside)
        await model.saver.checkLastSaved()
        #expect(model.fileChip != nil)
        try FileManager.default.moveItem(at: aside, to: old)
        answer.signal()
        #expect(await renaming.value == .renamed(name: "Signup bug", savedFile: .renamed))
        #expect(model.fileChip?.name == "Signup bug.mp4")
    }

    func makeSavingModel(
        _ fake: MP4SaverTests.FakeExport, _ exporting: MP4Saver.Exporting? = nil
    ) -> EditorModel {
        let autosave = ProjectAutosave(write: { [disk] in try disk.write($0) }, wait: { [gate] in await gate.wait() })
        return EditorModel(
            opened, autosave: autosave, folderName: "~/Movies/ClipCut", exporting: exporting ?? fake.make(),
            savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/ClipCut"), "~/Movies/ClipCut") })
    }

    /// The status line under the preview, as the window shows it.
    func line(_ model: EditorModel) -> EditorStatus? { TimelineModel(editor: model).status }

    /// The line over it, while edits can't be kept.
    func lineOfSave(_ model: EditorModel) -> EditorStatus? { TimelineModel(editor: model).statusOfSave }

    /// Lets a save's task and its hops to the main actor run.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func saved() -> MP4Saver.Saved {
        MP4Saver.Saved(
            url: URL(fileURLWithPath: "/Users/someone/Movies/ClipCut/recording.mp4"), width: 1920, height: 1080,
            duration: .milliseconds(31_400), bytes: 9_800_000)
    }

    @Test func editsWaitWhileAnMP4Saves() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        try model.apply(.cut(range(10_000, 21_000)))
        let cut = model.project
        model.saveMP4()
        #expect(model.saver.isSaving)
        #expect(!model.canSave)
        #expect(!model.canUndo)
        try model.apply(.setPadding(0))
        model.undo()
        #expect(model.project == cut)

        await settle()
        fake.end(.success(saved()))
        await settle()
        #expect(model.canSave)
        #expect(model.canUndo)
    }

    @Test func theSavedLineStaysUntilTheNextEdit() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        model.saveMP4()
        #expect(line(model)?.text == "Saving Recording 2026-12-19 14.12.mp4 to ~/Movies/ClipCut")
        await settle()
        fake.end(.success(saved()))
        await settle()
        #expect(line(model)?.text == "Saved. 0:31, 1920 × 1080, 9.8 MB.")
        try model.apply(.setPadding(0))
        #expect(line(model) == nil)
    }

    /// Its button is still there for the press that applied a typed value.
    @Test func theLineWithShowInFinderStaysThroughAnEdit() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        model.saveMP4()
        await settle()
        fake.end(.failure(.destinationUnavailable("gone")))
        await settle()
        try model.apply(.setPadding(0))
        #expect(line(model) == .cantWrite(folder: "~/Movies/ClipCut"))
        model.saveMP4()
        #expect(line(model) != .cantWrite(folder: "~/Movies/ClipCut"))
        await settle()
        fake.end(.failure(.cancelled))
        await settle()
    }

    /// What stops edits from being written often stops an MP4 too, so both are said.
    @Test func aSaveHasItsOwnLineWhileEditsCannotBeKept() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        let notKept = EditorStatus.editsNotKept(folder: "~/Movies/ClipCut")
        await gate.open()
        disk.setFailing(true)
        try model.apply(.setPadding(0))
        await model.settle()
        #expect(line(model) == notKept)
        #expect(lineOfSave(model) == nil)

        fake.free = 6_000_000
        fake.estimate = 13_000_000
        model.saveMP4()
        #expect(lineOfSave(model) == .saving(file: "Recording 2026-12-19 14.12.mp4", folder: "~/Movies/ClipCut"))
        await settle()
        #expect(lineOfSave(model) == .noSpace(needed: "14 MB", free: "6 MB"))
        #expect(line(model) == notKept)

        fake.free = nil
        model.saveMP4()
        await settle()
        fake.end(.failure(.writeFailed("no")))
        await settle()
        #expect(lineOfSave(model) == .cantWrite(folder: "~/Movies/ClipCut"))

        model.saveMP4()
        await settle()
        fake.end(.success(saved()))
        await settle()
        let done = EditorStatus.saved(length: "0:31", width: 1920, height: 1080, size: "9.8 MB")
        #expect(lineOfSave(model) == done)
        #expect(line(model) == notKept)

        // Once a write works, what the save said is the one line left.
        disk.setFailing(false)
        await model.retrySaving()
        #expect(line(model) == done)
        #expect(lineOfSave(model) == nil)
    }

    @Test func anEditThatCannotBeKeptTakesTheLastSavesLineAway() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        await gate.open()
        model.saveMP4()
        await settle()
        fake.end(.success(saved()))
        await settle()
        disk.setFailing(true)
        try model.apply(.setPadding(0))
        await model.settle()
        #expect(line(model) == .editsNotKept(folder: "~/Movies/ClipCut"))
        #expect(lineOfSave(model) == nil)
    }

    @Test func savingStopsPlayback() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        let playback = try #require(model.playback)
        playback.togglePlay(clock: 0)
        model.saveMP4()
        #expect(!playback.isPlaying)
        #expect(!model.canPlay)
        await settle()
        model.stopSaving()
        fake.end(.failure(.cancelled))
        await settle()
        #expect(line(model)?.text == "Stopped. No file was saved.")
    }

    @Test func theMenuSavesTheEditorInFront() async throws {
        let focus = EditorFocus()
        #expect(!focus.canSave)
        focus.save()
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        focus.model = model
        #expect(focus.canSave)
        focus.save()
        #expect(model.saver.isSaving)
        #expect(!focus.canSave)
        await settle()
        fake.end(.success(saved()))
        await settle()
    }

    @Test func theChipShowsTheLastSavedFileUntilTheNextOneReplacesIt() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        #expect(model.fileChip == nil)
        model.saveMP4()
        await settle()
        #expect(model.fileChip == nil)
        fake.end(.success(saved()))
        await settle()
        #expect(model.fileChip == FileChip(file: saved(), isBeforeLastEdit: false))

        // An edit makes the file out of date. Undo puts back what is in it.
        try model.apply(.setPadding(0))
        #expect(model.fileChip == FileChip(file: saved(), isBeforeLastEdit: true))
        model.undo()
        #expect(model.fileChip?.isBeforeLastEdit == false)
        model.redo()

        // A save that ends without a file leaves the chip as it was.
        model.saveMP4()
        await settle()
        #expect(model.fileChip?.isBeforeLastEdit == true)
        fake.end(.failure(.diskFull))
        await settle()
        #expect(model.fileChip == FileChip(file: saved(), isBeforeLastEdit: true))

        var second = saved()
        second.url = second.url.deletingLastPathComponent().appendingPathComponent("recording-2.mp4")
        model.saveMP4()
        await settle()
        fake.end(.success(second))
        await settle()
        #expect(model.fileChip == FileChip(file: second, isBeforeLastEdit: false))
    }

    @Test func theMenuShowsTheSavedFileInFinder() async throws {
        let focus = EditorFocus()
        #expect(!focus.canShowMP4)
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        focus.model = model
        var shown: [URL] = []
        model.saver.onShowInFinder = { shown.append($0) }
        #expect(!focus.canShowMP4)
        focus.showMP4()
        #expect(shown.isEmpty)
        model.saveMP4()
        await settle()
        fake.end(.success(saved()))
        await settle()
        #expect(focus.canShowMP4)
        focus.showMP4()
        #expect(shown == [saved().url])
    }

    @Test func aRecordingWithoutItsMovieCannotBeSaved() {
        var missing = opened
        missing.isMediaMissing = true
        let fake = MP4SaverTests.FakeExport()
        let autosave = ProjectAutosave(write: { [disk] in try disk.write($0) }, wait: { [gate] in await gate.wait() })
        let model = EditorModel(missing, autosave: autosave, exporting: fake.make())
        #expect(!model.canSave)
        model.saveMP4()
        #expect(!model.saver.isSaving)
    }

    @Test func aSplitLeavesTheVideoPlayingAndTheSavedFileUpToDate() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = makeSavingModel(fake)
        model.saveMP4()
        await settle()
        fake.end(.success(saved()))
        await settle()
        let playback = try #require(model.playback)
        playback.togglePlay(clock: 0)
        playback.tick(clock: 5)
        let playhead = playback.playhead
        try model.apply(.split(at: .milliseconds(3_000)))
        model.undo()
        model.redo()
        #expect(playback.isPlaying)
        #expect(playback.playhead == playhead)
        #expect(model.fileChip?.isBeforeLastEdit == false)
        // Any other edit still counts, and a cut still stops the video.
        try model.apply(.cut(range(3_000, 4_000)))
        #expect(!playback.isPlaying)
        #expect(model.fileChip?.isBeforeLastEdit == true)
    }
}

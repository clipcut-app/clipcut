import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct RenameModelTests {
    let models: EditorModelTests
    init() throws { models = try EditorModelTests() }

    /// Waits for the renames asked for so far.
    private func settle(_ model: EditorModel) async {
        await models.gate.open()
        await model.close()
    }

    @Test func aNameLeftAsItWasRenamesNothing() async throws {
        let model = models.makeModel()
        let rename = RenameModel(editor: model)
        rename.start()
        #expect(rename.isTyping)
        #expect(rename.typed == model.name)
        rename.end(byKey: true)
        #expect(!rename.isTyping)
        #expect(rename.keyEndings == 1)
        await settle(model)
        #expect(model.name == "Recording 2026-12-19 14.12")
        #expect(model.renameNews == nil)
    }

    @Test func aTypedNameIsGivenAndReadOut() async throws {
        let model = models.makeModel()
        let rename = RenameModel(editor: model)
        rename.start()
        rename.typed = "Signup bug"
        rename.end()
        #expect(rename.keyEndings == 0)
        await settle(model)
        #expect(model.name == "Signup bug")
        #expect(model.renameStatus == nil)
        #expect(model.renameNews?.text == "Renamed to Signup bug.")

        rename.start()
        rename.typed = "x"
        rename.cancel()
        await settle(model)
        #expect(model.name == "Signup bug")
    }

    @Test func closingAndSavingUseTheNameStillBeingTyped() async throws {
        let model = models.makeModel()
        let rename = RenameModel(editor: model)
        rename.start()
        rename.typed = "closed"
        await settle(model)
        #expect(model.name == "closed")

        let fake = MP4SaverTests.FakeExport()
        let saving = models.makeSavingModel(fake)
        let again = RenameModel(editor: saving)
        again.start()
        again.typed = "saved"
        saving.saveMP4()
        #expect(!again.isTyping)
        #expect(!again.canStart)
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fake.asked.map(\.name) == ["saved"])
        // Not while it saves.
        again.start()
        #expect(!again.isTyping)
        fake.end(.failure(.cancelled))
    }

    @Test func aRenameThatFailsIsSaidUntilTheNext() async throws {
        let model = models.makeModel()
        let rename = RenameModel(editor: model)
        try FileManager.default.removeItem(at: models.package)
        rename.start()
        rename.typed = "after"
        rename.end()
        await settle(model)
        #expect(model.renameStatus == .cantRename)
        #expect(model.renameStatus?.showsInFinder == true)
        #expect(model.renameNews?.text == EditorStatus.cantRename.text)
        let first = model.renameNews
        // The same words again are news again.
        rename.start()
        rename.typed = "after"
        rename.end()
        #expect(model.renameStatus == nil)
        await settle(model)
        #expect(model.renameNews != first)
        #expect(model.renameNews?.text == first?.text)
    }

    @Test func onlyTheLastOfTwoRenamesIsSaid() async throws {
        let model = models.makeModel()
        try FileManager.default.removeItem(at: models.package)
        let first = model.rename(to: "one")
        let second = model.rename(to: "two")
        #expect(await first.value == .failed)
        #expect(await second.value == .failed)
        #expect(model.renameNews?.number == 2)
        #expect(model.renameStatus == .cantRename)
    }

    /// A save that failed and a rename that failed are both there to read.
    @Test func aRenameThatFailsDoesNotHideWhatTheSaveSaid() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = models.makeSavingModel(fake)
        model.saveMP4()
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        fake.end(.failure(.stalled))
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        #expect(models.line(model) == .stalled)
        #expect(models.lineOfSave(model) == nil)
        try FileManager.default.removeItem(at: models.package)
        #expect(await model.rename(to: "after").value == .failed)
        #expect(models.line(model) == .cantRename)
        #expect(models.lineOfSave(model) == .stalled)
    }

    @Test func aFileThatIsGoneTakesTheLineAboutItsNameWithIt() async throws {
        let fake = MP4SaverTests.FakeExport()
        var exporting = fake.make()
        exporting.rename = { (_, _) throws(FileRename.Failure) in throw .init(code: EPERM) }
        let model = models.makeSavingModel(fake, exporting)
        let url = models.sibling("Recording 2026-12-19 14.12.mp4")
        try Data("video".utf8).write(to: url)
        model.saveMP4()
        for _ in 0..<500 where !fake.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        fake.end(
            .success(.init(url: url, width: 1920, height: 1080, duration: .milliseconds(42_400), bytes: 5)))
        for _ in 0..<500 where model.saver.isSaving { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await model.rename(to: "after").value == .renamed(name: "after", savedFile: .kept))
        #expect(model.renameStatus == .keptMP4Name(file: url.lastPathComponent))
        // It takes the place of "Saved.", which would still offer Rename above it.
        #expect(models.line(model) == .keptMP4Name(file: url.lastPathComponent))
        #expect(model.saver.status?.isSaved == true)
        #expect(models.lineOfSave(model) == nil)
        try FileManager.default.moveItem(at: url, to: models.sibling("after.mp4"))
        await model.saver.checkLastSaved()
        #expect(model.renameStatus == nil)
    }

    #if canImport(Darwin)
        @Test func aRenameInFinderAnswersTheOneThatFailed() async throws {
            let model = models.makeModel()
            #expect(chmod(models.package.deletingLastPathComponent().path, 0o500) == 0)
            let ending = await model.rename(to: "after").value
            #expect(chmod(models.package.deletingLastPathComponent().path, 0o700) == 0)
            #expect(ending == .failed)
            #expect(model.renameStatus == .cantRename)
            await model.checkName()
            #expect(model.renameStatus == .cantRename)
            try FileManager.default.moveItem(at: models.package, to: models.sibling("after.clipcut"))
            await model.checkName()
            #expect(model.name == "after")
            #expect(model.renameStatus == nil)
        }
    #endif

    @Test func renamingIsOfferedWhileThereIsOnlyADate() async throws {
        let model = models.makeModel()
        let rename = RenameModel(editor: model)
        #expect(!rename.isOffered)
        rename.start()
        rename.typed = ""
        rename.end()
        await settle(model)
        #expect(rename.isOffered)
        rename.start()
        #expect(!rename.isOffered)
    }
}

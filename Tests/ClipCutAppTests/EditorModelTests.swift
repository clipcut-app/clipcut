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

        await model.retrySaving()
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
        let before = model.project
        try model.apply(.setPadding(0))
        #expect(model.project == before)
    }

    @Test func undoWaitsForTheEditHistory() throws {
        #expect(!makeModel().canUndo)
    }
}

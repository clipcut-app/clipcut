import ClipCutCore
import ClipCutExport
import Foundation
import Synchronization
import Testing

@testable import ClipCutApp

/// The file chip's text, and letting go of a file that is no longer there.
@MainActor @Suite struct FileChipTests {
    func file(_ url: URL = URL(fileURLWithPath: "/Users/someone/Movies/ClipCut/signup-bug.mp4"), bytes: Int = 9_800_000)
        -> MP4Saver.Saved
    {
        MP4Saver.Saved(url: url, width: 1920, height: 1080, duration: .milliseconds(31_000), bytes: bytes)
    }

    @Test func showsTheNameAndSizeAndSaysWhenAnEditCameLater() {
        var chip = FileChip(file: file(), isBeforeLastEdit: false)
        #expect(chip.name == "signup-bug.mp4")
        #expect(chip.detail == "9.8 MB")
        #expect(chip.spoken == "signup-bug.mp4, 9.8 megabytes. Press to show in Finder.")
        chip.isBeforeLastEdit = true
        #expect(chip.detail == "9.8 MB · before last edit")
        #expect(chip.spoken == "signup-bug.mp4, 9.8 megabytes, before last edit. Press to show in Finder.")
    }

    @Test func sizesAreSaidInWholeWords() {
        #expect(FileChip.spokenSize(820_000) == "820 kilobytes")
        #expect(FileChip.spokenSize(1_000) == "1 kilobyte")
        #expect(FileChip.spokenSize(1_000_000) == "1 megabyte")
        #expect(FileChip.spokenSize(1_240_000_000) == "1.2 gigabytes")
    }

    /// Saves `saved` through a stand-in export, with the real look for the file on disk.
    func saver(with saved: MP4Saver.Saved, look: (@Sendable () -> Bool)? = nil) async -> MP4Saver {
        let fake = MP4SaverTests.FakeExport()
        var exporting = fake.make()
        if let look { exporting.isInPlace = { _ in look() } }
        let saver = MP4Saver(exporting: exporting)
        saver.save(
            MP4SaverTests().project, named: "Signup bug", to: saved.url.deletingLastPathComponent(), folderName: "Saved"
        )
        while !fake.isRunning { await Task.yield() }
        fake.end(.success(saved))
        while saver.isSaving { await Task.yield() }
        return saver
    }

    @Test func aSlowDiskIsAskedOnceAtATime() async {
        let looks = Mutex(0)
        let answer = DispatchSemaphore(value: 0)
        let saver = await saver(with: file()) {
            looks.withLock { $0 += 1 }
            answer.wait()
            return false
        }
        let first = Task { await saver.checkLastSaved() }
        while looks.withLock({ $0 }) == 0 { await Task.yield() }
        await saver.checkLastSaved()
        #expect(looks.withLock { $0 } == 1)
        #expect(saver.lastSaved != nil)
        answer.signal()
        await first.value
        #expect(saver.lastSaved == nil)
    }

    @Test(arguments: ["deleted", "moved", "replaced", "folder"])
    func aFileThatIsGoneTakesTheChipWithIt(how: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FileChipTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("signup-bug.mp4")
        try Data(count: 100).write(to: url)
        let saved = file(url, bytes: 100)
        let saver = await saver(with: saved)
        await saver.checkLastSaved()
        #expect(saver.lastSaved == saved)

        switch how {
        case "moved":
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("elsewhere.mp4"))
        case "replaced":
            // Another file under the same name is not the one that was saved.
            try Data(count: 60).write(to: url)
        default:
            try FileManager.default.removeItem(at: url)
            if how == "folder" {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
        }
        await saver.checkLastSaved()
        #expect(saver.lastSaved == nil)
        #expect(!saver.isSaving)
        #expect(saver.status?.text == "Saved. 0:31, 1920 × 1080, 0.1 KB.")
    }
}

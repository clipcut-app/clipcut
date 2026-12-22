import Foundation
import Testing

@testable import ClipCutExport

@Suite struct LeftoversTests {
    let id = "0F3C1A52-7B5E-4C0B-9C55-2D9B1E0A7C11"
    /// Late enough for a file written just now to count as left behind.
    let later = Date(timeIntervalSinceNow: OutputFile.quietTime + 60)

    /// Runs `body` with an empty folder that is removed afterwards.
    func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// An export that has begun: the encoder has made its file, and it is marked.
    func begin(_ name: String, in folder: URL) throws -> OutputFile {
        let file = try OutputFile(in: folder, name: name)
        try Data("half a video".utf8).write(to: file.temporaryURL, options: .withoutOverwriting)
        file.markAsUnfinished()
        return file
    }

    /// What a crash leaves: the file, marked, with nobody holding its lock.
    func leaveBehind(_ name: String, in folder: URL) throws -> String {
        try begin(name, in: folder).temporaryName
    }

    func removeLeftovers(in folder: URL, now: Date) {
        OutputFile.removeLeftovers(in: open(folder.path, O_RDONLY | O_DIRECTORY), now: now)
    }

    /// The name in the mark on the file at `path`.
    func mark(at path: String) -> String? {
        let file = open(path, O_RDONLY)
        defer { close(file) }
        return OutputFile.markedName(of: file)
    }

    @Test(arguments: ["recording", "Fix the login page", "v1.2 (new)", "Übung 日本 🎬"])
    func removesWhatACrashLeft(name: String) throws {
        try withFolder { folder in
            let left = try leaveBehind(name, in: folder)
            #expect(try names(in: folder) == [left])
            removeLeftovers(in: folder, now: later)
            #expect(try names(in: folder).isEmpty)
        }
    }

    @Test func leavesAFileThatIsStillBeingWritten() throws {
        try withFolder { folder in
            // As far as the clock goes it could be a leftover: the lock says otherwise.
            let running = try begin("recording", in: folder)
            removeLeftovers(in: folder, now: later)
            #expect(running.temporary == .file)
            // It goes on to be saved as usual, and its lock is not in the way afterwards.
            #expect(try running.moveIntoPlace().name == "recording.mp4")
            #expect(try names(in: folder) == ["recording.mp4"])
        }
    }

    @Test func leavesAFileThatWasWrittenToRecently() throws {
        try withFolder { folder in
            let left = try leaveBehind("recording", in: folder)
            for now in [Date(), Date(timeIntervalSinceNow: OutputFile.quietTime - 60), .distantPast] {
                removeLeftovers(in: folder, now: now)
                #expect(try names(in: folder) == [left])
            }
        }
    }

    @Test func leavesAFileClipCutDidNotMake() throws {
        try withFolder { folder in
            // The right name and no mark: someone else's, whatever it is called.
            let theirs = ".recording.\(id).mp4"
            try Data("theirs".utf8).write(to: folder.appendingPathComponent(theirs))
            // The mark and another name: someone has made it theirs.
            let renamed = ".kept.\(id).mp4"
            for name in [renamed, "kept.mp4"] {
                let left = try leaveBehind("recording", in: folder)
                try FileManager.default.moveItem(
                    at: folder.appendingPathComponent(left), to: folder.appendingPathComponent(name))
            }
            removeLeftovers(in: folder, now: later)
            #expect(try names(in: folder) == [renamed, theirs, "kept.mp4"].sorted())
        }
    }

    @Test func leavesLinksAndFolders() throws {
        try withFolder { folder in
            let elsewhere = folder.appendingPathComponent("Elsewhere")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
            let left = try leaveBehind("recording", in: elsewhere)
            // A link with the very name that is in the mark of the file it leads to.
            try FileManager.default.createSymbolicLink(
                atPath: folder.appendingPathComponent(left).path, withDestinationPath: "Elsewhere/\(left)")
            let directory = ".recording.\(id).mp4"
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(directory), withIntermediateDirectories: false)

            removeLeftovers(in: folder, now: later)
            #expect(try names(in: folder) == [left, directory, "Elsewhere"].sorted())
            #expect(try names(in: elsewhere) == [left])
        }
    }

    @Test func anExportWithNoRoomCanWaitForTheSpace() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = folder.appendingPathComponent(try leaveBehind("recording", in: folder))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: left.path)
        await OutputFile.removeLeftovers(in: folder, limit: .seconds(60))
        #expect(try names(in: folder).isEmpty)
        // A folder that is not there is no reason to wait.
        await OutputFile.removeLeftovers(in: folder.appendingPathComponent("Gone"), limit: .seconds(60))
    }

    @Test func aSavedFileHasNoMark() throws {
        try withFolder { folder in
            let saved = try begin("recording", in: folder).moveIntoPlace()
            #expect(mark(at: saved.url.path) == nil)
        }
    }

    @Test func onlyTheNamesExportsUseAreLookedAt() throws {
        #expect(OutputFile.isTemporaryName(".recording.\(id).mp4"))
        #expect(OutputFile.isTemporaryName(".a.b.\(id).mp4"))
        for name in [
            "recording.mp4", "recording.\(id).mp4", ".recording.mp4", ".\(id).mp4", "..\(id).mp4",
            ".recording\(id).mp4", ".recording.\(id).mov", ".recording.\(id)", ".recording.\(id.lowercased()).mp4",
            ".recording.\(id.dropLast()).mp4", "..hidden.\(id).mp4", ".mp4", ".", "..", "",
        ] {
            #expect(!OutputFile.isTemporaryName(name), "\(name)")
        }
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "Any name")
            #expect(OutputFile.isTemporaryName(file.temporaryName))
        }
    }
}

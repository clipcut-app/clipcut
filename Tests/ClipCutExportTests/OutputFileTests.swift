import Foundation
import Testing

@testable import ClipCutExport

@Suite struct OutputFileTests {
    /// Runs `body` with an empty folder that is removed afterwards.
    func withFolder(_ body: (URL) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        let folder = parent.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try body(folder)
    }

    func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func text(_ folder: URL, _ name: String) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    /// Stands in for the encoder, which creates the file at the path it is given.
    func encode(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url, options: .withoutOverwriting)
    }

    @Test(arguments: [true, false])
    func movesTheFinishedFileToItsName(exclusiveRename: Bool) throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "recording", usesExclusiveRename: exclusiveRename)
            #expect(file.temporary == .missing)
            try encode("video", to: file.temporaryURL)
            #expect(file.temporary == .file)
            // Until it is complete, the only thing in the folder is a hidden file.
            #expect(try names(in: folder) == [file.temporaryName])
            #expect(file.temporaryName.hasPrefix(".") && file.temporaryName.hasSuffix(".mp4"))

            let saved = try file.moveIntoPlace()
            #expect(saved.name == "recording.mp4")
            #expect(saved.url.lastPathComponent == "recording.mp4")
            #expect(saved.bytes == 5)
            #expect(try names(in: folder) == ["recording.mp4"])
            #expect(text(folder, "recording.mp4") == "video")
            // Discarding afterwards leaves the saved file alone.
            file.discard()
            #expect(try names(in: folder) == ["recording.mp4"])
        }
    }

    @Test(arguments: [true, false])
    func neverReplacesWhatIsAlreadyThere(exclusiveRename: Bool) throws {
        try withFolder { folder in
            // A file, a folder and a link that leads nowhere each keep their name.
            try encode("first", to: folder.appendingPathComponent("recording.mp4"))
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("recording-2.mp4"), withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(
                atPath: folder.appendingPathComponent("recording-3.mp4").path, withDestinationPath: "nowhere")

            for expected in ["recording-4.mp4", "recording-5.mp4"] {
                let file = try OutputFile(in: folder, name: "recording", usesExclusiveRename: exclusiveRename)
                try encode(expected, to: file.temporaryURL)
                #expect(try file.moveIntoPlace().name == expected)
                #expect(text(folder, expected) == expected)
            }
            #expect(text(folder, "recording.mp4") == "first")
            #expect(
                try names(in: folder) == [
                    "recording-2.mp4", "recording-3.mp4", "recording-4.mp4", "recording-5.mp4", "recording.mp4",
                ])
        }
    }

    @Test(arguments: [true, false])
    func givesUpWhenEveryNameIsTaken(exclusiveRename: Bool) throws {
        try withFolder { folder in
            for name in ["a.mp4", "a-2.mp4", "a-3.mp4"] { try encode(name, to: folder.appendingPathComponent(name)) }
            let file = try OutputFile(in: folder, name: "a", usesExclusiveRename: exclusiveRename)
            try encode("new", to: file.temporaryURL)
            #expect(throws: ExportError.namesTaken) { try file.moveIntoPlace(highestNumber: 3) }
            // The file is still there to be moved or discarded, and nothing was replaced.
            #expect(file.temporary == .file)
            #expect(["a.mp4", "a-2.mp4", "a-3.mp4"].allSatisfy { text(folder, $0) == $0 })
            file.discard()
            #expect(try names(in: folder) == ["a-2.mp4", "a-3.mp4", "a.mp4"])
        }
    }

    @Test func writesAPictureItself() throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "a", fileExtension: OutputFile.pictureExtension)
            // Longer than one write takes on most systems.
            let picture = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
            try file.write(picture)
            #expect(file.temporaryName.hasSuffix(".png"))
            #expect(try names(in: folder) == [file.temporaryName])
            #expect(try file.moveIntoPlace().name == "a.png")
            #expect(try Data(contentsOf: folder.appendingPathComponent("a.png")) == picture)

            // A link under the hidden name is not followed.
            let other = try OutputFile(in: folder, name: "b", fileExtension: OutputFile.pictureExtension)
            try FileManager.default.createSymbolicLink(
                atPath: folder.appendingPathComponent(other.temporaryName).path, withDestinationPath: "a.png")
            #expect(throws: ExportError.self) { try other.write(Data()) }
            #expect(try Data(contentsOf: folder.appendingPathComponent("a.png")) == picture)
        }
    }

    @Test(arguments: [true, false])
    func takesOnlyTheNameItWasAskedTo(exclusiveRename: Bool) throws {
        try withFolder { folder in
            func save(_ contents: String) throws -> String {
                let file = try OutputFile(
                    in: folder, name: "a", numbersTakenNames: false, usesExclusiveRename: exclusiveRename)
                try encode(contents, to: file.temporaryURL)
                defer { file.discard() }
                return try file.moveIntoPlace().name
            }
            let first = try save("first")
            #expect(first == "a.mp4")
            #expect(throws: ExportError.namesTaken) { _ = try save("second") }
            #expect(try names(in: folder) == ["a.mp4"])
            #expect(text(folder, "a.mp4") == "first")
        }
    }

    /// A disk that answers once the test lets it.
    final class SlowDisk: Sendable {
        private let answers = DispatchSemaphore(value: 0)
        private let asked = AsyncStream<Void>.makeStream()

        func wait() {
            asked.continuation.yield()
            answers.wait()
        }
        /// Returns once something waits for the disk.
        func isAsked() async { for await _ in asked.stream { break } }
        func answer(times: Int = 1) { for _ in 0..<times { answers.signal() } }
    }

    @Test func aFolderWhoseDiskDoesNotAnswerIsUnavailable() async throws {
        let disk = SlowDisk()
        await #expect(throws: ExportError.destinationUnavailable("its disk does not answer")) {
            try await OutputFile.opened(within: .milliseconds(100)) { () throws(ExportError) in
                disk.wait()
                throw .destinationUnavailable("too late")
            }
        }
        disk.answer()
    }

    @Test func cancellingDoesNotWaitForAFolderToOpen() async throws {
        let disk = SlowDisk()
        let opening = Task {
            try await OutputFile.opened(within: .seconds(3600)) { () throws(ExportError) in
                disk.wait()
                throw .destinationUnavailable("too late")
            }
        }
        await disk.isAsked()
        opening.cancel()
        await #expect(throws: ExportError.cancelled) { try await opening.value }
        disk.answer()
    }

    @Test func aFolderThatDoesNotOpenSaysWhyAtOnce() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        await #expect(throws: ExportError.destinationUnavailable("No such file or directory")) {
            try await OutputFile.opened(within: .seconds(3600)) { () throws(ExportError) in
                try OutputFile(in: missing, name: "demo")
            }
        }
    }

    @Test func discardRemovesTheUnfinishedFile() throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "recording")
            // Nothing to remove yet.
            file.discard()
            try encode("half", to: file.temporaryURL)
            file.discard()
            #expect(try names(in: folder).isEmpty)
            #expect(throws: ExportError.destinationChanged) { try file.moveIntoPlace() }
            #expect(try names(in: folder).isEmpty)
        }
    }

    @Test func twoSavesToOneFolderDoNotShareAFile() throws {
        try withFolder { folder in
            let first = try OutputFile(in: folder, name: "recording")
            let second = try OutputFile(in: folder, name: "recording")
            #expect(first.temporaryName != second.temporaryName)
            try encode("one", to: first.temporaryURL)
            try encode("two", to: second.temporaryURL)
            #expect(try second.moveIntoPlace().name == "recording.mp4")
            #expect(try first.moveIntoPlace().name == "recording-2.mp4")
            #expect(text(folder, "recording.mp4") == "two")
            #expect(text(folder, "recording-2.mp4") == "one")
        }
    }

    @Test func aRenamedFolderStillGetsItsFile() throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "recording")
            try encode("video", to: file.temporaryURL)
            let renamed = folder.deletingLastPathComponent().appendingPathComponent("Films")
            try FileManager.default.moveItem(at: folder, to: renamed)
            // Something else takes the old path.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

            let saved = try file.moveIntoPlace()
            #expect(try names(in: renamed) == ["recording.mp4"])
            #expect(try names(in: folder).isEmpty)
            #if canImport(Darwin)
                // The saved file's location is where the folder is now.
                #expect(saved.url.deletingLastPathComponent().lastPathComponent == "Films")
                #expect(text(saved.url.deletingLastPathComponent(), "recording.mp4") == "video")
            #else
                #expect(saved.name == "recording.mp4")
            #endif
        }
    }

    @Test func aFileWrittenSomewhereElseIsNotMovedIn() throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "recording")
            let stalePath = folder.appendingPathComponent(file.temporaryName)
            // The folder is swapped for another before the encoder opens its file by path.
            let renamed = folder.deletingLastPathComponent().appendingPathComponent("Films")
            try FileManager.default.moveItem(at: folder, to: renamed)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try encode("video", to: stalePath)

            #expect(file.temporary == .missing)
            #expect(throws: ExportError.destinationChanged) { try file.moveIntoPlace() }
            #expect(try names(in: renamed).isEmpty)
            #expect(try names(in: folder) == [file.temporaryName])
        }
    }

    @Test func aLinkOrFolderInTheFilesPlaceIsNotMovedIn() throws {
        try withFolder { folder in
            let outside = folder.deletingLastPathComponent().appendingPathComponent("outside.mp4")
            try encode("someone else's", to: outside)

            let linked = try OutputFile(in: folder, name: "recording")
            try FileManager.default.createSymbolicLink(at: linked.temporaryURL, withDestinationURL: outside)
            #expect(linked.temporary == .somethingElse)
            #expect(throws: ExportError.destinationChanged) { try linked.moveIntoPlace() }
            linked.discard()
            #expect(text(outside.deletingLastPathComponent(), "outside.mp4") == "someone else's")

            let foldered = try OutputFile(in: folder, name: "recording")
            try FileManager.default.createDirectory(at: foldered.temporaryURL, withIntermediateDirectories: false)
            #expect(foldered.temporary == .somethingElse)
            #expect(throws: ExportError.destinationChanged) { try foldered.moveIntoPlace() }
            // Discarding removes a file or a link, never a folder.
            foldered.discard()
            #expect(try names(in: folder) == [foldered.temporaryName])
        }
    }

    @Test(arguments: [
        "", ".", "..", ".hidden", "a/b", "/a", "a\u{0}b", "line\nbreak", "tab\there", "bell\u{7}",
        "delete\u{7F}", "line\u{2028}separator", "paragraph\u{2029}separator",
        // A separator or a leading dot with a combining accent is one character, but still that byte.
        "a/\u{301}b", ".\u{301}hidden",
        String(repeating: "n", count: 201), String(repeating: "é", count: 101),
    ])
    func refusesANameThatIsNotOnePlainFileName(name: String) throws {
        try withFolder { folder in
            #expect(throws: ExportError.invalidFileName) { try OutputFile(in: folder, name: name) }
            let left = try names(in: folder)
            #expect(left.isEmpty)
        }
    }

    @Test(arguments: [
        "recording-2026-12-19-14-12", "Demo for Ana", "a", "naïve café", "录屏", "a.b", "a:b", "back\\slash",
        String(repeating: "n", count: 200),
    ])
    func takesAnyOtherName(name: String) throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: name)
            try encode("video", to: file.temporaryURL)
            #expect(try file.moveIntoPlace().name == name + ".mp4")
        }
    }

    @Test func refusesADestinationThatIsNotAFolder() throws {
        try withFolder { folder in
            let missing = folder.appendingPathComponent("missing")
            #expect(throws: ExportError.destinationUnavailable("No such file or directory")) {
                try OutputFile(in: missing, name: "recording")
            }
            let plainFile = folder.appendingPathComponent("file")
            try encode("x", to: plainFile)
            #expect(throws: ExportError.destinationUnavailable("Not a directory")) {
                try OutputFile(in: plainFile, name: "recording")
            }
            #expect(throws: ExportError.destinationUnavailable("it is not a file location")) {
                try OutputFile(in: URL(string: "https://example.com/Movies")!, name: "recording")
            }
        }
    }

    @Test func refusesAFolderItCannotWriteTo() throws {
        // The user that runs everything can write anywhere, so there is nothing to refuse.
        guard geteuid() != 0 else { return }
        try withFolder { folder in
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            // Found before any video is encoded.
            #expect(throws: ExportError.destinationUnavailable("Permission denied")) {
                try OutputFile(in: folder, name: "recording")
            }
        }
    }

    @Test(arguments: [true, false])
    func aFileSwappedInJustBeforeTheMoveIsNotReportedAsSaved(exclusiveRename: Bool) throws {
        try withFolder { folder in
            let file = try OutputFile(in: folder, name: "recording", usesExclusiveRename: exclusiveRename)
            try encode("video", to: file.temporaryURL)
            let path = file.temporaryURL
            #expect(throws: ExportError.destinationChanged) {
                try file.moveIntoPlace(whenChecked: {
                    try? FileManager.default.removeItem(at: path)
                    try? Data("someone else's".utf8).write(to: path)
                })
            }
            // What was swapped in is not the export's to remove.
            #expect(text(folder, "recording.mp4") == "someone else's")
        }
    }

    @Test func errorTextNamesNoPath() {
        let errors: [ExportError] = [
            .invalidFileName, .destinationUnavailable("Permission denied"), .destinationChanged, .namesTaken,
            .diskFull, .writeFailed("Permission denied"),
        ]
        for error in errors {
            #expect(!error.description.contains("/"))
            #expect(!error.description.isEmpty)
        }
        #expect(ExportError.writing(ENOSPC) == .diskFull)
        #expect(ExportError.writing(EDQUOT) == .diskFull)
        #expect(ExportError.writing(EIO) == .writeFailed("Input/output error"))
    }
}

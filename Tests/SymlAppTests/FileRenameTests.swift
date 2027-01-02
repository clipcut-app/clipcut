import Foundation
import SymlCore
import Testing

@testable import SymlApp

@Suite struct FileRenameTests {
    let packages: EditorPackageTests
    var folder: URL { packages.folder }

    init() throws { packages = try EditorPackageTests() }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func open(_ name: String) throws -> (EditorPackage, Project) {
        let (url, project) = try packages.makePackage(named: name)
        return (try EditorPackage.open(url).package, project)
    }

    private func saved(_ name: String, _ contents: String = "video") throws -> MP4Saver.Saved {
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return MP4Saver.Saved(
            url: url, width: 2, height: 2, duration: .milliseconds(1_000), bytes: contents.utf8.count)
    }

    private func contents(_ name: String) throws -> String {
        String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
    }

    @Test(arguments: [true, false]) func aRecordingIsRenamedWhereItIs(exclusive: Bool) throws {
        let (package, project) = try open("before")
        #expect(try package.rename(to: "Signup bug", usesExclusiveRename: exclusive) == "Signup bug")
        #expect(try names() == ["Signup bug.syml"])
        // Edits go on into it, and its movie is still there.
        let edited = try project.applying(.setPadding(0))
        try package.write(edited)
        let opened = try EditorPackage.open(folder.appendingPathComponent("Signup bug.syml"))
        #expect(opened.project == edited)
        #expect(!opened.isMediaMissing)
    }

    /// One from before the app was called Syml ends like a new one once it is renamed.
    @Test func anOlderRecordingGetsTheNewExtension() throws {
        let (url, project) = try packages.makePackage(named: "before")
        let old = folder.appendingPathComponent("before.clipcut")
        try FileManager.default.moveItem(at: url, to: old)
        let package = try EditorPackage.open(old).package
        #expect(package.name == "before")
        #expect(try package.rename(to: "Signup bug") == "Signup bug")
        #expect(try names() == ["Signup bug.syml"])
        #expect(try EditorPackage.open(folder.appendingPathComponent("Signup bug.syml")).project == project)
    }

    @Test(arguments: [true, false]) func aTakenNameGetsANumber(exclusive: Bool) throws {
        _ = try open("Signup bug")
        try Data("mine".utf8).write(to: folder.appendingPathComponent("Signup bug 2.syml"))
        let (package, _) = try open("before")
        #expect(try package.rename(to: "Signup bug", usesExclusiveRename: exclusive) == "Signup bug 3")
        #expect(try names() == ["Signup bug 2.syml", "Signup bug 3.syml", "Signup bug.syml"])
        #expect(try contents("Signup bug 2.syml") == "mine")
    }

    @Test func aLinkTakesANameToo() throws {
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("Signup bug.syml"),
            withDestinationURL: folder.appendingPathComponent("nowhere"))
        let (package, _) = try open("before")
        #expect(try package.rename(to: "Signup bug") == "Signup bug 2")
    }

    @Test func itsOwnNumberedNameIsFree() throws {
        _ = try open("Signup bug")
        let (package, _) = try open("Signup bug 2")
        #expect(try package.rename(to: "Signup bug") == "Signup bug 2")
        #expect(try names() == ["Signup bug 2.syml", "Signup bug.syml"])
    }

    @Test(arguments: [true, false]) func onlyTheLetterCaseCanChange(exclusive: Bool) throws {
        let (package, _) = try open("signup")
        #expect(try package.rename(to: "Signup", usesExclusiveRename: exclusive) == "Signup")
        #expect(try names() == ["Signup.syml"])
        let file = try saved("signup.mp4")
        #expect(try file.renamed(to: "Signup", usesExclusiveRename: exclusive)?.fileName == "Signup.mp4")
        #expect(try names() == ["Signup.syml", "Signup.mp4"])
        #expect(try contents("Signup.mp4") == "video")
    }

    @Test func aFolderThatTakesNoChangesKeepsTheName() throws {
        let (package, _) = try open("before")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        // Nothing is refused to root.
        guard !FileManager.default.isWritableFile(atPath: folder.path) else { return }
        #expect(throws: FileRename.Failure(code: EACCES)) { try package.rename(to: "after") }
        #expect(try names() == ["before.syml"])
    }

    @Test func aRecordingThatWasDeletedIsNotRenamed() throws {
        let (package, _) = try open("before")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("before.syml"))
        #expect(throws: FileRename.Failure.self) { try package.rename(to: "after") }
        #expect(try names().isEmpty)
    }

    @Test func aRenameDuringAWriteLosesNothing() async throws {
        let (package, project) = try open("before")
        let edited = try project.applying(.setPadding(0))
        let writing = Task.detached { for _ in 0..<20 { try package.write(edited) } }
        for number in 1...20 { try package.rename(to: "take \(number)") }
        try await writing.value
        #expect(try names() == ["take 20.syml"])
        #expect(try ProjectFile.load(package: folder.appendingPathComponent("take 20.syml")) == edited)
    }

    @Test(arguments: [true, false]) func aSavedMP4IsRenamed(exclusive: Bool) throws {
        let file = try saved("before.mp4")
        _ = try saved("Signup bug.mp4", "another")
        let renamed = try #require(try file.renamed(to: "Signup bug", usesExclusiveRename: exclusive))
        #expect(renamed.url == folder.appendingPathComponent("Signup bug-2.mp4"))
        #expect(renamed.bytes == file.bytes)
        #expect(try names() == ["Signup bug-2.mp4", "Signup bug.mp4"])
        #expect(try contents("Signup bug.mp4") == "another")
        #expect(try contents("Signup bug-2.mp4") == "video")
    }

    @Test func anMP4ThatIsNotTheOneSavedIsLeftAlone() throws {
        let moved = try saved("moved.mp4")
        try FileManager.default.removeItem(at: moved.url)
        #expect(try moved.renamed(to: "after") == nil)

        let replaced = try saved("replaced.mp4")
        try Data("something longer".utf8).write(to: replaced.url)
        #expect(try replaced.renamed(to: "after") == nil)

        let linked = try saved("linked.mp4")
        try FileManager.default.moveItem(at: linked.url, to: folder.appendingPathComponent("elsewhere.mp4"))
        try FileManager.default.createSymbolicLink(
            at: linked.url, withDestinationURL: folder.appendingPathComponent("elsewhere.mp4"))
        #expect(try linked.renamed(to: "after") == nil)
        #expect(try names() == ["elsewhere.mp4", "linked.mp4", "replaced.mp4"])

        let gone = MP4Saver.Saved(
            url: folder.appendingPathComponent("no folder/a.mp4"), width: 2, height: 2,
            duration: .milliseconds(1_000), bytes: 5)
        #expect(try gone.renamed(to: "after") == nil)
    }
}

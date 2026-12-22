import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@Suite struct EditorPackageTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "EditorPackageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A package as the recorder leaves it: `project.json` and the movie it names.
    func makePackage(named name: String = "Recording 2026-12-19 14.12", movie: Bool = true) throws -> (URL, Project) {
        let package = folder.appendingPathComponent("\(name).clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 2880, pixelHeight: 1800),
            duration: .milliseconds(42_000))
        try ProjectFile.save(project, package: package)
        if movie {
            let media = package.appendingPathComponent("media")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        }
        return (package, project)
    }

    @Test func opensARecordingWithItsMovie() throws {
        let (url, project) = try makePackage()
        let opened = try EditorPackage.open(url)
        #expect(opened.project == project)
        #expect(!opened.isMediaMissing)
        #expect(opened.package.name == "Recording 2026-12-19 14.12")
    }

    @Test func saysWhenTheMovieIsMissing() throws {
        let (url, _) = try makePackage(movie: false)
        #expect(try EditorPackage.open(url).isMediaMissing)
    }

    @Test func aFolderInTheMoviesPlaceCountsAsMissing() throws {
        let (url, _) = try makePackage(movie: false)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("media/screen.mov"), withIntermediateDirectories: true)
        #expect(try EditorPackage.open(url).isMediaMissing)
    }

    @Test func refusesAProjectFromANewerVersion() throws {
        let (url, _) = try makePackage()
        try Data(#"{"formatVersion": 99}"#.utf8).write(to: url.appendingPathComponent("project.json"))
        #expect(throws: EditorOpenFailure.newerVersion) { try EditorPackage.open(url) }
    }

    @Test func refusesAProjectItCannotRead() throws {
        let (damaged, _) = try makePackage(named: "damaged")
        try Data("{".utf8).write(to: damaged.appendingPathComponent("project.json"))
        #expect(throws: EditorOpenFailure.unreadable) { try EditorPackage.open(damaged) }

        let (empty, _) = try makePackage(named: "empty")
        try FileManager.default.removeItem(at: empty.appendingPathComponent("project.json"))
        #expect(throws: EditorOpenFailure.unreadable) { try EditorPackage.open(empty) }

        let notAFolder = folder.appendingPathComponent("file.clipcut")
        try Data().write(to: notAFolder)
        #expect(throws: EditorOpenFailure.unreadable) { try EditorPackage.open(notAFolder) }

        #expect(throws: EditorOpenFailure.unreadable) {
            try EditorPackage.open(folder.appendingPathComponent("nothing.clipcut"))
        }
    }

    @Test func refusesALinkInPlaceOfTheProjectFile() throws {
        let (url, _) = try makePackage()
        let (elsewhere, _) = try makePackage(named: "elsewhere")
        let projectFile = url.appendingPathComponent("project.json")
        try FileManager.default.removeItem(at: projectFile)
        try FileManager.default.createSymbolicLink(
            at: projectFile, withDestinationURL: elsewhere.appendingPathComponent("project.json"))
        #expect(throws: EditorOpenFailure.unreadable) { try EditorPackage.open(url) }
    }

    @Test func aPackageIsTheSameWhicheverPathReachesIt() throws {
        let (url, _) = try makePackage()
        let package = try EditorPackage.open(url).package
        let link = folder.appendingPathComponent("link.clipcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(EditorPackage.Identity(of: link) == package.identity)

        let renamed = folder.appendingPathComponent("Renamed.clipcut")
        try FileManager.default.moveItem(at: url, to: renamed)
        #expect(EditorPackage.Identity(of: renamed) == package.identity)
        #expect(EditorPackage.Identity(of: url) == nil)

        let (other, _) = try makePackage(named: "other")
        #expect(EditorPackage.Identity(of: other) != package.identity)
    }

    @Test func writesTheProjectBackWithNothingLeftOver() throws {
        let (url, project) = try makePackage()
        let opened = try EditorPackage.open(url)
        let edited = try project.applying(.setPadding(0))
        try opened.package.write(edited)
        #expect(try ProjectFile.load(package: url) == edited)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(names == ["media", "project.json"])
    }

    /// Writes a part file that was last touched `age` seconds ago.
    func writePart(_ name: String, in package: URL, age: TimeInterval = 7200) throws -> URL {
        let file = package.appendingPathComponent(name)
        try Data("{".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        return file
    }

    @Test func removesHalfWrittenProjectsAndNothingElse() throws {
        let (url, project) = try makePackage()
        let kept = [
            ".project.json.notes.partial", "project.json.partial",
            ".project.json.\(UUID().uuidString).partial.txt",
        ]
        for name in [".project.json.\(UUID().uuidString).partial"] + kept {
            _ = try writePart(name, in: url)
        }
        let package = try EditorPackage.open(url).package
        package.removeLeftoverParts()

        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(names == (["media", "project.json"] + kept).sorted())
        #expect(try EditorPackage.open(url).project == project)
    }

    @Test func leavesAPartThatMayStillBeBeingWritten() throws {
        let (url, _) = try makePackage()
        let recent = try writePart(".project.json.\(UUID().uuidString).partial", in: url, age: 60)
        let package = try EditorPackage.open(url).package
        package.removeLeftoverParts()
        #expect(FileManager.default.fileExists(atPath: recent.path))
        package.removeLeftoverParts(now: Date(timeIntervalSinceNow: 3600))
        #expect(!FileManager.default.fileExists(atPath: recent.path))
    }

    @Test func removesLeftoversOfTheOpenedPackageWhereverItMoved() throws {
        let (url, _) = try makePackage()
        let package = try EditorPackage.open(url).package
        let moved = url.deletingLastPathComponent().appendingPathComponent("moved")
        try FileManager.default.moveItem(at: url, to: moved)
        // Another package now sits at the old path with a file of the same name.
        let (other, _) = try makePackage()
        #expect(other.path == url.path)
        let part = try writePart(".project.json.\(UUID().uuidString).partial", in: other)
        let own = try writePart(".project.json.\(UUID().uuidString).partial", in: moved)
        package.removeLeftoverParts()
        #expect(FileManager.default.fileExists(atPath: part.path))
        #expect(!FileManager.default.fileExists(atPath: own.path))
    }

    @Test func refusesToWriteAProjectItCouldNotOpenAgain() throws {
        let (url, project) = try makePackage()
        let package = try EditorPackage.open(url).package
        let size = try ProjectFile.encode(project).count

        let longer = try project.applying(
            .cut(TimeRange(start: .milliseconds(1_000), end: .milliseconds(2_000))))
        #expect(try ProjectFile.encode(longer).count > size)
        #expect(throws: EditorPackage.WriteError(code: EFBIG)) { try package.write(longer, limit: size) }
        var invalid = project
        invalid.style.padding = -1
        #expect(throws: EditorPackage.WriteError(code: EINVAL)) { try package.write(invalid) }

        #expect(try EditorPackage.open(url).project == project)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(names == ["media", "project.json"])
    }

    @Test func refusesAPipeInPlaceOfTheProjectFile() throws {
        let (url, _) = try makePackage()
        let projectFile = url.appendingPathComponent("project.json")
        try FileManager.default.removeItem(at: projectFile)
        #expect(mkfifo(projectFile.path, 0o600) == 0)
        #expect(throws: EditorOpenFailure.unreadable) { try EditorPackage.open(url) }
    }

    @Test func twoWritersOnOnePackageEachLandAWholeProject() async throws {
        let (url, project) = try makePackage()
        let first = try EditorPackage.open(url).package
        let second = try EditorPackage.open(url).package
        let edits = try (0..<20).map { try project.applying(.setPadding(Double($0) / Style.referenceSize)) }
        await withTaskGroup(of: Void.self) { group in
            for (index, edit) in edits.enumerated() {
                group.addTask { try? (index.isMultiple(of: 2) ? first : second).write(edit) }
            }
        }
        #expect(edits.contains(try ProjectFile.load(package: url)))
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(names == ["media", "project.json"])
    }

    @Test func keepsWritingToTheOpenedPackageAfterItIsRenamed() throws {
        let (url, project) = try makePackage()
        let opened = try EditorPackage.open(url)
        let renamed = folder.appendingPathComponent("Renamed.clipcut")
        try FileManager.default.moveItem(at: url, to: renamed)
        // Something new at the old path must not receive the edits.
        let (impostor, original) = try makePackage()
        #expect(impostor == url)

        let edited = try project.applying(.setPadding(0))
        try opened.package.write(edited)
        #expect(try ProjectFile.load(package: renamed) == edited)
        #expect(try ProjectFile.load(package: impostor) == original)
    }

    #if canImport(Darwin)
        @Test func knowsWhereThePackageIsAfterARename() throws {
            let (url, _) = try makePackage()
            let package = try EditorPackage.open(url).package
            let renamed = folder.appendingPathComponent("Renamed.clipcut")
            try FileManager.default.moveItem(at: url, to: renamed)
            #expect(package.currentURL.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)
            #expect(package.name == "Renamed")
        }
    #endif

    @Test(.enabled(if: geteuid() != 0, "root can write to a read-only folder"))
    func reportsAWriteThatFails() throws {
        let (url, project) = try makePackage()
        let opened = try EditorPackage.open(url)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        #expect(throws: EditorPackage.WriteError.self) { try opened.package.write(project) }
    }

    @Test func namesTheFolderThePackageIsIn() throws {
        let home = URL(fileURLWithPath: "/Users/someone")
        let package = home.appendingPathComponent("Movies/ClipCut/Recording.clipcut")
        #expect(EditorPackage.folderName(of: package, home: home) == "~/Movies/ClipCut")
        let other = URL(fileURLWithPath: "/Volumes/Work/Recording.clipcut")
        #expect(EditorPackage.folderName(of: other, home: home) == "/Volumes/Work")
        let lookalike = URL(fileURLWithPath: "/Users/someone-else/Recording.clipcut")
        #expect(EditorPackage.folderName(of: lookalike, home: home) == "/Users/someone-else")
    }
}

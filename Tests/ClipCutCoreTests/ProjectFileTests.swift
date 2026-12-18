import Foundation
import Testing

@testable import ClipCutCore

@Suite struct ProjectFileTests {
    func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func fixtureObject() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: fixture("project-v1")) as? [String: Any])
    }

    @Test func version1FixtureStillOpens() throws {
        let project = try ProjectFile.decode(fixture("project-v1"))
        #expect(project.formatVersion == 1)
        #expect(project.recording.pixelWidth == 3024)
        #expect(project.timeline.trim == TimeRange(start: .seconds(1), end: .seconds(28)))
        #expect(project.timeline.outputDuration == .seconds(24.5))
        #expect(
            project.style.background
                == .linearGradient(from: RGBAColor(hex: "#0E3B43")!, to: RGBAColor(hex: "#F2C14E")!, angle: 135))
        #expect(project.zoom.regions.first?.focus == NormalizedPoint(x: 0.25, y: 0.4))
    }

    @Test func encodingRoundTrips() throws {
        let project = try ProjectFile.decode(fixture("project-v1"))
        let encoded = try ProjectFile.encode(project)
        #expect(try ProjectFile.decode(encoded) == project)
        #expect(try ProjectFile.encode(ProjectFile.decode(encoded)) == encoded)
    }

    @Test func newerVersionsAreRefused() throws {
        var object = try fixtureObject()
        object["formatVersion"] = 2
        #expect(throws: ProjectFileError.newerVersion(2)) { try ProjectFile.decode(json(object)) }
    }

    @Test func versionZeroIsRefused() throws {
        var object = try fixtureObject()
        object["formatVersion"] = 0
        #expect(throws: ProjectFileError.unsupportedVersion(0)) { try ProjectFile.decode(json(object)) }
    }

    @Test func oversizedFilesAreRefusedBeforeParsing() {
        let data = Data(repeating: 0x20, count: ProjectFile.maxSize + 1)
        #expect(throws: ProjectFileError.tooLarge(bytes: ProjectFile.maxSize + 1)) { try ProjectFile.decode(data) }
    }

    @Test func malformedInputGivesAReadableError() throws {
        #expect(throws: ProjectFileError.malformed("not valid JSON")) { try ProjectFile.decode(Data("{".utf8)) }
        #expect(throws: ProjectFileError.malformed("the top level must be an object")) {
            try ProjectFile.decode(Data("[]".utf8))
        }
        var object = try fixtureObject()
        var recording = try #require(object["recording"] as? [String: Any])
        recording.removeValue(forKey: "video")
        object["recording"] = recording
        #expect(throws: ProjectFileError.malformed("recording.video is missing")) {
            try ProjectFile.decode(json(object))
        }
    }

    @Test func invalidValuesAreReported() throws {
        var object = try fixtureObject()
        var style = try #require(object["style"] as? [String: Any])
        style["padding"] = 2
        object["style"] = style
        #expect(throws: ProjectFileError.invalid([ProjectIssue("style.padding", "must be between 0.0 and 0.4")])) {
            try ProjectFile.decode(json(object))
        }
    }

    @Test(arguments: [
        ("media/screen.mov", true),
        ("events.jsonl", true),
        ("", false),
        ("/etc/passwd", false),
        ("~/screen.mov", false),
        ("../screen.mov", false),
        ("media/../../screen.mov", false),
        ("media//screen.mov", false),
        ("./screen.mov", false),
        ("media\\screen.mov", false),
        ("media/screen\n.mov", false),
        (String(repeating: "a", count: 256), false),
    ])
    func packagePaths(path: String, isSafe: Bool) {
        #expect(PackagePath.isSafe(path) == isSafe)
    }

    @Test func resolveRefusesSymlinksThatLeaveThePackage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        let package = root.appendingPathComponent("demo.clipcut")
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(
            at: package.appendingPathComponent("media"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(
            at: package.appendingPathComponent("escape"), withDestinationURL: outside)

        #expect(try ProjectFile.resolve("media/screen.mov", in: package).lastPathComponent == "screen.mov")
        #expect(throws: ProjectFileError.pathEscapesPackage("escape/screen.mov")) {
            try ProjectFile.resolve("escape/screen.mov", in: package)
        }
    }

    @Test func saveAndLoadUseThePackageFolder() throws {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(
            "clipcut-\(UUID().uuidString).clipcut")
        defer { try? FileManager.default.removeItem(at: package) }
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(12)
        )
        try ProjectFile.save(project, package: package)
        let loaded = try ProjectFile.load(package: package)
        #expect(loaded == project)
    }

    @Test func colours() {
        #expect(RGBAColor(hex: "#0E3B43") == RGBAColor(red: 0x0E, green: 0x3B, blue: 0x43))
        #expect(RGBAColor(hex: "#0E3B4380")?.alpha == 0x80)
        #expect(RGBAColor(hex: "#0E3B43")?.hex == "#0E3B43")
        #expect(RGBAColor(hex: "#0E3B4380")?.hex == "#0E3B4380")
        #expect(RGBAColor(hex: "0E3B43") == nil)
        #expect(RGBAColor(hex: "#0E3B4") == nil)
        #expect(RGBAColor(hex: "#+E3B43") == nil)
    }

    @Test func mediaTimeIsWrittenAsAnInteger() throws {
        let data = try JSONEncoder().encode([MediaTime.seconds(1.5)])
        #expect(String(decoding: data, as: UTF8.self) == "[1500000000]")
        #expect(MediaTime.seconds(1.5).description == "1.500s")
        #expect(MediaTime.milliseconds(-250).description == "-0.250s")
    }

    @Test func mediaTimeRefusesValuesItCannotHold() {
        #expect(MediaTime(seconds: .nan) == nil)
        #expect(MediaTime(seconds: .infinity) == nil)
        #expect(MediaTime(seconds: 1e10) == nil)
        #expect(MediaTime(seconds: -1e10) == nil)
        #expect(MediaTime(seconds: 9_000_000_000)?.nanoseconds == 9_000_000_000_000_000_000)
    }

    @Test func linkedProjectFileIsRefused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        let package = root.appendingPathComponent("demo.clipcut")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try fixture("project-v1").write(to: root.appendingPathComponent("elsewhere.json"))
        try FileManager.default.createSymbolicLink(
            at: package.appendingPathComponent("project.json"),
            withDestinationURL: root.appendingPathComponent("elsewhere.json"))

        #expect(throws: ProjectFileError.unreadable(BoundedFileError.notARegularFile.description)) {
            try ProjectFile.load(package: package)
        }
    }

    @Test func oversizedProjectFileIsRefusedWithoutReadingIt() throws {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: package) }
        let url = package.appendingPathComponent("project.json")
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ProjectFile.maxSize) + 1)
        try handle.close()

        #expect(throws: ProjectFileError.tooLarge(bytes: ProjectFile.maxSize + 1)) {
            try ProjectFile.load(package: package)
        }
    }

    @Test func errorsDoNotQuoteInput() throws {
        var object = try fixtureObject()
        var style = try #require(object["style"] as? [String: Any])
        style["background"] = ["kind": "solid", "color": "\u{1B}]0;title\u{07}"]
        object["style"] = style
        #expect(throws: ProjectFileError.malformed("style.background.color has an invalid value")) {
            try ProjectFile.decode(json(object))
        }
    }
}

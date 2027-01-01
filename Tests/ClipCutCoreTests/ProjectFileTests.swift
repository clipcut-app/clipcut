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

    func fixtureObject(_ name: String = "project-v4") throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
    }

    @Test(arguments: ["project-v1", "project-v2", "project-v3", "project-v4", "project-v4-zooms"])
    func fixturesStillOpen(_ name: String) throws {
        let project = try ProjectFile.decode(fixture(name))
        #expect(project.formatVersion == Project.currentFormatVersion)
        #expect(project.recording.pixelWidth == 3024)
        #expect(project.timeline.trim == TimeRange(start: .seconds(1), end: .seconds(28)))
        #expect(project.timeline.outputDuration == .seconds(24.5))
        #expect(
            project.style.background
                == .linearGradient(from: RGBAColor(hex: "#0E3B43")!, to: RGBAColor(hex: "#F2C14E")!, angle: 135))
        #expect(project.zoom.regions.first?.focus == NormalizedPoint(x: 0.25, y: 0.4))
        #expect(abs(project.style.cornerRadius - 0.024) < 1e-12)
    }

    @Test func version1CornerRadiusIsMeasuredAgainstTheFrame() throws {
        // 0.03 of the recording, inside padding of 0.1 on each side, is 0.024 of the frame.
        let project = try ProjectFile.decode(fixture("project-v1"))
        #expect(abs(project.style.cornerRadius - 0.03 * 0.8) < 1e-12)

        var object = try fixtureObject("project-v1")
        var style = try #require(object["style"] as? [String: Any])
        style["padding"] = 0
        style["cornerRadius"] = 0.25
        object["style"] = style
        #expect(try ProjectFile.decode(json(object)).style.cornerRadius == Style.cornerRadiusRange.upperBound)

        // The radius is converted with the old padding, then padding is capped.
        style["padding"] = 0.4
        style["cornerRadius"] = 0.1
        object["style"] = style
        let capped = try ProjectFile.decode(json(object)).style
        #expect(capped.padding == Style.paddingRange.upperBound)
        #expect(abs(capped.cornerRadius - 0.1 * 0.2) < 1e-12)
    }

    @Test func version1MigrationLeavesMalformedStylesToValidation() throws {
        var object = try fixtureObject("project-v1")
        var style = try #require(object["style"] as? [String: Any])
        style["cornerRadius"] = "round"
        object["style"] = style
        #expect(throws: ProjectFileError.self) { try ProjectFile.decode(json(object)) }

        style["cornerRadius"] = 0.01
        style["padding"] = 0.9
        object["style"] = style
        #expect(throws: ProjectFileError.self) { try ProjectFile.decode(json(object)) }

        // Version 1 refused these, so the migration must not quietly bring them into range.
        for radius in [-1.0, 0.26, 7] {
            style["padding"] = 0.1
            style["cornerRadius"] = radius
            object["style"] = style
            #expect(throws: ProjectFileError.self) { try ProjectFile.decode(json(object)) }
        }
    }

    /// Numbers a parser may refuse, round to zero, or read as out of range. The step
    /// from version 1 works with values nobody has checked yet, so whatever the platform's
    /// parser makes of them, the file must be refused or open with values in range.
    @Test(arguments: ["1e999", "-1e999", "-123123e100000", "123e-10000000", "1234567890123456789012345678901234567890"])
    func version1FilesWithExtremeNumbersAreRefusedOrInRange(_ number: String) throws {
        let text = try #require(String(data: fixture("project-v1"), encoding: .utf8))
        for place in ["padding", "unknown"] {
            let edited =
                place == "padding"
                ? text.replacingOccurrences(of: #""padding" : 0.1"#, with: #""padding" : "# + number)
                : text.replacingOccurrences(of: #""shadow" : 0.6"#, with: #""shadow" : 0.6, "unknown" : "# + number)
            #expect(edited != text)
            do {
                let style = try ProjectFile.decode(Data(edited.utf8)).style
                #expect(Style.paddingRange.contains(style.padding), "\(place) \(number)")
                #expect(Style.cornerRadiusRange.contains(style.cornerRadius), "\(place) \(number)")
            } catch {
                // Refused: also fine.
            }
        }
    }

    /// A step works on a project that is not validated yet.
    @Test(arguments: [
        (Double.infinity, 0.03), (-Double.infinity, 0.03), (0.1, Double.infinity), (0.1, -1), (0.41, 0.03),
    ])
    func version1MigrationLeavesStylesVersion1RefusedUnchanged(padding: Double, cornerRadius: Double) throws {
        var project = try ProjectFile.decode(fixture("project-v1"))
        project.style.padding = padding
        project.style.cornerRadius = cornerRadius
        let before = project
        ProjectMigration.version1To2(&project)
        #expect(project == before)
    }

    @Test func notANumberInAVersion1StyleIsStillRefusedAfterMigration() throws {
        for keyPath in [\Style.padding, \Style.cornerRadius] {
            var project = try ProjectFile.decode(fixture("project-v1"))
            project.style[keyPath: keyPath] = .nan
            ProjectMigration.version1To2(&project)
            #expect(project.style[keyPath: keyPath].isNaN)
            #expect(!project.validate().isEmpty)
        }
    }

    @Test func everyOlderVersionHasAStep() {
        #expect(Set(ProjectMigration.steps.keys) == Set(1..<Project.currentFormatVersion))
    }

    /// A migration changes only what its version changed.
    @Test func migrationKeepsEverythingElseInTheProject() throws {
        let old = try ProjectFile.decode(fixture("project-v1"))
        var current = try ProjectFile.decode(fixture("project-v4"))
        #expect(current.timeline.splits.map(\.id) == ["split-1", "split-2"])
        current.timeline.splits = []
        #expect(try ProjectFile.decode(fixture("project-v3")) == current)
        #expect(current.recording.pixelsPerPoint == 1.5)
        current.recording.pixelsPerPoint = nil
        #expect(try ProjectFile.decode(fixture("project-v2")) == current)
        #expect(abs(old.style.cornerRadius - current.style.cornerRadius) < 1e-12)
        current.style.cornerRadius = old.style.cornerRadius
        #expect(old == current)
    }

    /// Files of version 4 from before zooms could be added have only zooms planned from clicks.
    @Test func addedZoomsAreToldFromPlannedOnes() throws {
        #expect(try ProjectFile.decode(fixture("project-v4")).zoom.regions.map(\.isAdded) == [false])
        let project = try ProjectFile.decode(fixture("project-v4-zooms"))
        #expect(project.zoom.regions.map(\.isAdded) == [false, true])
        #expect(try ProjectFile.decode(ProjectFile.encode(project)) == project)
    }

    @Test(arguments: [(1, 2), (2, 1), (1, 99), (99, 1)])
    func aVersionGivenTwiceIsRefusedOrReadAsOne(first: Int, second: Int) throws {
        let text = try #require(String(data: fixture("project-v1"), encoding: .utf8))
        #expect(text.contains(#""formatVersion" : 1"#))
        func file(_ versions: String) -> Data {
            Data(text.replacingOccurrences(of: #""formatVersion" : 1"#, with: versions).utf8)
        }
        let versions = [first, second].map { #""formatVersion" : \#($0)"# }
        // Refused is also fine.
        guard let project = try? ProjectFile.decode(file(versions.joined(separator: ", "))) else { return }
        // Read as a file with only one of the two: versions 1 and 2 keep their style in
        // other units, so a mix would show there.
        let alone = versions.compactMap { try? ProjectFile.decode(file($0)) }
        #expect(alone.contains(project))
    }

    @Test(arguments: ["project-v2", "project-v3", "project-v4"])
    func encodingRoundTrips(_ name: String) throws {
        let project = try ProjectFile.decode(fixture(name))
        let encoded = try ProjectFile.encode(project)
        #expect(try ProjectFile.decode(encoded) == project)
        #expect(try ProjectFile.encode(ProjectFile.decode(encoded)) == encoded)
    }

    /// Some parsers take a fraction of a second, which is not written. The date is cut to the
    /// second when it is read, so saving a project does not change it.
    @Test(arguments: ["2026-12-18T12:00:00.50Z", "2026-12-18T12:00:0.50Z", "1969-12-31T23:59:58.25Z"])
    func aCreationDateWithAFractionIsRefusedOrCutToTheSecond(_ date: String) throws {
        var object = try fixtureObject()
        object["createdAt"] = date
        guard let project = try? ProjectFile.decode(json(object)) else { return }
        #expect(project.createdAt.timeIntervalSince1970.rounded() == project.createdAt.timeIntervalSince1970)
        #expect(try ProjectFile.decode(ProjectFile.encode(project)) == project)
    }

    @Test func newerVersionsAreRefused() throws {
        var object = try fixtureObject()
        let newer = Project.currentFormatVersion + 1
        object["formatVersion"] = newer
        #expect(throws: ProjectFileError.newerVersion(newer)) { try ProjectFile.decode(json(object)) }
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
        let message = "must be between 0 and 0.284 (0 to 128 px)"
        #expect(throws: ProjectFileError.invalid([ProjectIssue("style.padding", message)])) {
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

    @Test func saveRefusesAProjectOverTheLimitAndKeepsTheOldFile() throws {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(
            "clipcut-\(UUID().uuidString).clipcut")
        defer { try? FileManager.default.removeItem(at: package) }
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(12)
        )
        try ProjectFile.save(project, package: package)

        var edited = project
        edited.style.padding = 0.1
        let size = try ProjectFile.encode(edited).count
        #expect(throws: ProjectFileError.tooLarge(bytes: size)) {
            try ProjectFile.save(edited, package: package, maxSize: size - 1)
        }
        #expect(try ProjectFile.load(package: package) == project)
    }

    /// Every ID at its longest, paths of characters JSON escapes, times with the most digits and numbers that
    /// print as long as they can. Each cut and zoom region then takes the same number
    /// of bytes, and so does each split, so small projects give the size with every list at its limit,
    /// without building it.
    @Test func theLargestValidProjectFitsTheLimit() throws {
        #expect(ProjectLimits.maxCuts == ProjectLimits.maxZoomRegions)
        func largest(count: Int, splits: Int = 1) throws -> Int {
            func id(_ prefix: String, _ index: Int) -> String {
                let suffix = String(index)
                let fill = ProjectLimits.maxIDLength - prefix.count - suffix.count
                return prefix + String(repeating: "x", count: fill) + suffix
            }
            func range(_ index: Int) -> TimeRange {
                let start = ProjectLimits.maxDuration.nanoseconds - Int64(index + 1) * 2_000_000_000
                return TimeRange(
                    start: MediaTime(nanoseconds: start), end: MediaTime(nanoseconds: start + 1_000_000_000))
            }
            let long = 1.2345678901234567e-05
            // JSON writes each `"` as two bytes.
            let path = "media/" + String(repeating: "\"", count: ProjectLimits.maxPathLength - 6)
            var project = Project(
                recording: Recording(
                    video: path, events: path, pixelWidth: 16_384, pixelHeight: 16_384,
                    pixelsPerPoint: 1.0000000000000002),
                duration: ProjectLimits.maxDuration,
                style: Style(
                    background: .linearGradient(
                        from: RGBAColor(red: 1, green: 2, blue: 3, alpha: 4), to: RGBAColor(red: 5, green: 6, blue: 7),
                        angle: -1.2345678901234567e-300),
                    padding: long, cornerRadius: long, shadow: long),
                cursor: CursorSettings(scale: 1.0000000000000002, smoothing: long, hideWhenIdle: true))
            project.timeline.cuts = (0..<count).map { Timeline.Cut(id: id("cut-", 10_000 + $0), range: range($0)) }
            project.zoom.regions = (0..<count).map {
                ZoomRegion(
                    id: id("zoom-", 10_000 + $0), range: range($0), scale: 1.0000000000000002,
                    focus: NormalizedPoint(x: long, y: 0.12345678901234568), isAdded: true)
            }
            project.timeline.splits = (0..<splits).map {
                Timeline.Split(id: id("split-", 10_000 + $0), time: range($0).start)
            }
            #expect(project.validate().isEmpty)
            return try ProjectFile.encode(project).count
        }
        let one = try largest(count: 1)
        let perPair = try largest(count: 2) - one
        let perSplit = try largest(count: 1, splits: 2) - one
        let size = one + (ProjectLimits.maxCuts - 1) * perPair + (ProjectLimits.maxSplits - 1) * perSplit
        #expect(size <= ProjectFile.maxSize)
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

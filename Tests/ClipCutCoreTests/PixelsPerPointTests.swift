import Foundation
import Testing

@testable import ClipCutCore

@Suite struct PixelsPerPointTests {
    func project(_ pixelsPerPoint: Double?) -> Project {
        Project(
            recording: Recording(
                video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080, pixelsPerPoint: pixelsPerPoint),
            duration: .seconds(20))
    }

    /// A project file with `value` written as it stands, or without the key.
    func file(_ value: String?) throws -> Data {
        let text = String(decoding: try ProjectFile.encode(project(3)), as: UTF8.self)
        let edited = text.replacingOccurrences(
            of: #","pixelsPerPoint":3"#, with: value.map { #","pixelsPerPoint":\#($0)"# } ?? "")
        #expect(edited != text || value == "3")
        return Data(edited.utf8)
    }

    @Test(arguments: [1, 1.5, 2, 3, 4])
    func aValueIsKeptThroughASaveAndLoad(_ value: Double) throws {
        let saved = project(value)
        let loaded = try ProjectFile.decode(ProjectFile.encode(saved))
        #expect(loaded == saved)
        #expect(loaded.recording.pixelsPerPoint == value)
        #expect(loaded.recording.assumedPixelsPerPoint == value)
    }

    @Test func aProjectWithoutTheValueOpensAndReadsAsTwo() throws {
        for data in [try file(nil), try file("null")] {
            let recording = try ProjectFile.decode(data).recording
            #expect(recording.pixelsPerPoint == nil)
            #expect(recording.assumedPixelsPerPoint == 2)
        }
    }

    /// Saving must not turn "not known" into a 2 that looks measured.
    @Test func anUnknownValueIsNotWritten() throws {
        let text = String(decoding: try ProjectFile.encode(project(nil)), as: UTF8.self)
        #expect(!text.contains("pixelsPerPoint"))
    }

    /// The value only sizes the cursor, so a bad one must not keep a recording from opening.
    @Test(arguments: ["0", "-2", "0.99", "4.01", "1e300", #""2""#, "true", "[2]", "{}"])
    func anImpossibleValueInAFileIsUnknown(_ value: String) throws {
        let project = try ProjectFile.decode(file(value))
        #expect(project.recording.pixelsPerPoint == nil)
        #expect(project.recording.assumedPixelsPerPoint == 2)
        #expect(project.recording.pixelWidth == 1920)
    }

    /// Only the value itself is forgiven.
    @Test func otherFaultsInTheRecordingAreStillRefused() throws {
        let text = String(decoding: try file("9"), as: UTF8.self)
        let edited = text.replacingOccurrences(of: #""pixelWidth":1920"#, with: #""pixelWidth":"wide""#)
        #expect(throws: ProjectFileError.malformed("recording.pixelWidth has the wrong type")) {
            try ProjectFile.decode(Data(edited.utf8))
        }
    }

    /// Capture passes on what the system reports, and a recording must be saved whatever that is.
    @Test(arguments: [0, -1, 0.99, 4.01, Double.nan, Double.infinity, -Double.infinity])
    func aRecordingMadeWithAnImpossibleValueHasNone(_ value: Double) {
        #expect(project(value).recording.pixelsPerPoint == nil)
        #expect(project(value).validate().isEmpty)
    }

    @Test(arguments: [0, 0.99, 4.01, Double.nan, Double.infinity])
    func anImpossibleValueSetLaterIsRefusedByValidation(_ value: Double) {
        var project = project(2)
        project.recording.pixelsPerPoint = value
        #expect(project.validate() == [ProjectIssue("recording.pixelsPerPoint", "must be between 1 and 4")])
        #expect(project.recording.assumedPixelsPerPoint == 2)
    }

    /// Versions 1 and 2 had no such key and ignored it, whatever it held.
    @Test(arguments: [1, 2])
    func olderVersionsHaveNoValue(_ version: Int) throws {
        let text = String(decoding: try file("3"), as: UTF8.self)
        let edited = text.replacingOccurrences(
            of: #""formatVersion":\#(Project.currentFormatVersion)"#, with: #""formatVersion":\#(version)"#)
        #expect(edited != text)
        #expect(try ProjectFile.decode(Data(edited.utf8)).recording.pixelsPerPoint == nil)
    }
}

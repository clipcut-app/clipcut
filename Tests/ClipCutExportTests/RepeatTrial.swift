import ClipCutCore
import Foundation
import Testing

@testable import ClipCutExport

/// TEMPORARY: exports many times beside the whole suite, to catch an unreadable first frame.
extension ExporterTests {
    @Test(arguments: 0..<150) func trialRepeatedExport(_ round: Int) async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 20, rate: 30)
            recording.project.style = Style(padding: 0, cornerRadius: 0, shadow: 0)
            recording.project.timeline.trim = TimeRange(start: .milliseconds(200), end: .milliseconds(600))
            let movies = try destination(in: folder)
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "round")
            let exported = try await open(result.url)
            await expectNumbers(Array(6..<18), in: exported, at: result.url, from: recording)
        }
    }

    /// Shows that the evidence is printed, by asking for the wrong numbers.
    @Test func trialEvidence() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 6, rate: 30)
            recording.project.style = Style(padding: 0, cornerRadius: 0, shadow: 0)
            let movies = try destination(in: folder)
            let result = try await Exporter.export(
                recording.project, in: recording.package, toFolder: movies, name: "round")
            let exported = try await open(result.url)
            await withKnownIssue { await expectNumbers([99], in: exported, at: result.url, from: recording) }
        }
    }
}

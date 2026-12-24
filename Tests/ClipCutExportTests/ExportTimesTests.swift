import ClipCutCore
import Foundation
import OSLog
import Testing

@testable import ClipCutExport

struct ExportTimesTests {
    @Test func theStepsAreAddedUpAndNamedInOrder() {
        let times = ExportTimes()
        times.add(.reading, .milliseconds(1200))
        times.add(.reading, .milliseconds(50))
        times.add(.drawing, .seconds(61))
        times.addGPU(seconds: 0.5)
        times.addGPU(seconds: 0.25)
        // A frame that Metal did not time.
        times.addGPU(seconds: -1)
        times.addWait(since: ContinuousClock.now - .milliseconds(1))
        times.addWait(since: .now)
        times.add(.moving, .microseconds(9900))

        // The waits are measured, so their time is not known here.
        let line = times.description
        #expect(line.hasPrefix("preparing 0.00, reading 1.25, drawing 61.00 (GPU 0.75), checking 0.00, waiting "))
        #expect(line.hasSuffix(" (2 frames), encoding 0.00, finishing 0.00, moving 0.01"))
    }

    @Test func theLineHasSizesAndCountsAndNoNames() {
        let result = ExportResult(
            url: URL(fileURLWithPath: "/Users/someone/Movies/Secret plan.mp4"), fileName: "Secret plan.mp4",
            width: 1920, height: 1080, framesPerSecond: 60, frameCount: 5400, duration: .milliseconds(90_000),
            bytes: 1)
        let line = ExportTimes().summary(of: result, recording: (2560, 1440), framesRead: 2100)
        #expect(line.hasPrefix("5400 frames, 1920x1080 at 60 a second, from 2100 frames read, 2560x1440, in "))
        #expect(!line.contains("Secret") && !line.contains("someone"))
    }
}

extension ExporterTests {
    @Test func aSavedVideoLeavesItsTimesInTheLog() async throws {
        try await withTemporaryFolder { folder in
            // A size and a count that no other test exports.
            let recording = try await TestRecording.make(in: folder, frames: 13, rate: 30, width: 332, height: 188)
            let movies = try destination(in: folder)
            let began = Date(timeIntervalSinceNow: -1)
            _ = try await Exporter.export(recording.project, in: recording.package, toFolder: movies, name: "timed")

            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let lines = try store.getEntries(
                at: store.position(date: began),
                matching: NSPredicate(
                    format: "subsystem == %@ AND category == %@", "io.github.clipcut-app.ClipCut", "export")
            ).map(\.composedMessage)
            let line = try #require(lines.first { $0.hasPrefix("13 frames, 332x188 at 30 a second") }, "\(lines)")
            print("An export's times: \(line)")
            // A frame that came back empty is read again, so the number of frames read can be higher.
            #expect(line.contains(" frames read, 332x188, in "))
            #expect(!line.contains("timed") && !line.contains(folder.lastPathComponent))
        }
    }
}

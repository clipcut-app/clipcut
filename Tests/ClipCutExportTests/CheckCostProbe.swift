import ClipCutCore
import Foundation
import Testing

@testable import ClipCutExport

/// Temporary, never merged.
@Suite(.serialized) struct CheckCostProbe {
    @Test(arguments: [(1920, 1080), (3840, 2160)]) func cost(width: Int, height: Int) async throws {
        try await withTemporaryFolder { folder in
            let recording = try await TestRecording.make(in: folder, frames: 90, rate: 30, width: width, height: height)
            let movies = try ExporterTests().destination(in: folder)
            for round in 0..<6 {
                ProbeTimes.checks = round % 2 == 0
                ProbeTimes.all = []
                let start = ContinuousClock.now
                _ = try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "p",
                    settings: ExportSettings(maxWidth: width, maxHeight: height))
                let took = ContinuousClock.now - start
                let parts = (0..<3).map { part in
                    let sorted = ProbeTimes.all.map { $0[part] }.sorted()
                    return "median \(sorted[sorted.count / 2]) p90 \(sorted[sorted.count * 9 / 10])"
                }
                print("PROBE \(width)x\(height) checks \(ProbeTimes.checks) export \(took), ms: mark \(parts[0]) draw \(parts[1]) look \(parts[2])")
            }
        }
    }
}

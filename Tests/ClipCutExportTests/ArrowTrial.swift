import ClipCutCore
import Foundation
import Testing

@testable import ClipCutExport
@testable import ClipCutRender

/// TEMPORARY: how often an arrow or a cursor goes missing, and where.
extension ExporterTests {
    @Test func trialArrows() async throws {
        let first = try await MainActor.run { try CursorBitmap.readSystemArrow() }
        var (reads, different) = (0, 0)
        var failures: [String: Int] = [:]
        let began = ContinuousClock.now
        while ContinuousClock.now - began < .seconds(40) {
            reads += 1
            do {
                let arrow = try await MainActor.run { try CursorBitmap.readSystemArrow() }
                if arrow.pixels != first.pixels { different += 1 }
            } catch {
                failures["\(error)", default: 0] += 1
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        print("TRIAL arrows: \(reads) read, \(different) differ from the first, failures \(failures)")
        print("TRIAL first arrow: \(first.width) x \(first.height), \(first.metrics)")
    }

    @Test func trialCursors() async throws {
        try await withTemporaryFolder { folder in
            var recording = try await TestRecording.make(in: folder, frames: 20, rate: 30)
            recording.project.style = bare
            let movies = try destination(in: folder)
            try InputEventLog.encode([InputEvent(time: .zero, kind: .move(x: 100, y: 80))])
                .write(to: recording.package.appendingPathComponent("pointer.jsonl"))
            var noEvents = recording.project
            noEvents.recording.events = nil
            recording.project.recording.events = "pointer.jsonl"
            let without = try await open(
                Exporter.export(noEvents, in: recording.package, toFolder: movies, name: "without").url)
            let began = ContinuousClock.now
            var (rounds, bad) = (0, 0)
            while ContinuousClock.now - began < .seconds(40) {
                rounds += 1
                let url = try await Exporter.export(
                    recording.project, in: recording.package, toFolder: movies, name: "with"
                ).url
                let with = try await open(url)
                let lacking = with.frames.indices.filter { frame in
                    let (a, b) = (with.frames[frame].pixel(x: 103, y: 90), without.frames[frame].pixel(x: 103, y: 90))
                    return zip(a, b).prefix(3).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } <= 90
                }
                if !lacking.isEmpty {
                    bad += 1
                    print("TRIAL round \(rounds): no cursor in frames \(lacking)")
                    printExportLog()
                }
            }
            print("TRIAL cursors: \(bad) of \(rounds) exports lack one")
        }
    }
}

import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

@Suite struct RecorderEventsTests {
    let recorder = RecorderTests()

    var script: [InputEvent] {
        PointerScript.line(
            from: (10, 20), to: (300, 160), start: .zero, duration: .milliseconds(1000), eventsPerSecond: 60)
            + PointerScript.click(at: (300, 160), time: .milliseconds(1200), hold: .milliseconds(80))
            + [InputEvent(time: .milliseconds(1300), kind: .scroll(dx: 0, dy: -3.5))]
    }

    func source(events: [InputEvent], failure: SyntheticCaptureSource.Failure? = nil) throws -> SyntheticCaptureSource {
        try SyntheticCaptureSource(
            .init(width: 320, height: 180, framesPerSecond: 30, frameCount: 45, pointerEvents: events, failure: failure)
        )
    }

    @Test func writesThePointerEventsBesideTheMovie() async throws {
        try await recorder.withFolder { folder in
            let package = folder.appendingPathComponent("pointer.clipcut")
            let outcome = try await Recorder.record(try source(events: script), to: package, settings: recorder.patient)

            #expect(outcome.project.recording.events == "events.jsonl")
            #expect(outcome.pointerEvents == script.count)
            let project = try ProjectFile.load(package: package)
            #expect(project == outcome.project)
            let file = package.appendingPathComponent("events.jsonl")
            let loaded = try InputEventLog.load(file)
            #expect(loaded == script)
            // Written in the file format, byte for byte.
            let written = try Data(contentsOf: file)
            #expect(try written == InputEventLog.encode(script))
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func noPointerEventsMeansNoEventsFile() async throws {
        try await recorder.withFolder { folder in
            let package = folder.appendingPathComponent("still.clipcut")
            let outcome = try await Recorder.record(try source(events: []), to: package, settings: recorder.patient)
            #expect(outcome.project.recording.events == nil)
            #expect(outcome.pointerEvents == 0)
            #expect(!FileManager.default.fileExists(atPath: package.appendingPathComponent("events.jsonl").path))
        }
    }

    @Test func aRecordingWithNoFrameLeavesNothingBehind() async throws {
        try await recorder.withFolder { folder in
            let package = folder.appendingPathComponent("failed.clipcut")
            let failing = try source(
                events: script,
                failure: .init(afterFrames: 0, error: .sourceUnavailable("the display is not connected")))
            await #expect(throws: RecordingError.capture(.sourceUnavailable("the display is not connected"))) {
                _ = try await Recorder.record(failing, to: package, settings: recorder.patient)
            }
            #expect(!FileManager.default.fileExists(atPath: package.path))
        }
    }
}

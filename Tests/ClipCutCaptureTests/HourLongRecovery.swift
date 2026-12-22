import AVFoundation
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

/// Throwaway: how long an hour-long recording takes to look at and to recover.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLIPCUT_HOUR"] != nil)) struct HourLongRecovery {
    @Test(.timeLimit(.minutes(15))) func time() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hour-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let live = folder.appendingPathComponent("live.clipcut")
        let cut = folder.appendingPathComponent("cut.clipcut")
        let moves = (0..<216_000).map { index in
            InputEvent(
                time: MediaTime(nanoseconds: Int64(index) * 16_666_667),
                kind: .move(x: Double(index % 300), y: Double(index % 170)))
        }
        let source = try SyntheticCaptureSource(
            .init(
                width: 320, height: 180, framesPerSecond: 20, frameCount: nil, pointerEvents: moves,
                pacing: .immediate))
        let began = ContinuousClock.now
        let recording = Task {
            try await Recorder.record(source, to: live, settings: .init(dropsFramesWhenBusy: false))
        }
        let movie = live.appendingPathComponent("media/screen.mov")
        var length = 0.0
        while length < 3600, began.duration(to: .now) < .seconds(240) {
            try await Task.sleep(for: .seconds(5))
            length = (try? await AVURLAsset(url: movie).load(.duration).seconds) ?? 0
        }
        try FileManager.default.copyItem(at: live, to: cut)
        await source.stop()
        _ = try? await recording.value
        print("HOUR made \(length) s of recording in \(began.duration(to: .now))")
        let copy = cut.appendingPathComponent("media/screen.mov")
        for round in 1...3 {
            var start = ContinuousClock.now
            let asset = AVURLAsset(url: copy, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            _ = try await track.load(.isSelfContained, .naturalSize)
            let seconds = try await asset.load(.duration).seconds
            print("HOUR length \(round): \(start.duration(to: .now)) for \(seconds) s")
            start = .now
            let project = try await RecordingRecovery.recover(cut)
            print("HOUR recovery \(round): \(start.duration(to: .now)), \(project.recording.events ?? "no events")")
            try FileManager.default.removeItem(at: cut.appendingPathComponent("project.json"))
        }
    }
}

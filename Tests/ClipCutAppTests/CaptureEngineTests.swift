import ClipCutCapture
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@Suite(.timeLimit(.minutes(1))) @MainActor struct CaptureEngineTests {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "CaptureEngineTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    func engine(
        _ configuration: SyntheticCaptureSource.Configuration = .init(
            width: 320, height: 200, framesPerSecond: 30, pacing: .realTime)
    ) -> CaptureEngine {
        CaptureEngine(folder: folder) { _ throws(CaptureError) in try SyntheticCaptureSource(configuration) }
    }

    @Test func namesPackagesAsMacOSNamesScreenshots() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_797_700_864)  // 2026-12-19 17:21:04 UTC
        #expect(CaptureEngine.packageName(at: date, calendar: calendar) == "ClipCut 2026-12-19 at 17.21.04.clipcut")
    }

    @Test func recordsADisplayIntoANewPackage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(mode: .display, display: 1, area: nil))
        try await Task.sleep(for: .milliseconds(300))
        #expect(await engine.stop())
        let package = try #require(engine.package)
        #expect(package.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "project.json").path))
        #expect(!engine.isRecording)
    }

    @Test func discardRemovesThePackage() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = engine()
        #expect(await engine.start(mode: .display, display: 1, area: nil))
        let package = try #require(engine.package)
        try await Task.sleep(for: .milliseconds(200))
        await engine.discard()
        #expect(!FileManager.default.fileExists(atPath: package.path))
        #expect(!engine.isRecording)
    }

    @Test func aDiscardWhileStartingEndsTheRecordingAndLeavesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = try SyntheticCaptureSource(.init(width: 320, height: 200, framesPerSecond: 30, pacing: .realTime))
        let engine = CaptureEngine(folder: folder) { _ in SlowStart(inner: inner) }
        let started = Task { await engine.start(mode: .display, display: 1, area: nil) }
        while !engine.isRecording { await Task.yield() }
        await engine.discard()
        #expect(await started.value == false)
        #expect(!engine.isRecording)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test func aSourceThatFailsToStartReportsFalse() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = CaptureEngine(folder: folder) { _ throws(CaptureError) in throw .permissionDenied }
        #expect(await engine.start(mode: .display, display: 1, area: nil) == false)
        #expect(!engine.isRecording)
    }

    @Test func windowAndAreaWaitForTheirSources() async {
        let engine = engine()
        #expect(await engine.start(mode: .window, display: 1, area: nil) == false)
        #expect(await engine.start(mode: .area, display: 1, area: CGRect(x: 0, y: 0, width: 100, height: 100)) == false)
    }
}

/// A source whose start takes a moment, as ScreenCaptureKit's does.
private struct SlowStart: CaptureSource {
    let inner: SyntheticCaptureSource

    func start() async throws(CaptureError) -> SyntheticCaptureSource.Samples {
        try? await Task.sleep(for: .milliseconds(200))
        return try await inner.start()
    }

    func stop() async { await inner.stop() }
}

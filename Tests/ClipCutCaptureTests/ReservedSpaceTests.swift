import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// The space a recording holds back for its project, for a disk that fills up meanwhile.
@Suite(.movieTurn) struct ReservedSpaceTests {
    func withPackage(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appending(path: "Test.clipcut"))
    }

    @Test func isHeldUnderNoNameUntilItIsFreed() async throws {
        try await withPackage { package in
            let folder = try PackageFolder(creatingAt: package)
            defer { folder.endWriting() }
            let reserve = ReservedSpace()
            reserve.fill(in: folder)
            #expect(reserve.held >= ReservedSpace.size)
            #expect(try FileManager.default.contentsOfDirectory(atPath: package.path) == ["media"])
            reserve.free()
            #expect(reserve.held == 0)
        }
    }

    /// The recording can end before its reserve has been taken.
    @Test func isNotTakenOnceItWasFreed() async throws {
        try await withPackage { package in
            let folder = try PackageFolder(creatingAt: package)
            defer { folder.endWriting() }
            let reserve = ReservedSpace()
            reserve.free()
            reserve.fill(in: folder)
            #expect(reserve.held == 0)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aRecordingHoldsItUntilItFinishesItsMovie() async throws {
        try await withPackage { package in
            let reserve = ReservedSpace()
            let atTheFinish = Atomic(-1)
            var watched = Recorder.Settings(dropsFramesWhenBusy: false)
            watched.makeReserve = { reserve }
            watched.whenMovieFinishes = { atTheFinish.store(reserve.held, ordering: .sequentiallyConsistent) }
            let settings = watched
            let source = try SyntheticCaptureSource(
                .init(width: 320, height: 180, framesPerSecond: 30, pacing: .realTime))
            async let ended = Recorder.record(source, to: package, settings: settings)
            while reserve.held == 0 { try await Task.sleep(for: .milliseconds(20)) }
            // Long enough for a frame, without which there is no movie to finish.
            try await Task.sleep(for: .milliseconds(300))
            await source.stop()
            _ = try await ended
            let held = atTheFinish.load(ordering: .sequentiallyConsistent)
            #expect(held == 0)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == ["media", "project.json"])
        }
    }
}

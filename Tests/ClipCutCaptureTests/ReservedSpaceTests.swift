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

    /// Waits until `done`, for at most 20 seconds. A time limit on the test would count its
    /// wait for a turn as well, which can be longer than the test itself.
    func wait(until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while !done() {
            try #require(ContinuousClock.now < end, "waited for 20 seconds")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func isHeldUnderNoNameUntilItIsFreed() async throws {
        try await withPackage { package in
            let folder = try PackageFolder(creatingAt: package)
            defer { folder.endWriting() }
            let reserve = ReservedSpace()
            reserve.make(in: folder)
            reserve.fill()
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
            let early = ReservedSpace()
            early.free()
            early.make(in: folder)
            early.fill()
            #expect(early.held == 0)
            let late = ReservedSpace()
            late.make(in: folder)
            late.free()
            late.fill()
            #expect(late.held == 0)
        }
    }

    /// A disk that is spinning up, or has stopped answering, can take any time to store it.
    @Test func aRecordingEndsWithoutWaitingForTheDiskToTakeIt() async throws {
        try await withPackage { package in
            let disk = SlowDisk()
            defer { disk.answer.signal() }
            let reserve = ReservedSpace(whenWritten: { disk.store($0) })
            var slow = Recorder.Settings(dropsFramesWhenBusy: false)
            slow.makeReserve = { reserve }
            slow.maxDuration = .milliseconds(500)
            let settings = slow
            let stops = Atomic(0)
            let source = CountingStops(
                try SyntheticCaptureSource(.init(width: 320, height: 180, framesPerSecond: 30, pacing: .realTime))
            ) { stops.add(1, ordering: .sequentiallyConsistent) }
            // Ends by itself, at the longest it may be, and has to stop its source then.
            let recording = Task { try await Recorder.record(source, to: package, settings: settings) }
            let ended = await Limited.run(for: .seconds(20)) { await recording.result }
            #expect(ended != nil, "the recording waits for the disk")
            #expect(stops.load(ordering: .sequentiallyConsistent) > 0)
            _ = try ended?.get()
            #expect(reserve.held == 0)
            #expect(disk.hasFile)

            // Once the disk answers the file goes, although nobody asks for it any more.
            disk.answer.signal()
            try await wait { !disk.hasFile }
        }
    }

    struct CountingStops: CaptureSource {
        let inner: SyntheticCaptureSource
        let stopped: @Sendable () -> Void

        init(_ inner: SyntheticCaptureSource, stopped: @escaping @Sendable () -> Void) {
            self.inner = inner
            self.stopped = stopped
        }

        func start() async throws(CaptureError) -> SyntheticCaptureSource.Samples { try await inner.start() }

        func stop() async {
            stopped()
            await inner.stop()
        }
    }

    /// Holds up whoever stores the file until it is told to answer.
    final class SlowDisk: Sendable {
        let answer = DispatchSemaphore(value: 0)
        private let stored = Mutex<(descriptor: Int32, file: UInt64)?>(nil)

        /// Whether the file is still open. Another file can have its descriptor by now.
        var hasFile: Bool {
            stored.withLock { stored in
                var info = stat()
                guard let stored, fstat(stored.descriptor, &info) == 0 else { return false }
                return UInt64(info.st_ino) == stored.file
            }
        }

        func store(_ descriptor: Int32) {
            var info = stat()
            fstat(descriptor, &info)
            stored.withLock { $0 = (descriptor, UInt64(info.st_ino)) }
            answer.wait()
        }
    }

    @Test func aRecordingHoldsItUntilItsMovieIsFinished() async throws {
        try await withPackage { package in
            let reserve = ReservedSpace()
            let atTheFinish = Atomic(-1)
            var watched = Recorder.Settings(dropsFramesWhenBusy: false)
            watched.makeReserve = { reserve }
            watched.whenMovieFinishes = { atTheFinish.store(reserve.held, ordering: .sequentiallyConsistent) }
            let settings = watched
            let source = try SyntheticCaptureSource(
                .init(width: 320, height: 180, framesPerSecond: 30, pacing: .realTime))
            let recording = Task { try await Recorder.record(source, to: package, settings: settings) }
            defer { recording.cancel() }
            try await wait { reserve.held > 0 }
            // Long enough for a frame, without which there is no movie to finish.
            try await Task.sleep(for: .milliseconds(300))
            await source.stop()
            let ended = await Limited.run(for: .seconds(20)) { await recording.result }
            _ = try #require(ended, "the recording did not end").get()
            let held = atTheFinish.load(ordering: .sequentiallyConsistent)
            #expect(held >= ReservedSpace.size)
            #expect(reserve.held == 0)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == ["media", "project.json"])
        }
    }
}

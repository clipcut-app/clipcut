import AppKit
import ClipCutCore
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct OldTimingTests {
    @Test func oldStop() async throws {
        // No frame count, so the samples can only end because of stop().
        var settings = SyntheticCaptureSourceTests().configuration(frames: nil, framesPerSecond: 1)
        settings.pacing = .realTime
        let source = try SyntheticCaptureSource(settings)
        let clock = ContinuousClock()
        // Taken before start(), so it can only make the frame bound below looser.
        let startedAt = clock.now
        let (firstFrame, received) = AsyncStream.makeStream(of: Void.self)
        let consumer = Task {
            // If frame 0 never comes, the wait below ends and the checks fail.
            defer { received.finish() }
            var times: [MediaTime] = []
            for try await sample in try await source.start() {
                guard case .frame(let frame) = sample else { continue }
                times.append(frame.time)
                if times.count == 1 { received.yield() }
            }
            return (times, clock.now)
        }
        // Stop while the consumer waits a second for frame 1.
        for await _ in firstFrame { break }
        try await Task.sleep(for: .milliseconds(20))
        let stoppedAt = clock.now
        await source.stop()
        let (times, endedAt) = try await consumer.value
        #expect(times.first == .zero)
        #expect(endedAt - stoppedAt < .milliseconds(500))
        // No frame that falls due after the stop may arrive. Bound by when frames fall due, not
        // by a count: other tests can hold this task back past frame 1 on a busy machine.
        let dueBy = stoppedAt - startedAt + SyntheticCaptureSource.stopCheckInterval
        let late = times.filter { .nanoseconds($0.nanoseconds) > dueBy }
        #expect(late.isEmpty, "frames due after the stop: \(late)")
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func oldRead() async throws {
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        for _ in 0..<40 where DisplayCaptureSource.windowBounds(window) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let clock = ContinuousClock()
        let calls = 200
        let took = clock.measure {
            for _ in 0..<calls { _ = DisplayCaptureSource.windowState(window) }
        }
        print("QA window state: \(took / calls) per window server read")
        // The pointer listener asks every few milliseconds, but reads at most ten times a second.
        let placement = WindowPlacement(window: window, width: 512, height: 512)
        let first = placement.current(now: 1_000_000_000)
        await marker.close()
        #expect(placement.current(now: 1_050_000_000) == first, "read again within 100 ms")
        // The window server drops a closed window from its list a little later, slower under
        // ThreadSanitizer.
        for _ in 0..<40 where DisplayCaptureSource.windowBounds(window) != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(placement.current(now: 1_200_000_000) == .nothingShown, "read again after 100 ms: closed")
        #expect(took / calls < .milliseconds(2))
    }

    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func oldListen() async throws {
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = Mutex<[InputEvent]>([])
        let listener = PointerListener.start(mapping: PointerListenerTests.everywhere, interval: .milliseconds(16), clock: clock) {
            event in heard.withLock { $0.append(event) }
        }
        try await Task.sleep(for: .milliseconds(300))
        listener.stop()
        let first = try #require(heard.withLock { $0.first })
        #expect(first.time == .zero)
        if case .move = first.kind {} else { Issue.record("the first event is \(first)") }
        #expect(first.isValid)
        // A read under way at the stop may still finish; after it, nothing comes.
        try await Task.sleep(for: .milliseconds(50))
        let count = heard.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(100))
        #expect(heard.withLock { $0.count } == count)
    }

}

@Suite(.serialized, .timeLimit(.minutes(1))) struct OldFilmedTests {
    @Test(.enabled(if: RealCapture.isAllowed)) func oldFilmed() async throws {
        let display = CGMainDisplayID()
        var marker: MarkerWindow? = await MarkerWindow(on: display)
        let number = await marker?.window.windowNumber
        let id = CGWindowID(try #require(number))
        let window = DisplayCaptureSource.Window(id: id, processID: getpid())
        let side = await marker!.window.frame.width
        let scale = await marker!.window.backingScaleFactor
        // The system lists a new window a moment later.
        for _ in 0..<40 where DisplayCaptureSource.windowBounds(window) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(OwnWindowCaptureTests.ownWindow(window))
        let samples = try await source.start()
        let clock = ContinuousClock()
        let watching = Task { () -> (frames: Int, marked: Int, size: (Int, Int)?, ended: CaptureError?) in
            var frames = 0
            var marked = 0
            var size: (Int, Int)?
            do {
                for try await sample in samples {
                    guard case .frame(let frame) = sample else { continue }
                    frames += 1
                    size = (CVPixelBufferGetWidth(frame.pixelBuffer), CVPixelBufferGetHeight(frame.pixelBuffer))
                    if OwnWindowCaptureTests.markerSamples(in: frame.pixelBuffer) > OwnWindowCaptureTests.markerMinimum { marked += 1 }
                }
            } catch let error as CaptureError {
                return (frames, marked, size, error)
            }
            return (frames, marked, size, nil)
        }
        try await Task.sleep(for: .milliseconds(800))
        await marker?.close()
        marker = nil
        let closed = clock.now
        let result = try await watching.value
        print(
            "QA window: \(result.frames) frames, \(result.marked) with the marker, size \(String(describing: result.size)), "
                + "ended \(clock.now - closed) after the close with \(String(describing: result.ended))")
        #expect(result.frames > 0)
        #expect(result.marked > 0, "the window's own green is in the recording")
        let pixels = Int((side * scale / 2).rounded()) * 2
        #expect(result.size?.0 == pixels)
        #expect(result.ended == .sourceUnavailable("the window closed"))
        #expect(clock.now - closed < .seconds(5))
        await source.stop()
    }
}

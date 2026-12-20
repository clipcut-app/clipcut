import Synchronization
import Testing

@testable import ClipCutCapture

@Suite struct LimitedTests {
    /// Work that waits until the test lets it go on, also when its task is cancelled.
    final class Held: Sendable {
        private let state = Mutex<(released: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))
        let wasCancelled = Mutex<Bool?>(nil)

        func wait() async {
            await withCheckedContinuation { waiter in
                let released = state.withLock { state in
                    if !state.released { state.waiter = waiter }
                    return state.released
                }
                if released { waiter.resume() }
            }
        }

        func release() {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.released = true
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume()
        }
    }

    @Test func workThatEndsGivesItsValue() async {
        #expect(await Limited.run(for: .seconds(3600)) { 7 } == 7)
        // Also a value that is itself nothing.
        let nothing: Int?? = await Limited.run(for: .seconds(3600)) { Int?.none }
        #expect(nothing == .some(nil))
    }

    @Test func workThatDoesNotEndIsGivenUpAfterTheLimitAndCancelled() async {
        let held = Held()
        let clock = ContinuousClock()
        let started = clock.now
        let value = await Limited.run(for: .milliseconds(100)) {
            await held.wait()
            held.wasCancelled.withLock { $0 = Task.isCancelled }
            return 7
        }
        #expect(value == nil)
        #expect(clock.now - started >= .milliseconds(100))

        // The work ends after all. Nobody is waiting, and it was told to stop.
        held.release()
        while held.wasCancelled.withLock({ $0 }) == nil { await Task.yield() }
        #expect(held.wasCancelled.withLock { $0 } == true)
    }

    @Test func cancellingWaitsForWorkThatStops() async {
        let (began, begin) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            await Limited.run(for: .seconds(3600)) {
                begin.yield()
                while !Task.isCancelled { await Task.yield() }
                return "cleaned up"
            }
        }
        for await _ in began { break }
        waiting.cancel()
        #expect(await waiting.value == "cleaned up")
    }

    @Test func cancellingDoesNotShortenTheLimitForWorkThatDoesNotStop() async {
        let held = Held()
        let (began, begin) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            await Limited.run(for: .milliseconds(100)) {
                begin.yield()
                await held.wait()
                return 7
            }
        }
        for await _ in began { break }
        waiting.cancel()
        #expect(await waiting.value == nil)
        held.release()
    }
}

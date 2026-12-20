import Dispatch
import Synchronization
import Testing

@testable import ClipCutExport

@Suite struct BoundedWaitTests {
    /// Keeps the function a wait hands out, to call it when the test chooses.
    final class Work: Sendable {
        private let done = Mutex<(@Sendable () -> Void)?>(nil)

        func start(_ done: @escaping @Sendable () -> Void) { self.done.withLock { $0 = done } }
        func finish() { done.withLock { $0 }?() }
    }

    @Test func workThatCallsBackFinishesTheWait() async {
        let outcome = await BoundedWait.wait(limit: .seconds(60)) { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { done() }
        }
        #expect(outcome == .finished)
    }

    @Test func workThatCallsBackAtOnceFinishesTheWait() async {
        let outcome = await BoundedWait.wait(limit: .seconds(60)) { done in done() }
        #expect(outcome == .finished)
    }

    @Test func workThatNeverCallsBackEndsAtTheLimit() async {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await BoundedWait.wait(limit: .milliseconds(50)) { _ in }
        #expect(outcome == .timedOut)
        #expect(clock.now - started >= .milliseconds(50))
        #expect(clock.now - started < .seconds(20))
    }

    @Test func aCallAfterTheLimitOrASecondCallDoesNothing() async {
        let work = Work()
        let late = await BoundedWait.wait(limit: .milliseconds(20)) { work.start($0) }
        #expect(late == .timedOut)
        work.finish()
        work.finish()

        let twice = await BoundedWait.wait(limit: .seconds(60)) { done in
            done()
            done()
        }
        #expect(twice == .finished)
    }

    @Test func cancellingTheTaskEndsTheWait() async {
        let (started, start) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            await BoundedWait.wait(limit: .seconds(60)) { _ in start.yield() }
        }
        for await _ in started { break }
        waiting.cancel()
        #expect(await waiting.value == .cancelled)
    }

    @Test func aTaskCancelledBeforehandDoesNotWait() async {
        let waiting = Task {
            // Cancelled from outside before the wait begins.
            while !Task.isCancelled { await Task.yield() }
            return await BoundedWait.wait(limit: .seconds(60)) { _ in }
        }
        waiting.cancel()
        #expect(await waiting.value == .cancelled)
    }

    /// The exporter waits on an actor with a queue of its own, for an object that is not Sendable.
    @Test func waitsOnAnActorWithItsOwnQueue() async {
        #expect(await Session().finish(after: 0.02) == .finished)
        #expect(await Session().finish(after: nil, limit: .milliseconds(30)) == .timedOut)
    }

    final class Writer {
        func finish(after delay: Double?, _ done: @escaping @Sendable () -> Void) {
            if let delay { DispatchQueue.global().asyncAfter(deadline: .now() + delay) { done() } }
        }
    }

    actor Session {
        private let queue = DispatchSerialQueue(label: "bounded-wait-tests")
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        func finish(after delay: Double?, limit: Duration = .seconds(60)) async -> BoundedWait.Outcome {
            let writer = Writer()
            return await BoundedWait.wait(limit: limit) { done in writer.finish(after: delay, done) }
        }
    }
}

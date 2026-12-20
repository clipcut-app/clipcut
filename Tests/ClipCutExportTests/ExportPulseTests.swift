import Synchronization
import Testing

@testable import ClipCutExport

@Suite struct ExportPulseTests {
    typealias Limits = ExportPulse.Limits

    let never = Limits(quiet: .seconds(3600), quietOnceCancelled: .seconds(3600))
    let atOnce = Limits(quiet: .zero, quietOnceCancelled: .zero)

    /// Work that waits until the test lets it go on, also when its task is cancelled.
    final class Held: Sendable {
        private let state = Mutex<(released: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))
        let stopped = Mutex<(beat: Bool, keep: Bool)?>(nil)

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

    @Test func aPulseWithRecentStepsIsNotGivenUp() {
        let pulse = ExportPulse()
        #expect(!pulse.giveUp(after: never))
        #expect(pulse.beat())
        #expect(pulse.keep())
    }

    @Test func aQuietPulseIsGivenUpAndTellsTheExportToStop() {
        let pulse = ExportPulse()
        #expect(pulse.giveUp(after: atOnce))
        #expect(!pulse.beat())
        #expect(!pulse.keep())
        #expect(pulse.giveUp(after: never))
    }

    @Test func aStepStartsTheLimitAgain() async throws {
        let pulse = ExportPulse()
        try await Task.sleep(for: .milliseconds(300))
        #expect(pulse.beat())
        #expect(!pulse.giveUp(after: Limits(quiet: .milliseconds(250), quietOnceCancelled: .zero)))
    }

    @Test func aKeptPulseIsNeverGivenUp() {
        let pulse = ExportPulse()
        #expect(pulse.keep())
        #expect(!pulse.giveUp(after: atOnce))
        #expect(pulse.beat())
    }

    @Test func theShorterLimitCountsOnceCancelled() {
        let pulse = ExportPulse()
        let limits = Limits(quiet: .seconds(3600), quietOnceCancelled: .zero)
        #expect(!pulse.giveUp(after: limits))
        pulse.hurry()
        #expect(pulse.giveUp(after: limits))
    }

    @Test func workThatEndsGivesItsValue() async {
        let value = await ExportPulse.watch(never) { pulse in
            _ = pulse.beat()
            return 7
        }
        #expect(value == 7)
    }

    @Test func workThatGoesQuietIsGivenUpAndToldToStop() async {
        let held = Held()
        let clock = ContinuousClock()
        let started = clock.now
        let value = await ExportPulse.watch(Limits(quiet: .milliseconds(100))) { pulse in
            await held.wait()
            held.stopped.withLock { $0 = (pulse.beat(), pulse.keep()) }
            return 7
        }
        #expect(value == nil)
        #expect(clock.now - started >= .milliseconds(100))

        // The work goes on after all, and learns that nobody is waiting.
        held.release()
        while held.stopped.withLock({ $0 }) == nil { await Task.yield() }
        let stopped = held.stopped.withLock { $0 }
        #expect(stopped?.beat == false)
        #expect(stopped?.keep == false)
    }

    @Test func cancellingWaitsForWorkThatStops() async {
        let (began, begin) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            await ExportPulse.watch(never) { pulse in
                begin.yield()
                while !Task.isCancelled { await Task.yield() }
                return "cleaned up"
            }
        }
        for await _ in began { break }
        waiting.cancel()
        #expect(await waiting.value == "cleaned up")
    }

    @Test func cancellingGivesUpWorkThatDoesNotStop() async {
        let held = Held()
        let (began, begin) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            await ExportPulse.watch(Limits(quiet: .seconds(3600), quietOnceCancelled: .milliseconds(50))) { _ in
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

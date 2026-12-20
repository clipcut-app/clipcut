import Synchronization
import Testing

@testable import ClipCutExport

@Suite struct ExportPulseTests {
    typealias Limits = ExportPulse.Limits

    let never = Limits(quiet: .seconds(3600), quietOnceCancelled: .seconds(3600))
    /// Three checks a second apart without a step, or one once cancelled.
    let threeChecks = Limits(quiet: .seconds(3), quietOnceCancelled: .seconds(1))

    /// Work that waits until the test lets it go on, also when its task is cancelled.
    final class Held: Sendable {
        private let state = Mutex<(released: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, nil))
        let stopped = Mutex<(beat: Bool, keep: Bool, cancelled: Bool)?>(nil)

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

    @Test func aQuietPulseIsGivenUpAtTheLimitAndTellsTheExportToStop() {
        let pulse = ExportPulse()
        #expect(!pulse.check(threeChecks, every: .seconds(1)))
        #expect(!pulse.check(threeChecks, every: .seconds(1)))
        #expect(pulse.check(threeChecks, every: .seconds(1)))
        #expect(!pulse.beat())
        #expect(!pulse.keep())
        #expect(pulse.check(never, every: .seconds(1)))
    }

    @Test func aStepStartsTheLimitAgain() {
        let pulse = ExportPulse()
        for _ in 1...5 {
            #expect(!pulse.check(threeChecks, every: .seconds(1)))
            #expect(!pulse.check(threeChecks, every: .seconds(1)))
            #expect(pulse.beat())
        }
        #expect(pulse.keep())
    }

    @Test func aKeptPulseIsNeverGivenUp() {
        let pulse = ExportPulse()
        #expect(pulse.keep())
        for _ in 1...5 { #expect(!pulse.check(threeChecks, every: .seconds(1))) }
        #expect(pulse.beat())
    }

    @Test func theShorterLimitCountsFromTheCancel() {
        let pulse = ExportPulse()
        #expect(!pulse.check(threeChecks, every: .milliseconds(250)))
        #expect(!pulse.check(threeChecks, every: .milliseconds(250)))
        pulse.hurry()
        for _ in 1...3 { #expect(!pulse.check(threeChecks, every: .milliseconds(250))) }
        #expect(pulse.check(threeChecks, every: .milliseconds(250)))
    }

    @Test func workThatEndsGivesItsValue() async {
        let value = await ExportPulse.watch(never) { pulse in pulse.beat() ? 7 : 0 }
        #expect(value == 7)
    }

    @Test func workThatGoesQuietIsGivenUpAndToldToStop() async {
        let held = Held()
        let clock = ContinuousClock()
        let started = clock.now
        let value = await ExportPulse.watch(Limits(quiet: .milliseconds(100))) { pulse in
            await held.wait()
            held.stopped.withLock { $0 = (pulse.beat(), pulse.keep(), Task.isCancelled) }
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
        #expect(stopped?.cancelled == true)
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

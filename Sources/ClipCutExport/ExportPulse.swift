import Dispatch
import Foundation
import Synchronization

/// Tells an export that has stopped from one that is slow.
///
/// Decoding, encoding and completing the file all call into system services and wait for
/// the answer. When a service stops answering, the call never returns, and nothing in it
/// notices a cancelled task or a time limit. So the export notes each step it completes
/// here, and whoever waits for the export stops waiting when no step has been noted for
/// too long. The export is then left behind on its own thread, and must leave no file if
/// it ever goes on.
final class ExportPulse: Sendable {
    /// How long an export may go without completing a step.
    struct Limits: Sendable {
        /// A frame takes milliseconds to decode, draw and hand to the encoder, and the
        /// file is complete well under a second after the last frame. A minute leaves room
        /// for a busy Mac, and is about as long as someone will watch a progress bar that
        /// does not move before taking the export for stuck. Time the Mac is asleep does
        /// not count.
        var quiet: Duration = .seconds(60)
        /// Once the task is cancelled. A working export stops at its next frame, so one
        /// that has not stopped by now is not going to, and whoever cancelled is waiting.
        var quietOnceCancelled: Duration = .seconds(5)
        /// For the folder that is saved to, to open. It is not only the disk that takes time:
        /// macOS may be asking whether the app can use the folder.
        var opening: Duration = .seconds(60)
        /// For the disk to remove the unfinished file of an export that was given up.
        var removing: Duration = .seconds(5)
    }

    private enum State {
        /// How many checks in a row found no new step, and whether the task was cancelled.
        case running(quietChecks: Int, cancelled: Bool)
        case keeping
        case givenUp
    }

    private let state = Mutex(State.running(quietChecks: 0, cancelled: false))

    /// Notes a completed step. `false` once the wait was given up: the export must stop
    /// and leave no file.
    func beat() -> Bool {
        state.withLock { state in
            switch state {
            case .running(_, let cancelled): state = .running(quietChecks: 0, cancelled: cancelled)
            case .keeping: break
            case .givenUp: return false
            }
            return true
        }
    }

    /// Ends the watch, because the video is complete and only the move into place is
    /// left, which may take as long as the disk needs. `false` once the wait was given up.
    func keep() -> Bool {
        state.withLock { state in
            if case .givenUp = state { return false }
            state = .keeping
            return true
        }
    }

    /// Notes that the task was cancelled. The shorter limit counts from now.
    func hurry() {
        state.withLock { state in
            if case .running = state { state = .running(quietChecks: 0, cancelled: true) }
        }
    }

    /// One check, made every `interval`. Gives up the wait if the checks since the last
    /// step add up to the limit, and returns whether it is given up.
    ///
    /// Quiet time is counted in checks, not read from a clock, so time in which the
    /// checks did not run either does not count: the Mac asleep, or the app stopped.
    func check(_ limits: Limits, every interval: Duration) -> Bool {
        state.withLock { state in
            switch state {
            case .running(let quietChecks, let cancelled):
                let limit = cancelled ? limits.quietOnceCancelled : limits.quiet
                guard interval * (quietChecks + 1) >= limit else {
                    state = .running(quietChecks: quietChecks + 1, cancelled: cancelled)
                    return false
                }
                state = .givenUp
                return true
            case .keeping: return false
            case .givenUp: return true
            }
        }
    }

    /// Runs `work` in a task of its own and waits for it, until it ends or has not noted a
    /// step for the limit. Returns what it returned, or `nil` if the wait was given up.
    ///
    /// Cancelling the calling task cancels `work`, and the wait goes on, so that work
    /// which stops when asked has cleaned up by the time this returns. Work that is given
    /// up is cancelled too, so that what is left of it stops as soon as it can. The checks
    /// run on a timer of their own, also when every thread that runs tasks is busy.
    static func watch<Value: Sendable>(
        _ limits: Limits, work: @escaping @Sendable (ExportPulse) async -> Value
    ) async -> Value? {
        let pulse = ExportPulse()
        let end = End<Outcome<Value>>()
        let task = Task { end.set(.ended(await work(pulse))) }
        let interval = max(min(limits.quiet, limits.quietOnceCancelled, .seconds(1)) / 4, .milliseconds(1))
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        let every = DispatchTimeInterval.nanoseconds(
            Int(interval.components.seconds) * 1_000_000_000 + Int(interval.components.attoseconds / 1_000_000_000))
        timer.schedule(deadline: .now() + every, repeating: every)
        timer.setEventHandler {
            guard pulse.check(limits, every: interval) else { return }
            task.cancel()
            end.set(.givenUp)
        }
        timer.resume()
        defer { timer.cancel() }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { end.wait(with: $0) }
        } onCancel: {
            task.cancel()
            pulse.hurry()
        }
        return switch outcome {
        case .ended(let value): value
        case .givenUp: nil
        }
    }

    /// Runs `work`, which asks a disk something, for `limit` at the most, and hardly any longer
    /// once the calling task is cancelled. Returns `nil` if the disk had not answered by then.
    ///
    /// Work that is given up goes on whenever the disk answers, so it must put right by
    /// itself what nobody waits for any more.
    static func askDisk<Value: Sendable>(
        limit: Duration, onceCancelled: Duration = .milliseconds(200), _ work: @escaping @Sendable () -> Value
    ) async -> Value? {
        await watch(Limits(quiet: limit, quietOnceCancelled: onceCancelled)) { _ in await onItsOwnThread(work) }
    }

    /// Runs `work` on a new thread, which a disk can hold for as long as it likes. The few
    /// threads that run tasks are not for that, since every other task waits for them, and
    /// neither are the ones the limits' timers run on.
    static func onItsOwnThread<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in
            let thread = Thread { done.resume(returning: work()) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private enum Outcome<Value: Sendable>: Sendable {
        case ended(Value)
        case givenUp
    }

    /// The one outcome of a wait, and the task waiting for it.
    private final class End<Value: Sendable>: Sendable {
        private let state = Mutex<(value: Value?, waiter: CheckedContinuation<Value, Never>?)>((nil, nil))

        /// Resumes `continuation` with the outcome, now if there is one already.
        func wait(with continuation: CheckedContinuation<Value, Never>) {
            let value = state.withLock { state in
                if state.value == nil { state.waiter = continuation }
                return state.value
            }
            if let value { continuation.resume(returning: value) }
        }

        /// Sets the outcome, unless there is one already.
        func set(_ value: Value) {
            let waiter = state.withLock { state -> CheckedContinuation<Value, Never>? in
                guard state.value == nil else { return nil }
                state.value = value
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: value)
        }
    }
}

import Dispatch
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
        /// does not move before taking the export for stuck.
        var quiet: Duration = .seconds(60)
        /// Once the task is cancelled. A working export stops at its next frame, so one
        /// that has not stopped by now is not going to, and whoever cancelled is waiting.
        var quietOnceCancelled: Duration = .seconds(5)
    }

    private enum State {
        /// The time of the last step, on a clock that stops while the Mac sleeps, so an
        /// export is not given up for the time the lid was closed.
        case running(since: SuspendingClock.Instant, cancelled: Bool)
        case keeping
        case givenUp
    }

    private let state = Mutex(State.running(since: SuspendingClock.now, cancelled: false))

    /// Notes a completed step. `false` once the wait was given up: the export must stop
    /// and leave no file.
    func beat() -> Bool {
        state.withLock { state in
            switch state {
            case .running(_, let cancelled): state = .running(since: .now, cancelled: cancelled)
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
            if case .running = state { state = .running(since: .now, cancelled: true) }
        }
    }

    /// Gives up the wait if no step was noted for the limit. Returns whether it is given up.
    func giveUp(after limits: Limits) -> Bool {
        state.withLock { state in
            switch state {
            case .running(let since, let cancelled):
                guard SuspendingClock.now - since >= (cancelled ? limits.quietOnceCancelled : limits.quiet) else {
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
    /// which stops when asked has cleaned up by the time this returns. The limits run on
    /// a timer of their own and hold when every thread that runs tasks is busy.
    static func watch<Value: Sendable>(
        _ limits: Limits, work: @escaping @Sendable (ExportPulse) async -> Value
    ) async -> Value? {
        let pulse = ExportPulse()
        let end = End<Outcome<Value>>()
        let task = Task { end.set(.ended(await work(pulse))) }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        let shortest = min(limits.quiet, limits.quietOnceCancelled).components
        let check = min(max(Double(shortest.seconds) + Double(shortest.attoseconds) / 1e18, 0.004) / 4, 0.25)
        timer.schedule(deadline: .now() + check, repeating: check)
        timer.setEventHandler {
            if pulse.giveUp(after: limits) { end.set(.givenUp) }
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

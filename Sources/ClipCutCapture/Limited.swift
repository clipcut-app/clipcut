import Dispatch
import Synchronization

/// Waits for work that may never end.
///
/// The movie writer calls into the system's video encoder and waits for the answer. When
/// the encoder stops answering, the call never returns, and nothing in it notices a
/// cancelled task. Whoever waits for such a call waits here, and not for ever.
enum Limited {
    /// A stopped app wakes with the limit already past. Work gets this long after the
    /// limit to end, so that time the app did not run is not taken for time the work took.
    static let grace = Duration.milliseconds(250)

    /// Runs `work` in a task of its own and waits for it, for `limit` and a moment more at
    /// most. Returns what it returned, or `nil` if it had not ended by then. Work that is
    /// given up is cancelled and left to end by itself, and what it returns is dropped.
    ///
    /// Cancelling the calling task cancels `work`. The wait goes on, up to the limit. The
    /// limit runs on a timer of its own, also when every thread that runs tasks is busy.
    static func run<Value: Sendable>(
        for limit: Duration, _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let end = End<Value>()
        let task = Task { end.set(await work()) }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + interval(limit), repeating: interval(grace))
        timer.setEventHandler {
            guard end.isOverdue() else { return }
            task.cancel()
            end.set(nil)
        }
        timer.resume()
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { end.wait(with: $0) }
        } onCancel: {
            task.cancel()
        }
    }

    private static func interval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }

    /// The one outcome of a wait, and the task waiting for it.
    private final class End<Value: Sendable>: Sendable {
        private struct State {
            var isSet = false
            var value: Value?
            var waiter: CheckedContinuation<Value?, Never>?
            var timerFired = false
        }

        private let state = Mutex(State())

        /// Resumes `continuation` with the outcome, now if there is one already.
        func wait(with continuation: CheckedContinuation<Value?, Never>) {
            let outcome = state.withLock { state -> Value?? in
                guard state.isSet else {
                    state.waiter = continuation
                    return nil
                }
                return .some(state.value)
            }
            if let outcome { continuation.resume(returning: outcome) }
        }

        /// Sets the outcome, unless there is one already.
        func set(_ value: Value?) {
            let waiter = state.withLock { state -> CheckedContinuation<Value?, Never>? in
                guard !state.isSet else { return nil }
                state.isSet = true
                state.value = value
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: value)
        }

        /// Called each time the timer fires. `false` the first time, at the limit.
        func isOverdue() -> Bool {
            state.withLock { state in
                defer { state.timerFired = true }
                return state.timerFired
            }
        }
    }
}

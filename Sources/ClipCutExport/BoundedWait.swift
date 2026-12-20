import Dispatch
import Synchronization

/// Waits for a callback, but not for ever.
enum BoundedWait {
    enum Outcome: Sendable, Equatable {
        /// The work called back.
        case finished
        /// The limit passed first.
        case timedOut
        /// The task was cancelled first.
        case cancelled
    }

    /// Calls `start` with a function for the work to call when it is done, then waits for
    /// that call, for `limit` at most, or until the task is cancelled.
    ///
    /// Whichever comes first ends the wait and the rest do nothing, so the function may be
    /// called late, twice or never. The limit runs on a timer of its own and holds even
    /// when every thread that runs tasks is busy.
    static func wait(
        limit: Duration, isolation: isolated (any Actor)? = #isolation,
        start: (@escaping @Sendable () -> Void) -> Void
    ) async -> Outcome {
        let end = End()
        let timer = DispatchWorkItem { end.resume(.timedOut) }
        let (seconds, attoseconds) = limit.components
        let delay = Double(seconds) + Double(attoseconds) / 1e18
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: timer)
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                end.wait(with: continuation)
                start { end.resume(.finished) }
            }
        } onCancel: {
            end.resume(.cancelled)
        }
    }

    /// The one outcome of a wait, and the task waiting for it.
    private final class End: Sendable {
        private let state = Mutex<(outcome: Outcome?, waiter: CheckedContinuation<Outcome, Never>?)>((nil, nil))

        /// Resumes `continuation` with the outcome, now if there is one already.
        func wait(with continuation: CheckedContinuation<Outcome, Never>) {
            let outcome = state.withLock { state in
                if state.outcome == nil { state.waiter = continuation }
                return state.outcome
            }
            if let outcome { continuation.resume(returning: outcome) }
        }

        /// Sets the outcome, unless there is one already.
        func resume(_ outcome: Outcome) {
            let waiter = state.withLock { state -> CheckedContinuation<Outcome, Never>? in
                guard state.outcome == nil else { return nil }
                state.outcome = outcome
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: outcome)
        }
    }
}

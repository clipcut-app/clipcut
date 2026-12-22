import Synchronization

/// Sees to it that a recording gets its first picture.
///
/// On a very busy Mac the system sometimes loses the first picture of a stream. It then sends
/// only frames that say nothing has changed, so a recording of a still screen would run on
/// with no picture until something moves. Taking a screenshot of the same content makes the
/// system send the stream its picture. The screenshot itself is let go of.
///
/// The first picture normally comes within a few hundredths of a second. This looks for it a
/// quarter of a second after the start, asks only while there is none, and is over once there
/// is one, so it costs a recording that has its picture one look.
final class FirstPictureWatch: Sendable {
    typealias Ask = @Sendable () async -> Void

    private struct State {
        var hasEnded = false
        var pause = Duration.zero
        var ask: Ask?
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    /// An ask can take as long as the system is busy, and the looks go on meanwhile.
    private let isAsking = Atomic(false)
    static let pause = Duration.milliseconds(250)
    /// How often to look before giving up: ten seconds, for a Mac that is busy but gets there.
    static let looks = 40

    /// Sets what makes the system send the picture. Without it `start` does nothing.
    func prepare(pause: Duration = FirstPictureWatch.pause, ask: @escaping Ask) {
        state.withLock { state in
            state.pause = pause
            state.ask = ask
        }
    }

    /// Call this once the stream runs. `failed` is called if there is still no picture after
    /// the last look. Does nothing once the recording has ended.
    func start(hasPicture: @escaping @Sendable () -> Bool, failed: @escaping @Sendable () -> Void) {
        state.withLock { state in
            guard !state.hasEnded, let ask = state.ask else { return }
            state.task = Task.detached { [self, pause = state.pause] in
                let came = await Self.follow(hasPicture: hasPicture) {
                    guard !isAsking.exchange(true, ordering: .relaxed) else { return }
                    Task.detached { [self] in
                        await ask()
                        isAsking.store(false, ordering: .relaxed)
                    }
                } wait: {
                    try await Task.sleep(for: pause)
                }
                if !came { failed() }
            }
        }
    }

    func end() {
        state.withLock { state in
            state.hasEnded = true
            state.ask = nil
            state.task?.cancel()
            state.task = nil
        }
    }

    /// Calls `ask` after each look that finds no picture. `wait` comes before each look, and
    /// ends this by throwing. Returns `false` only if the last look found none.
    static func follow(hasPicture: () -> Bool, ask: () -> Void, wait: () async throws -> Void) async -> Bool {
        for look in 1...looks {
            guard (try? await wait()) != nil, !hasPicture() else { return true }
            if look < looks { ask() }
        }
        return false
    }
}

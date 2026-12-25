import Synchronization

/// Sees to it that a recording gets its first picture.
///
/// On a very busy Mac the system sometimes loses the first picture of a stream. It then sends
/// only frames that say nothing has changed, so a recording of a still screen would run on
/// with no picture until something moves. A screenshot of the same content is taken then, and
/// is the recording's first picture.
///
/// The first picture normally comes within a few hundredths of a second. This looks for it a
/// quarter of a second after the start, asks only while there is none, and is over once there
/// is one, so it costs a recording that has its picture one look.
///
/// The same goes for the picture after a change to what is filmed, such as icons left out.
final class FirstPictureWatch: Sendable {
    /// Asks for a picture. `isCurrent` says whether a picture that comes is still wanted: not
    /// after the end, nor once `prepare` was called again.
    typealias Ask = @Sendable (_ isCurrent: @escaping @Sendable () -> Bool) async -> Void
    typealias CanShow = @Sendable () -> Bool

    private struct State {
        var hasEnded = false
        var pause = Duration.zero
        var canShow: CanShow?
        var ask: Ask?
        /// Counts the calls of `prepare`, to tell an ask from before the newest one.
        var version = 0
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())
    static let pause = Duration.milliseconds(250)
    /// How often to look before giving up: ten seconds, for a Mac that is busy but gets there.
    static let looks = 40
    /// Looks from one ask to the next: a second. An ask that is never answered holds up none
    /// of the later ones.
    static let looksPerAsk = 4

    /// Sets how to ask for the picture, and whether there can be one now: a minimised window
    /// has none, and is waited for. Without this `start` does nothing. Can be called again
    /// while the recording runs, if what it films has changed.
    func prepare(pause: Duration = FirstPictureWatch.pause, canShow: @escaping CanShow, ask: @escaping Ask) {
        state.withLock { state in
            guard !state.hasEnded else { return }
            state.pause = pause
            state.canShow = canShow
            state.ask = ask
            state.version += 1
        }
    }

    /// Call this once the stream runs, and again when what it films has changed, which ends the
    /// looks for an earlier picture. `failed` is called if there is still no picture after the
    /// last look. The looks are `pace` times further apart than usual. Does nothing once the
    /// recording has ended.
    func start(pace: Int = 1, hasPicture: @escaping @Sendable () -> Bool, failed: @escaping @Sendable () -> Void) {
        state.withLock { state in
            guard !state.hasEnded, let canShow = state.canShow, state.ask != nil else { return }
            state.task?.cancel()
            state.task = Task.detached { [self, pause = state.pause * pace] in
                // The end of the recording cancels this task, and the asks with it.
                await withTaskGroup(of: Void.self) { group in
                    let came = await Self.follow(hasPicture: hasPicture, canShow: canShow) {
                        group.addTask { await self.askNow() }
                    } wait: {
                        try await Task.sleep(for: pause)
                    }
                    if !came { failed() }
                }
            }
        }
    }

    func end() {
        state.withLock { state in
            state.hasEnded = true
            state.canShow = nil
            state.ask = nil
            state.task?.cancel()
            state.task = nil
        }
    }

    /// Asks once, in the newest way.
    func askNow() async {
        let (ask, version) = state.withLock { ($0.ask, $0.version) }
        await ask? { self.state.withLock { !$0.hasEnded && $0.version == version } }
    }

    /// Calls `ask` after the first look that finds no picture, and then after every
    /// `looksPerAsk`. Looks while there can be no picture don't count. `wait` comes before
    /// each look, and ends this by throwing. Returns `false` only if the last look found none.
    static func follow(
        hasPicture: () -> Bool, canShow: () -> Bool, ask: () -> Void, wait: () async throws -> Void
    ) async -> Bool {
        var look = 0
        while look < looks {
            guard (try? await wait()) != nil, !hasPicture() else { return true }
            guard canShow() else { continue }
            if look.isMultiple(of: looksPerAsk) { ask() }
            look += 1
        }
        return false
    }
}

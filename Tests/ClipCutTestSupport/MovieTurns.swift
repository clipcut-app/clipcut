/// Lets only a few tests write or read movies at the same moment.
///
/// Tests run in parallel, and every test target shares one process. Dozens of H.264
/// encoders and decoders at once are more than a small machine's media services take:
/// writers fail with -11800, readers with -11821, or a run stops for good. A suite that
/// records, exports or plays a movie takes a turn here around each of its tests.
///
/// Swift Testing reports a test as started before it waits for its turn. So when a test
/// that holds a turn hangs, the log lists every test waiting behind it as unfinished too,
/// all started at about the same time. The sample of the process shows which one is stuck.
public actor MovieTurns {
    /// The turns every test target shares.
    public static let shared = MovieTurns(atOnce: 2)

    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(atOnce: Int) {
        precondition(atOnce > 0)
        free = atOnce
    }

    /// Runs `work` once a turn is free, and gives the turn back when it ends or throws.
    ///
    /// A cancelled task keeps its place in the line and runs `work` when its turn comes.
    public nonisolated func withTurn(_ work: @Sendable () async throws -> Void) async rethrows {
        await take()
        do {
            try await work()
        } catch {
            await give()
            throw error
        }
        await give()
    }

    private func take() async {
        if free > 0 {
            free -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    /// Hands the turn to the test that has waited longest, if any.
    private func give() {
        if waiting.isEmpty {
            free += 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}

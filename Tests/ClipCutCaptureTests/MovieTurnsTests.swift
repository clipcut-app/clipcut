import ClipCutTestSupport
import Synchronization
import Testing

@Suite struct MovieTurnsTests {
    final class Counts: Sendable {
        let values = Mutex((now: 0, most: 0, done: 0))
    }

    @Test func noMoreThanTheGivenNumberWorkAtOnce() async {
        let turns = MovieTurns(atOnce: 2)
        let counts = Counts()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    await turns.withTurn {
                        counts.values.withLock {
                            $0.now += 1
                            $0.most = max($0.most, $0.now)
                        }
                        try? await Task.sleep(for: .milliseconds(5))
                        counts.values.withLock {
                            $0.now -= 1
                            $0.done += 1
                        }
                    }
                }
            }
        }
        let (now, most, done) = counts.values.withLock { $0 }
        #expect(now == 0)
        // Not `== 2`: a slow machine may happen to run them one after another.
        #expect(most <= 2)
        #expect(done == 12)
    }

    @Test func workThatThrowsGivesItsTurnBack() async throws {
        struct Failed: Error {}
        let turns = MovieTurns(atOnce: 1)
        await #expect(throws: Failed.self) {
            try await turns.withTurn { throw Failed() }
        }
        let counts = Counts()
        await turns.withTurn { counts.values.withLock { $0.done += 1 } }
        let done = counts.values.withLock { $0.done }
        #expect(done == 1)
    }
}

/// The trait itself: the cases of one test would all run at once without it.
@Suite(.movieTurn) struct MovieTurnTraitTests {
    static let working = Mutex(0)

    @Test(arguments: 0..<12) func testsOfASuiteWithTheTraitTakeTurns(_: Int) async {
        let now = Self.working.withLock {
            $0 += 1
            return $0
        }
        #expect(now <= 2)
        try? await Task.sleep(for: .milliseconds(5))
        Self.working.withLock { $0 -= 1 }
    }
}

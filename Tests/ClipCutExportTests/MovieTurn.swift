import ClipCutTestSupport
import Testing

/// Put on a suite that writes or reads movies: each of its tests waits for one of the
/// few turns that all test targets share. See `MovieTurns`.
///
/// Not for a suite with a time limit, because the wait for a turn counts against the
/// limit. Make such a suite `.serialized`, so it adds one movie at a time at most.
struct MovieTurn: TestTrait, SuiteTrait, TestScoping {
    let isRecursive = true

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await MovieTurns.shared.withTurn(function)
    }
}

extension Trait where Self == MovieTurn {
    static var movieTurn: Self { Self() }
}

import Foundation
import Testing

/// Writes a line to standard error as each test begins and ends. The test log on CI reaches
/// the job's output in large chunks, so a run that hangs shows nothing of its last minutes;
/// standard error is not held back, so the last "began" without an "ended" names the test.
struct TestTrace: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        // Suites pass through; each test and each of its cases is traced.
        guard !test.isSuite else { return try await function() }
        let name = test.displayName ?? test.name
        Self.write("began \(name)")
        defer { Self.write("ended \(name)") }
        try await function()
    }

    private static func write(_ line: String) {
        FileHandle.standardError.write(Data("[trace] \(line)\n".utf8))
    }
}

extension Trait where Self == TestTrace {
    /// Traces each test in the suite to standard error.
    static var traced: Self { TestTrace() }
}

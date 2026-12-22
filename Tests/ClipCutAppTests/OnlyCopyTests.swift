import AppKit
import Testing

@testable import ClipCutApp

/// Two locks on one file stand in for two copies: the system treats them as it would two
/// processes. `scripts/check-app.sh` tries it with real copies of the built app.
@MainActor @Suite struct OnlyCopyTests {
    private func inFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "only-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func onlyTheFirstOfThreeCopiesRuns() throws {
        try inFolder { folder in
            let copies = try (0..<3).map { _ in try #require(OnlyCopy(folder: folder)) }
            #expect(copies[1].claim() == nil)
            #expect(copies[0].claim() == .init(processID: getpid()))
            #expect(copies[2].claim() == .init(processID: getpid()))
        }
    }

    @Test func aCopyOpenedWhileTheFirstQuitsTakesOverOnceItHasEnded() throws {
        try inFolder { folder in
            var first = OnlyCopy(folder: folder)
            #expect(first?.claim() == nil)
            first?.willQuit()
            let next = try #require(OnlyCopy(folder: folder))
            #expect(next.claim() == .init(processID: getpid(), isQuitting: true))
            first = nil
            #expect(next.claim() == nil)
            // What the first one left in the file is gone.
            let third = try #require(OnlyCopy(folder: folder))
            #expect(third.claim() == .init(processID: getpid()))
        }
    }

    /// After a crash the file holds an old number, which macOS may have given to another app.
    @Test func aNumberThatIsNotClipCutsIsNoCopyOfIt() throws {
        let finder = try #require(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        #expect(OnlyCopy.Other(processID: finder.processIdentifier).app == nil)
        #expect(OnlyCopy.Other(processID: 1).app == nil)
        #expect(OnlyCopy.Other(processID: getpid()).app == nil)
        #expect(OnlyCopy.Other(processID: nil).app == nil)
    }

    /// ClipCut must open all the same.
    @Test func aFolderThatCannotBeUsedGivesNoLock() {
        #expect(OnlyCopy(folder: URL(fileURLWithPath: "/dev/null/ClipCut")) == nil)
    }
}

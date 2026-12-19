import ClipCutCore
import Foundation
import Synchronization
import Testing

@testable import ClipCutApp

/// Stands in for the half-second wait: every wait returns once the gate is opened.
actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// Records what the autosave writes, and can be told to fail or to hold writes.
final class DiskStandIn: Sendable {
    private let state = Mutex<(written: [Project], failing: Bool, started: Int)>(([], false, 0))
    private let held = Mutex<DispatchSemaphore?>(nil)

    var written: [Project] { state.withLock { $0.written } }
    var started: Int { state.withLock { $0.started } }

    /// Writes wait until `release()`.
    func hold() {
        held.withLock { $0 = DispatchSemaphore(value: 0) }
    }

    func release() {
        held.withLock { $0 }?.signal()
    }

    func setFailing(_ failing: Bool) {
        state.withLock { $0.failing = failing }
    }

    func write(_ project: Project) throws {
        state.withLock { $0.started += 1 }
        held.withLock { $0 }?.wait()
        try state.withLock {
            if $0.failing { throw EditorPackage.WriteError(code: ENOSPC) }
            $0.written.append(project)
        }
    }
}

@MainActor @Suite struct ProjectAutosaveTests {
    let disk = DiskStandIn()
    let gate = Gate()
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
        duration: .milliseconds(10_000))

    func makeAutosave() -> ProjectAutosave {
        ProjectAutosave(write: { [disk] in try disk.write($0) }, wait: { [gate] in await gate.wait() })
    }

    func padded(_ pixels: Double) throws -> Project {
        try project.applying(.setPadding(pixels / Style.referenceSize))
    }

    @Test func writesOnlyTheLastOfQuickEdits() async throws {
        let autosave = makeAutosave()
        autosave.edited(try padded(10))
        autosave.edited(try padded(20))
        autosave.edited(try padded(30))
        #expect(disk.written.isEmpty)
        await gate.open()
        await autosave.settle()
        #expect(disk.written == [try padded(30)])
    }

    @Test func writesNothingWithoutAnEdit() async {
        let autosave = makeAutosave()
        await gate.open()
        await autosave.saveNow()
        await autosave.settle()
        #expect(disk.written.isEmpty)
    }

    @Test func aFailedWriteIsRetriedByTheNextEdit() async throws {
        let autosave = makeAutosave()
        var reported: [Bool] = []
        autosave.onFailingChange = { reported.append($0) }
        await gate.open()

        disk.setFailing(true)
        autosave.edited(try padded(10))
        await autosave.settle()
        #expect(autosave.isFailing)

        disk.setFailing(false)
        autosave.edited(try padded(20))
        await autosave.settle()
        #expect(!autosave.isFailing)
        #expect(disk.written == [try padded(20)])
        #expect(reported == [true, false])
    }

    @Test func saveNowWritesWithoutWaitingAndOvertakesTheTimer() async throws {
        let autosave = makeAutosave()
        disk.setFailing(true)
        autosave.edited(try padded(10))
        await autosave.saveNow()
        #expect(autosave.isFailing)

        disk.setFailing(false)
        await autosave.saveNow()
        #expect(!autosave.isFailing)
        #expect(disk.written == [try padded(10)])

        // The timer from the edit finds it was overtaken and writes nothing more.
        await gate.open()
        await autosave.settle()
        #expect(disk.written == [try padded(10)])
    }

    @Test func writesLandInTheOrderTheyWereMade() async throws {
        let autosave = makeAutosave()
        await gate.open()
        autosave.edited(try padded(10))
        await autosave.saveNow()
        autosave.edited(try padded(20))
        await autosave.saveNow()
        await autosave.settle()
        #expect(disk.written == [try padded(10), try padded(20)])
    }

    @Test func savingAgainWithNothingNewWritesNothing() async throws {
        let autosave = makeAutosave()
        await gate.open()
        autosave.edited(try padded(10))
        await autosave.settle()
        await autosave.saveNow()
        #expect(disk.written == [try padded(10)])
    }

    @Test func saveNowWaitsForAWriteThatIsUnderWay() async throws {
        let autosave = makeAutosave()
        disk.setFailing(true)
        disk.hold()
        await gate.open()
        autosave.edited(try padded(10))
        while disk.started == 0 { try await Task.sleep(for: .milliseconds(1)) }
        let saving = Task {
            await autosave.saveNow()
            return autosave.isFailing
        }
        // Gives saveNow time to return early if it did not wait for the held write.
        try await Task.sleep(for: .milliseconds(50))
        disk.release()
        #expect(await saving.value)
        #expect(disk.started == 1)
    }

    @Test func anEditStillReachesTheDiskWhenTheAutosaveGoesAway() async throws {
        var autosave: ProjectAutosave? = makeAutosave()
        autosave?.edited(try padded(10))
        autosave = nil
        await gate.open()
        for _ in 0..<30_000 where disk.written.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(disk.written == [try padded(10)])
    }
}

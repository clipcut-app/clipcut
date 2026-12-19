import ClipCutCore
import Foundation

/// Writes the project half a second after the last edit, so the editor has no Save for
/// the project and nothing is lost when the window closes.
///
/// Writes run off the main thread, one at a time and in order. When a write fails the
/// edits stay in memory; every later edit tries again, and so does `saveNow()`.
@MainActor
final class ProjectAutosave {
    nonisolated static let delay = Duration.milliseconds(500)

    /// Whether the newest write that finished failed.
    private(set) var isFailing = false {
        didSet { if isFailing != oldValue { onFailingChange?(isFailing) } }
    }
    /// Called when `isFailing` changes.
    var onFailingChange: ((Bool) -> Void)?

    private let write: @Sendable (Project) throws -> Void
    private let wait: @Sendable () async -> Void
    /// Writes block while the file is flushed to the drive, which can take seconds on a slow
    /// volume, so they run here rather than on a thread Swift's tasks share.
    private let queue = DispatchQueue(label: "ProjectAutosave", qos: .utility)
    private var latest: Project?
    /// The newest project has not been written, or its write failed.
    private var isDirty = false
    /// Changes on every edit and every `saveNow()`, so a timer that was overtaken does nothing.
    private var token = 0
    private var lastWrite: Task<Bool, Never>?
    private var timers: [Int: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - write: Saves the project. Runs off the main thread.
    ///   - wait: Waits before a write. Tests replace the half-second sleep.
    init(
        write: @escaping @Sendable (Project) throws -> Void,
        wait: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: ProjectAutosave.delay) }
    ) {
        self.write = write
        self.wait = wait
    }

    /// Notes an edit. The project is written once no edit has followed it for `delay`.
    func edited(_ project: Project) {
        latest = project
        isDirty = true
        token += 1
        let edit = token
        // Holds on to the autosave until the write is done, so an edit made just before
        // the window goes away still reaches the disk.
        timers[edit] = Task { [wait] in
            await wait()
            self.timers[edit] = nil
            if edit == self.token { await self.writeLatest() }
        }
    }

    /// Writes the newest project now if it has not been written, for Try again and for
    /// closing the window.
    func saveNow() async {
        token += 1
        if isDirty {
            await writeLatest()
        } else if let running = lastWrite {
            // A write is already under way: wait for it, so the caller knows how it went.
            finished(running, succeeded: await running.value)
        }
    }

    /// Waits until every timer has fired and every write has finished.
    func settle() async {
        while let timer = timers.values.first {
            await timer.value
        }
        _ = await lastWrite?.value
    }

    private func writeLatest() async {
        guard isDirty, let project = latest else { return }
        isDirty = false
        let previous = lastWrite
        let task = Task { [write, queue] in
            _ = await previous?.value
            return await withCheckedContinuation { done in
                queue.async { done.resume(returning: (try? write(project)) != nil) }
            }
        }
        lastWrite = task
        finished(task, succeeded: await task.value)
    }

    private func finished(_ task: Task<Bool, Never>, succeeded: Bool) {
        // Only the newest write says whether the project on disk is current.
        guard lastWrite == task else { return }
        isFailing = !succeeded
        if !succeeded { isDirty = true }
    }
}

import AppKit

/// Keeps ClipCut to one running copy. macOS opens a second one when there are two ClipCut
/// apps on the disk, or with `open -n`.
///
/// Its screen capture service can't tell two copies of an app apart. When both ask it for
/// anything, a recording under way stops, or films the windows it was told to leave out.
/// So the copy opened last must not use it at all: it hands over to the first and quits.
///
/// The copy that holds the lock on a file is the first. The system gives the lock to one
/// process only, and takes it back when that process ends, however it ends.
@MainActor final class OnlyCopy {
    /// Another copy, as it describes itself in the file.
    struct Other: Equatable {
        /// `nil` in the moment before it has written it.
        var processID: pid_t?
        var isQuitting = false
    }

    private let file: Int32

    /// `folder` belongs to ClipCut and this user. `nil` if the file can't be opened there:
    /// ClipCut then runs as if it were the only copy.
    init?(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "running").path(percentEncoded: false)
        file = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if file < 0 { return nil }
    }

    /// Letting go of the file gives up the lock.
    deinit { if file >= 0 { close(file) } }

    /// The other copy, or `nil` if this one is the first, now and until it ends.
    func claim() -> Other? {
        guard flock(file, LOCK_EX | LOCK_NB) != 0 else {
            write("\(getpid())")
            return nil
        }
        // Any other failure, as on a disk without locks, must not keep ClipCut from opening.
        guard errno == EWOULDBLOCK else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        let count = pread(file, &bytes, bytes.count, 0)
        let words = String(decoding: bytes.prefix(max(count, 0)), as: UTF8.self).split(separator: " ")
        return Other(processID: words.first.flatMap { pid_t($0) }, isQuitting: words.count > 1)
    }

    /// Tells a copy opened from now on to wait for this one to end and then open as usual.
    func willQuit() {
        write("\(getpid()) quitting")
    }

    private func write(_ text: String) {
        let bytes = Array(text.utf8)
        ftruncate(file, 0)
        pwrite(file, bytes, bytes.count, 0)
    }
}

extension OnlyCopy {
    /// The app's own, or `nil` for a build run outside its bundle, as tests are.
    static func ofThisApp() -> OnlyCopy? {
        guard let name = Bundle.main.bundleIdentifier else { return nil }
        return OnlyCopy(folder: URL.applicationSupportDirectory.appending(path: name))
    }

    /// How long the other copy has to answer.
    static let answerLimit = Duration.seconds(3)

    /// Brings the other copy to the front, as opening it from the Dock would, and has it
    /// open `recordings`. Whether it could be asked to.
    static func handOver(_ recordings: [URL], to app: NSRunningApplication) async -> Bool {
        guard let url = app.bundleURL else { return false }
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        let configuration = NSWorkspace.OpenConfiguration()
        if recordings.isEmpty {
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { answer.yield($1 == nil) }
        } else {
            NSWorkspace.shared.open(recordings, withApplicationAt: url, configuration: configuration) {
                answer.yield($1 == nil)
            }
        }
        Task {
            try? await Task.sleep(for: answerLimit)
            answer.yield(false)
        }
        var isAsked = false
        for await first in answers {
            isAsked = first
            break
        }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
        return isAsked
    }
}

extension OnlyCopy.Other {
    /// The copy itself. `nil` while the file still holds what an earlier run left there: macOS
    /// may have given that number to another app since.
    @MainActor var app: NSRunningApplication? {
        guard let processID, processID != getpid(), let app = NSRunningApplication(processIdentifier: processID),
            app.bundleIdentifier == Bundle.main.bundleIdentifier
        else { return nil }
        return app
    }
}

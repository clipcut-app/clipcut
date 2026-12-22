import Dispatch
import Foundation
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A crash or a force quit during an export leaves its unfinished file behind, hidden and
/// perhaps gigabytes long. A later export into the same folder removes it.
///
/// A name proves nothing: any app or person can make a file with one like it. So each
/// export puts a mark on the file its encoder made, an extended attribute that holds the
/// file's name, and only a file that still has both is ClipCut's own. While it runs the
/// export also holds a lock on the file, which the system gives back however ClipCut ends.
/// A marked file nobody holds the lock on belongs to an export that is over.
extension OutputFile {
    /// The attribute that marks an unfinished file. Its value is the file's name.
    static let mark = "io.github.clipcut-app.ClipCut.unfinished-export"

    /// How long nothing may have been written to a file before it counts as left behind.
    /// The lock decides among the ClipCuts on one Mac. This is for a folder that is on this
    /// Mac and shared with others, whose locks may not reach it. An export writes all the
    /// time and gives up after a minute without a frame.
    static let quietTime: TimeInterval = 600

    /// One at a time, away from the export: a folder can be large and its drive slow.
    private static let sweeper = DispatchQueue(label: "io.github.clipcut-app.leftovers", qos: .utility)

    /// Removes what earlier exports left in this folder, without waiting for it. Nothing
    /// that goes wrong is told to anyone: the next export tries again.
    func removeLeftoversSoon() {
        // Opened again, because reading moves a position that copies of a descriptor share,
        // and so that a slow drive holds on to nothing of this export's.
        let folder = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        Self.sweeper.async { Self.removeLeftovers(in: folder) }
    }

    /// Removes what earlier exports left in `folder`, and waits for it, though never longer
    /// than `limit`: a drive that has stopped answering may never let the sweeper go on.
    static func removeLeftovers(in folder: URL, limit: Duration) async {
        let isWaiting = Mutex(true)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            @Sendable func goOn() {
                let wasWaiting = isWaiting.withLock { waiting in
                    defer { waiting = false }
                    return waiting
                }
                if wasWaiting { continuation.resume() }
            }
            sweeper.async {
                removeLeftovers(in: open(folder.path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC))
                goOn()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit / .seconds(1), execute: goOn)
        }
    }

    /// Removes the unfinished files that exports which are over left in a folder, and
    /// closes the folder.
    ///
    /// A folder on a network drive is left as it is: another Mac can be writing there, and
    /// asleep in the middle of it, with nothing here to tell.
    static func removeLeftovers(in folder: Int32, now: Date = Date()) {
        guard folder >= 0 else { return }
        guard isOnThisMac(folder), let stream = fdopendir(folder) else {
            close(folder)
            return
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                    String(cString: $0)
                }
            }
            if isTemporaryName(name) { names.append(name) }
        }
        for name in names { removeIfLeftover(name, in: folder, now: now) }
    }

    private static func removeIfLeftover(_ name: String, in folder: Int32, now: Date) {
        // Never through a link, and without waiting on a pipe.
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return }
        // Also gives the lock back.
        defer { close(file) }
        guard markedName(of: file) == name, flock(file, LOCK_EX | LOCK_NB) == 0 else { return }
        // Looked at with the lock held, so an export that ended just now has been seen to end.
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == geteuid(),
            now.timeIntervalSince1970 - TimeInterval(lastWritten(info)) > quietTime
        else { return }
        // The name must still be that file's, not something that took its place.
        var named = stat()
        guard fstatat(folder, name, &named, AT_SYMLINK_NOFOLLOW) == 0, named.st_dev == info.st_dev,
            named.st_ino == info.st_ino
        else { return }
        unlinkat(folder, name, 0)
    }

    /// Whether a name is one `temporaryName` could be: `.<name>.<UUID>.mp4`.
    static func isTemporaryName(_ name: String) -> Bool {
        let ending = "." + fileExtension
        guard name.hasPrefix("."), name.hasSuffix(ending) else { return false }
        let parts = name.dropFirst().dropLast(ending.count)
        let id = parts.suffix(36)
        // Written as `uuidString` writes it, in capitals.
        guard UUID(uuidString: String(id))?.uuidString == String(id) else { return false }
        let rest = parts.dropLast(36)
        return rest.hasSuffix(".") && isValid(String(rest.dropLast()))
    }

    /// Takes the lock on the file the encoder made, and then marks it. Returns the open
    /// file, which holds the lock until it is closed, or `nil` if either can't be done here.
    /// Such a file is written like any other, but is never removed if it is left behind.
    static func lockAndMark(_ name: String, in folder: Int32) -> Int32? {
        // Left as they are later, so there is no use in marking them.
        guard isOnThisMac(folder) else { return nil }
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        // The lock comes first: a file that is marked and not locked is taken for a leftover.
        guard flock(file, LOCK_EX | LOCK_NB) == 0, setMark(name, on: file) else {
            close(file)
            return nil
        }
        return file
    }

    #if canImport(Darwin)
        private static func setMark(_ name: String, on file: Int32) -> Bool {
            let bytes = Array(name.utf8)
            return fsetxattr(file, mark, bytes, bytes.count, 0, 0) == 0
        }

        /// The name in a file's mark, or `nil` if it has none.
        static func markedName(of file: Int32) -> String? {
            // One byte more than a name can have, so a longer value fails.
            var bytes = [UInt8](repeating: 0, count: Int(NAME_MAX) + 1)
            let count = fgetxattr(file, mark, &bytes, bytes.count, 0, 0)
            return count > 0 ? String(bytes: bytes.prefix(count), encoding: .utf8) : nil
        }

        /// Takes the mark off a file that is complete.
        static func removeMark(from file: Int32) {
            fremovexattr(file, mark, 0)
        }

        private static func isOnThisMac(_ folder: Int32) -> Bool {
            var volume = statfs()
            return fstatfs(folder, &volume) == 0 && volume.f_flags & UInt32(MNT_LOCAL) != 0
        }

        private static func lastWritten(_ info: stat) -> Int { info.st_mtimespec.tv_sec }
    #else
        // The app runs on macOS only. Elsewhere no file is marked, so none is removed.
        private static func setMark(_ name: String, on file: Int32) -> Bool { false }
        static func markedName(of file: Int32) -> String? { nil }
        static func removeMark(from file: Int32) {}
        private static func isOnThisMac(_ folder: Int32) -> Bool { true }
        private static func lastWritten(_ info: stat) -> Int { info.st_mtim.tv_sec }
    #endif
}

import Foundation
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// The file an export is written to, a video or a single picture: a hidden file in the destination folder while the
/// encoder works, moved to its real name once it is complete.
///
/// A file under the real name is therefore always a whole video, and a save that fails or
/// is stopped leaves nothing. The move never replaces anything: if the name is taken, the
/// file becomes `name-2.mp4`, then `name-3.mp4`, and so on. Volumes that cannot rename
/// without replacing, such as some network shares, get the nearest thing: see
/// `renameOverPlaceholder(to:)`.
///
/// The destination folder is held open from the start. An export can take minutes, and in
/// that time the folder can be renamed, or something else can take its path. The check,
/// the move and the removal all go through the open folder, so the video ends up in the
/// folder the save started in or nowhere. The encoder is the exception, because it only
/// takes a path: give it `temporaryURL` when it starts, and check `temporary` once it has
/// opened its file.
final class OutputFile: Sendable {
    static let fileExtension = "mp4"
    static let pictureExtension = "png"
    /// The longest name taken, in UTF-8 bytes, which leaves room for a number and the extension.
    static let maxNameLength = 200

    enum State { case missing, file, somethingElse }

    /// Opens a folder to save a file of that name into.
    typealias Opening =
        @Sendable (_ folder: URL, _ name: String, _ numbersTakenNames: Bool) throws(ExportError) -> OutputFile

    struct Saved: Equatable, Sendable {
        /// Where the file is now, in the folder as it is named now.
        var url: URL
        /// The file's name, with its number if it got one, and its extension.
        var name: String
        var bytes: Int
    }

    /// The unfinished file's name in the folder: hidden, and different for every save.
    let temporaryName: String
    private let name: String
    private let fileExtension: String
    private let openedAt: URL
    let folder: Int32
    private let usesExclusiveRename: Bool
    private let highestNumber: Int
    private let remove: @Sendable (Int32, String) -> Void
    /// The unfinished file, open to hold the lock on it. See `lockAndMark(_:in:)`.
    private let locked = Mutex<Int32?>(nil)

    /// - Parameters:
    ///   - folder: An existing folder. A link to one is followed.
    ///   - name: The file's name without its extension.
    ///   - fileExtension: What the name ends in.
    ///   - numbersTakenNames: Whether a name that is taken gets a number. If not, the move fails.
    ///   - usesExclusiveRename: `false` in tests, to move the file the way it is moved on
    ///     a volume that cannot rename without replacing.
    ///   - remove: Removes the unfinished file from the folder. Tests replace it with a disk
    ///     that does not answer.
    init(
        in folder: URL, name: String, fileExtension: String = OutputFile.fileExtension, numbersTakenNames: Bool = true,
        usesExclusiveRename: Bool = true, remove: @escaping @Sendable (Int32, String) -> Void = { unlinkat($0, $1, 0) }
    ) throws(ExportError) {
        guard Self.isValid(name) else { throw .invalidFileName }
        guard folder.isFileURL else { throw .destinationUnavailable("it is not a file location") }
        // O_NONBLOCK keeps a FIFO at the path from blocking the open; it then fails O_DIRECTORY.
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw .destinationUnavailable(String(cString: strerror(errno))) }
        // The name is part of the hidden file's name, and that file is made and removed
        // here. A folder that cannot be written to, or a volume that cannot store the
        // name, is so found out now and not after the whole video has been encoded.
        let temporaryName = ".\(name).\(UUID().uuidString).\(fileExtension)"
        let probe = openat(descriptor, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard probe >= 0 else {
            let code = errno
            close(descriptor)
            throw .destinationUnavailable(String(cString: strerror(code)))
        }
        close(probe)
        unlinkat(descriptor, temporaryName, 0)
        self.folder = descriptor
        self.openedAt = folder
        self.name = name
        self.fileExtension = fileExtension
        self.temporaryName = temporaryName
        self.usesExclusiveRename = usesExclusiveRename
        self.remove = remove
        highestNumber = numbersTakenNames ? 10_000 : 1
    }

    deinit {
        unlock()
        close(folder)
    }

    /// The path for the encoder, in the folder as it is named now.
    var temporaryURL: URL { folderURL.appendingPathComponent(temporaryName) }

    /// What is in the unfinished file's place in the folder. A link counts as something else.
    var temporary: State {
        var info = stat()
        guard fstatat(folder, temporaryName, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .missing : .somethingElse
        }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) ? .file : .somethingElse
    }

    /// Marks the unfinished file as ClipCut's, for a later export to remove if this one never
    /// gets to. Call it once the encoder has made the file.
    func markAsUnfinished() {
        locked.withLock { file in
            if file == nil { file = Self.lockAndMark(temporaryName, in: folder) }
        }
    }

    /// Closes the file, which gives back the lock and, once the file is removed, its space.
    private func unlock() {
        locked.withLock { file in
            if let file { close(file) }
            file = nil
        }
    }

    /// Writes the whole unfinished file at once. A video is written by the encoder instead.
    func write(_ data: Data) throws(ExportError) {
        let descriptor = openat(
            folder, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw .writing(errno) }
        defer { close(descriptor) }
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                rest = rest.dropFirst(count)
            } else if errno != EINTR {
                throw .writing(errno)
            }
        }
    }

    /// Moves the finished file to its name, or to the first numbered name that is free.
    ///
    /// Throws `destinationChanged` if the encoder's file is not in the folder, which means
    /// it was written somewhere else or replaced. The unfinished file is left for `discard()`
    /// when this throws.
    ///
    /// - Parameter whenChecked: Called in tests after the file is checked and before it is
    ///   renamed, to change what is in the folder in between.
    func moveIntoPlace(highestNumber: Int? = nil, whenChecked: (() -> Void)? = nil) throws(ExportError) -> Saved {
        // Opened without following a link, so what is flushed and measured is a file in this folder.
        let descriptor = openat(folder, temporaryName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ENOENT || errno == ELOOP ? .destinationChanged : .writing(errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .writing(errno) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw .destinationChanged }
        // The whole video reaches the drive before its name does, so a power cut never
        // leaves a damaged file under the real name.
        guard Self.flushToDisk(descriptor) else { throw .writing(errno) }
        whenChecked?()

        for number in 1...max(1, highestNumber ?? self.highestNumber) {
            let candidate = (number == 1 ? name : "\(name)-\(number)") + "." + fileExtension
            let failure = usesExclusiveRename ? renameExclusively(to: candidate) : renameOverPlaceholder(to: candidate)
            switch failure {
            case 0:
                // The file under the name must be the one that was flushed, not something
                // that took its place just before the rename.
                var moved = stat()
                guard fstatat(folder, candidate, &moved, AT_SYMLINK_NOFOLLOW) == 0, moved.st_dev == info.st_dev,
                    moved.st_ino == info.st_ino
                else { throw .destinationChanged }
                Self.removeMark(from: descriptor)
                unlock()
                // Best effort: the new name reaches the drive too. Not every volume can do this.
                fsync(folder)
                let url = folderURL.appendingPathComponent(candidate)
                return Saved(url: url, name: candidate, bytes: Int(info.st_size))
            case EEXIST:
                continue
            case ENOENT:
                throw .destinationChanged
            default:
                throw .writing(failure)
            }
        }
        throw .namesTaken
    }

    /// Removes the unfinished file. Does nothing once it has been moved into place.
    func discard() {
        remove(folder, temporaryName)
        unlock()
    }

    /// Opens a folder to save into, as `open` does it, and waits for its disk no longer than
    /// `limit`. A file that is opened after that is let go of again, and leaves nothing.
    static func opened(
        within limit: Duration, _ open: @escaping @Sendable () throws(ExportError) -> OutputFile
    ) async throws(ExportError) -> OutputFile {
        let opened = await ExportPulse.askDisk(limit: limit) { Result(catching: open) }
        guard let opened else {
            throw Task.isCancelled ? .cancelled : .destinationUnavailable("its disk does not answer")
        }
        return try opened.get()
    }

    /// Removes the unfinished file, and waits for it no longer than `limit`, also when the
    /// task is cancelled. A disk that answers later removes the file then, if ClipCut
    /// is still running.
    func discard(within limit: Duration) async {
        _ = await ExportPulse.askDisk(limit: limit, onceCancelled: limit) { self.discard() }
    }

    /// One plain file name: not empty, not hidden, no path separator, control character or
    /// line break.
    ///
    /// The dot and the separator are looked for as bytes. As characters they can hide: a
    /// `/` followed by a combining accent is one character that does not equal `/`.
    static func isValid(_ name: String) -> Bool {
        let bytes = name.utf8
        guard let first = bytes.first, bytes.count <= maxNameLength, first != UInt8(ascii: "."),
            !bytes.contains(UInt8(ascii: "/"))
        else { return false }
        return !name.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: true
            default: false
            }
        }
    }

    /// Where the folder is now, which follows a rename made since it was opened. Where the
    /// system cannot say, where it was opened.
    private var folderURL: URL {
        #if canImport(Darwin)
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(folder, F_GETPATH, &path) == 0 {
                let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self), isDirectory: true)
            }
        #endif
        return openedAt
    }

    /// Renames in one step that fails with `EEXIST` if the name is taken. Returns the error
    /// number, or 0.
    private func renameExclusively(to candidate: String) -> Int32 {
        #if canImport(Darwin)
            if renameatx_np(folder, temporaryName, folder, candidate, UInt32(RENAME_EXCL)) == 0 { return 0 }
            // Some volumes, such as network shares, cannot rename without replacing.
            if errno != ENOTSUP && errno != EINVAL { return errno }
        #endif
        return renameOverPlaceholder(to: candidate)
    }

    /// For volumes without an exclusive rename: takes the name with an empty file, which
    /// fails with `EEXIST` if anything is there, then renames over that file.
    ///
    /// Between the two steps the name holds an empty file, and whatever replaced that file
    /// in the same instant would be replaced in turn. Such volumes offer nothing closer:
    /// the ones without an exclusive rename have no hard links either.
    private func renameOverPlaceholder(to candidate: String) -> Int32 {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let placeholder = openat(folder, candidate, flags, 0o600)
        guard placeholder >= 0 else { return errno }
        close(placeholder)
        if renameat(folder, temporaryName, folder, candidate) == 0 { return 0 }
        let failure = errno
        unlinkat(folder, candidate, 0)
        return failure
    }

    /// Asks the drive itself to store the file. On macOS `fsync` only reaches the drive's
    /// cache, so it is used only where the volume cannot do more. After any other failure
    /// a second try could report success for data that was lost.
    private static func flushToDisk(_ descriptor: Int32) -> Bool {
        #if canImport(Darwin)
            if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
            guard errno == ENOTSUP || errno == ENOTTY || errno == EINVAL else { return false }
        #endif
        return fsync(descriptor) == 0
    }
}

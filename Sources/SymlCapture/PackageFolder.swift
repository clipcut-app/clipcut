import Foundation
import SymlCore
import Synchronization

/// The folders of a package that is being recorded, held open from the moment they are made.
///
/// A path can come to mean something else while a recording runs: the user can rename the
/// package, and someone who can write to the folder it is in can put a link in its place.
/// So everything the recorder creates or removes after `mkdir` goes through these
/// descriptors, which always mean the folders this recording made. The movie is the
/// exception, because AVAssetWriter only takes a path: the path is checked before the
/// writer starts, and the movie is checked before the project that names it is saved.
///
/// A package that a recording cut short left behind is opened the same way, to write the
/// project it is missing.
final class PackageFolder: Sendable {
    static let mediaName = "media"
    static let movieName = "screen.mov"
    static let eventsName = "events.jsonl"
    /// The packages this run of the app is recording into, and those whose movie writer was
    /// given up before it ended the movie and may still write.
    private static let beingWritten = Mutex<Set<Identity>>([])

    let url: URL
    private let root: Int32
    private let media: Int32
    private let identity: Identity
    /// The media folder was empty and has been removed.
    private let mediaIsRemoved = Atomic(false)

    enum MovieState { case missing, file, somethingElse }

    private struct Identity: Hashable {
        var device: UInt64
        var node: UInt64

        init?(_ status: Int32, _ info: stat) {
            guard status == 0 else { return nil }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            node = UInt64(truncatingIfNeeded: info.st_ino)
        }

        init?(of descriptor: Int32) {
            var info = stat()
            self.init(fstat(descriptor, &info), info)
        }
    }

    /// Makes the package folder and its media folder, readable by this user only.
    ///
    /// `mkdir` fails if anything is at the path, a symbolic link included, so a recording
    /// never follows a link or writes into a folder that was already there. A recording can
    /// show anything that was on screen, so only the user who made it can open the package.
    ///
    /// `whenMade` runs straight after `mkdir`, so a test can change what is at the path.
    init(creatingAt url: URL, whenMade: () -> Void = {}) throws(RecordingError) {
        guard url.isFileURL, url.pathExtension == ProjectFile.packageExtension else {
            throw .cannotCreatePackage("the destination must be a folder ending in .\(ProjectFile.packageExtension)")
        }
        guard mkdir(url.path, 0o700) == 0 else {
            let code = errno
            throw code == EEXIST ? .destinationExists : .cannotCreatePackage(String(cString: strerror(code)))
        }
        whenMade()
        guard let root = Self.openOwnFolder(in: AT_FDCWD, url.path) else {
            // Some network shares give a new folder another owner or mode. It may also not be
            // the one made above: this takes only an empty folder, and never follows a link.
            rmdir(url.path)
            throw .cannotCreatePackage("the new folder is not this user's own, or is open to other users")
        }
        guard let identity = Identity(of: root), mkdirat(root, Self.mediaName, 0o700) == 0,
            let media = Self.openOwnFolder(in: root, Self.mediaName)
        else {
            Self.removeFolders(root: root, path: url.path)
            close(root)
            throw .cannotCreatePackage("its media folder could not be made")
        }
        self.url = url
        self.root = root
        self.media = media
        self.identity = identity
        Self.beingWritten.withLock { _ = $0.insert(identity) }
    }

    /// Opens the folders of a package that is already there. `nil` if it is not a package's
    /// folder with a media folder in it. The media folder may not be a link.
    init?(opening package: URL) {
        let url = package.resolvingSymlinksInPath()
        // In capitals as well, as macOS opens it.
        guard url.isFileURL, ProjectFile.readableExtensions.contains(url.pathExtension.lowercased()),
            let root = Self.openFolder(in: AT_FDCWD, url.path)
        else { return nil }
        guard let identity = Identity(of: root), let media = Self.openFolder(in: root, Self.mediaName) else {
            close(root)
            return nil
        }
        self.url = url
        self.root = root
        self.media = media
        self.identity = identity
    }

    deinit {
        close(media)
        close(root)
    }

    /// The path handed to the movie writer.
    var movieURL: URL { url.appendingPathComponent(Self.mediaName).appendingPathComponent(Self.movieName) }

    /// Whether a recording made by this run of the app is, or may still be, writing to the package.
    var isBeingWritten: Bool { Self.beingWritten.withLock { $0.contains(identity) } }

    /// The same for the package at `url`, also through a link, without opening it.
    static func isBeingWritten(at url: URL) -> Bool {
        var info = stat()
        guard url.isFileURL, let identity = Identity(stat(url.path, &info), info) else { return false }
        return beingWritten.withLock { $0.contains(identity) }
    }

    /// The recording has ended, and its movie writer with it. Never called for a writer that
    /// was given up, so its package counts as being written until the app quits.
    func endWriting() {
        Self.beingWritten.withLock { _ = $0.remove(identity) }
    }

    /// Whether the package's path still leads to the folders this recording made.
    var isAtItsPath: Bool {
        var info = stat()
        guard Self.isAt(url.path, root),
            let inPackage = Identity(fstatat(root, Self.mediaName, &info, AT_SYMLINK_NOFOLLOW), info)
        else { return false }
        return inPackage == Identity(fstat(media, &info), info)
    }

    /// Whether `path` leads to the folder held as `root`, and not through a link.
    private static func isAt(_ path: String, _ root: Int32) -> Bool {
        var info = stat()
        guard let atPath = Identity(lstat(path, &info), info) else { return false }
        return atPath == Identity(fstat(root, &info), info)
    }

    /// Where the package is now, also after it was moved or renamed. `nil` once it is gone.
    var currentURL: URL? {
        if Self.isAt(url.path, root) { return url }
        #if canImport(Darwin)
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(root, F_GETPATH, &buffer) == 0 else { return errno == ENOENT ? nil : url }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // For a folder that has been removed the system can still give its last path, which
            // then leads nowhere or to something else. One that cannot be looked at is there.
            var info = stat()
            let exists = lstat(path, &info) == 0 ? Self.isAt(path, root) : errno != ENOENT && errno != ENOTDIR
            return exists ? URL(filePath: path, directoryHint: .isDirectory) : nil
        #else
            return nil
        #endif
    }

    /// What is in the movie's place in the media folder. A link counts as something else.
    var movie: MovieState {
        var info = stat()
        guard fstatat(media, Self.movieName, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return errno == ENOENT ? .missing : .somethingElse
        }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) ? .file : .somethingElse
    }

    /// Whether anything, also a link, is in the project's place.
    var hasProject: Bool {
        var info = stat()
        return fstatat(root, ProjectFile.fileName, &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
    }

    /// Lets only this user read the movie. The writer creates it with the default mode.
    func makeMoviePrivate() {
        // Opened without following a link, so the mode is set on the file in this folder or on nothing.
        let descriptor = openat(media, Self.movieName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        fchmod(descriptor, 0o600)
        close(descriptor)
    }

    /// Writes `project.json` into the package: a new file under another name first, then a
    /// rename, so a reader never finds half a project. Fails if there is a project already, unless
    /// it is `replacing` one: a recording's own project is the right one for its movie.
    ///
    /// The other name is a new one each time, so a file that a crash left half-written is
    /// never in the way. It is one that the editor clears up.
    func writeProject(_ data: Data, replacing: Bool) throws(RecordingError) {
        let partialName = ".\(ProjectFile.fileName).\(UUID().uuidString).partial"
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let descriptor = openat(root, partialName, flags, 0o600)
        guard descriptor >= 0 else { throw .writeFailed(String(cString: strerror(errno))) }
        var failure = Self.writeAll(data, to: descriptor)
        if failure == nil, fsync(descriptor) != 0 { failure = errno }
        close(descriptor)
        if failure == nil { failure = putInPlace(partialName, replacing: replacing) }
        if let failure {
            unlinkat(root, partialName, 0)
            throw .writeFailed(String(cString: strerror(failure)))
        }
    }

    /// Renames a file to `project.json`. Returns the error number if that fails, or if
    /// something has that name and is not to be replaced.
    private func putInPlace(_ name: String, replacing: Bool) -> Int32? {
        if !replacing {
            #if canImport(Darwin)
                let flags = UInt32(RENAME_EXCL)
                if renameatx_np(root, name, root, ProjectFile.fileName, flags) == 0 { return nil }
                // Some volumes, such as exFAT drives, cannot check and rename in one step.
                guard errno == ENOTSUP || errno == EINVAL else { return errno }
            #endif
            if hasProject { return EEXIST }
        }
        return renameat(root, name, root, ProjectFile.fileName) == 0 ? nil : errno
    }

    /// Writes all of `data`, and returns the error number if that fails.
    static func writeAll(_ data: Data, to descriptor: Int32) -> Int32? {
        data.withUnsafeBytes { bytes -> Int32? in
            var offset = 0
            while offset < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return count < 0 ? errno : EIO }
                offset += count
            }
            return nil
        }
    }

    /// Makes a new events file in the package, readable by this user only. `nil` if it
    /// cannot be made, or something is already there.
    func makeEventsFile() -> EventsFile? {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let descriptor = openat(root, Self.eventsName, flags, 0o600)
        return descriptor >= 0 ? EventsFile(descriptor: descriptor) : nil
    }

    /// Makes a file in the package and removes its name, so it is gone once it is closed.
    /// `nil` if either fails.
    func makeUnnamedFile() -> Int32? {
        let name = ".\(UUID().uuidString).reserved"
        let descriptor = openat(root, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard unlinkat(root, name, 0) == 0 else {
            close(descriptor)
            // Some volumes refuse to remove a file that is open. One left behind would keep
            // Discard from removing the package.
            unlinkat(root, name, 0)
            return nil
        }
        return descriptor
    }

    /// Cuts the events file down to its first `length` bytes, if it still has the `size` it
    /// had when it was read. `true` if it has that length afterwards.
    func cutEvents(from size: Int, to length: Int) -> Bool {
        let descriptor = openat(root, Self.eventsName, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return false }
        // Another recovery of the package may have cut it already.
        if info.st_size == off_t(length) { return true }
        return info.st_size == off_t(size) && ftruncate(descriptor, off_t(length)) == 0
    }

    /// Removes the events file. Only for a recording that made one.
    func removeEvents() {
        unlinkat(root, Self.eventsName, 0)
    }

    /// Removes the movie. Only for a recording whose own writer made one.
    func removeMovie() {
        unlinkat(media, Self.movieName, 0)
    }

    /// Removes the files a recording writes, then the folders, and returns where the package
    /// is if it is still there.
    ///
    /// Leaves the whole package as it is when it is no longer at its path, since whoever
    /// moved it may want it, and when something that is not the recording's is in it. The
    /// movie goes first, so one that cannot be removed leaves a whole recording as well.
    func removeRecording() -> URL? {
        guard isWholeAtItsPath, holdsOnlyTheRecording, removeFiles() else { return currentURL }
        removeFolders()
        return currentURL
    }

    /// Moves the whole package to the Trash, and returns where it is then, if macOS says.
    ///
    /// The Trash only takes a path, so what went there is looked at afterwards. Something else
    /// that had come to the package's path is put back.
    func moveToTrash() throws(RecoveryError) -> URL? {
        guard isAtItsPath else { throw .trashFailed("it was moved") }
        var inTrash: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &inTrash)
        } catch {
            throw .trashFailed(Recorder.brief(error))
        }
        guard let place = inTrash as URL? else { return nil }
        var info = stat()
        // The sandbox can keep Syml from looking there. That says nothing against it.
        if let moved = Identity(lstat(place.path, &info), info), moved != identity {
            let isBack = Self.putBack(place.path, to: url.path)
            throw .trashFailed("something else was at its path\(isBack ? "" : ", and is in the Trash now")")
        }
        return place
    }

    /// Renames what is at `path`, unless something is at `original` by now.
    private static func putBack(_ path: String, to original: String) -> Bool {
        if renamex_np(path, original, UInt32(RENAME_EXCL)) == 0 { return true }
        // As in `putInPlace`.
        guard errno == ENOTSUP || errno == EINVAL else { return false }
        var info = stat()
        guard lstat(original, &info) != 0, errno == ENOENT else { return false }
        return rename(path, original) == 0
    }

    /// Removes the files a recording writes and leaves the folders. `false` if the movie
    /// could not be removed, which leaves the other files as well.
    @discardableResult func removeFiles() -> Bool {
        guard unlinkat(media, Self.movieName, 0) == 0 || errno == ENOENT else { return false }
        for name in [ProjectFile.fileName, Self.eventsName] { unlinkat(root, name, 0) }
        for folder in [media, root] {
            for name in Self.names(in: folder) ?? [] where Self.isTheSystems(name) { unlinkat(folder, name, 0) }
        }
        return true
    }

    /// Like `isAtItsPath`, but a media folder that has been removed is not missed.
    private var isWholeAtItsPath: Bool {
        mediaIsRemoved.load(ordering: .relaxed) ? Self.isAt(url.path, root) : isAtItsPath
    }

    private var holdsOnlyTheRecording: Bool {
        guard let inRoot = Self.names(in: root) else { return false }
        guard let inMedia = mediaIsRemoved.load(ordering: .relaxed) ? [] : Self.names(in: media) else { return false }
        let own = [Self.mediaName, ProjectFile.fileName, Self.eventsName]
        return inRoot.allSatisfy { own.contains($0) || Self.isTheSystems($0) }
            && inMedia.allSatisfy { $0 == Self.movieName || Self.isTheSystems($0) }
    }

    /// Files macOS adds by itself: the Finder's, when someone looks into the package, and
    /// those that keep a file's attributes on a volume that has no room for them.
    private static func isTheSystems(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") }

    /// The names in a folder, or `nil` if it cannot be read.
    private static func names(in folder: Int32) -> [String]? {
        // Opened again, because reading moves a position that copies of a descriptor share.
        let descriptor = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Removes the two folders if they are empty.
    func removeFolders() {
        if Self.removeFolders(root: root, path: url.path) { mediaIsRemoved.store(true, ordering: .relaxed) }
    }

    /// Returns whether the media folder was removed.
    @discardableResult private static func removeFolders(root: Int32, path: String) -> Bool {
        let removedMedia = unlinkat(root, mediaName, AT_REMOVEDIR) == 0
        // A folder can only be removed through the folder it is in, so this one goes by
        // path, and only while the path still means the folder made here.
        if isAt(path, root) { rmdir(path) }
        return removedMedia
    }

    /// Opens a folder without following a link.
    private static func openFolder(in directory: Int32, _ name: String) -> Int32? {
        // O_NONBLOCK keeps a FIFO at the path from blocking the open; it then fails O_DIRECTORY.
        let descriptor = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        return descriptor >= 0 ? descriptor : nil
    }

    /// Opens a folder without following a link, and keeps it only if it is this user's and
    /// closed to everyone else, as the folder just made is.
    private static func openOwnFolder(in directory: Int32, _ name: String) -> Int32? {
        guard let descriptor = openFolder(in: directory, name) else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
            info.st_uid == geteuid(), info.st_mode & 0o077 == 0 || ignoresOwnership(descriptor)
        else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Whether the folder is on a volume that keeps no owners or modes, such as an exFAT
    /// drive. Every folder there reads as open to all, and nothing on it can be private.
    private static func ignoresOwnership(_ descriptor: Int32) -> Bool {
        #if canImport(Darwin)
            var volume = statfs()
            return fstatfs(descriptor, &volume) == 0 && volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0
        #else
            return false
        #endif
    }
}

import ClipCutCore
import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Why a project could not be opened in the editor. Each has its own alert.
enum EditorOpenFailure: Error, Equatable {
    /// Written by a newer ClipCut.
    case newerVersion
    /// Missing, damaged, refused, or not a package at all.
    case unreadable
}

/// A project package held open by an editor window.
///
/// The package folder is opened once, and every later read and write of `project.json`
/// goes through that descriptor. If the package is renamed while the window is open,
/// edits follow it, and nothing that later appears at the old path receives them.
final class EditorPackage: Sendable {
    /// A package with its project read and checked.
    struct Opened: Sendable {
        var package: EditorPackage
        var project: Project
        /// The movie the project names is not in the package, or is not a file.
        var isMediaMissing: Bool
    }

    struct WriteError: Error, Equatable {
        var code: Int32
    }

    /// Which folder on which volume a package is, whatever path reaches it: a link, another
    /// letter case, or a new name after a rename all give the same identity.
    struct Identity: Hashable, Sendable {
        var device: UInt64
        var node: UInt64

        init?(_ status: Int32, _ info: stat) {
            guard status == 0 else { return nil }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            node = UInt64(truncatingIfNeeded: info.st_ino)
        }

        /// The identity of whatever is at `url` now, following links.
        init?(of url: URL) {
            var info = stat()
            self.init(stat(url.path, &info), info)
        }
    }

    /// Where the package was when it was opened.
    let url: URL
    let identity: Identity
    private let root: Int32

    /// Where the package is now, which follows a rename made while it is open. Where the
    /// system cannot say, where it was opened.
    var currentURL: URL {
        #if canImport(Darwin)
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(root, F_GETPATH, &path) == 0 {
                let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self), isDirectory: true)
            }
        #endif
        return url
    }

    /// The recording's name, which is the package's name without its extension.
    var name: String { currentURL.deletingPathExtension().lastPathComponent }

    private init(url: URL, root: Int32, identity: Identity) {
        self.url = url
        self.root = root
        self.identity = identity
    }

    deinit {
        close(root)
    }

    /// Opens the package at `url` and reads its project. Reads the whole file and
    /// migrates it, so call it off the main thread.
    static func open(_ url: URL) throws(EditorOpenFailure) -> Opened {
        let root = openFolder(url.path)
        guard root >= 0 else { throw .unreadable }
        var info = stat()
        guard let identity = Identity(fstat(root, &info), info) else {
            close(root)
            throw .unreadable
        }
        let package = EditorPackage(url: url, root: root, identity: identity)
        let project: Project
        do {
            project = try ProjectFile.decode(try package.readProject())
        } catch ProjectFileError.newerVersion {
            throw .newerVersion
        } catch {
            throw .unreadable
        }
        return Opened(package: package, project: project, isMediaMissing: !package.hasFile(at: project.recording.video))
    }

    /// Opens the folder the package is in, whatever its path is by now. Fails where the
    /// sandbox lets ClipCut into the package only.
    func openParent() -> Int32 {
        openat(root, "..", O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    }

    /// Writes `project.json`: a new file under another name first, then a rename, so the
    /// project on disk is always whole. Each write has a name of its own, so two writers on
    /// one package never rename each other's half-written file into place.
    ///
    /// A project that `open` would refuse, because it is invalid or its file would be over
    /// the size limit, is not written, and the project on disk stays as it was.
    func write(_ project: Project) throws(WriteError) {
        try write(project, limit: ProjectFile.maxSize)
    }

    /// `write`, with the size limit smaller in tests.
    func write(_ project: Project, limit: Int) throws(WriteError) {
        guard project.validate().isEmpty else { throw WriteError(code: EINVAL) }
        let data: Data
        do {
            data = try ProjectFile.encode(project)
        } catch {
            throw WriteError(code: EINVAL)
        }
        guard data.count <= limit else { throw WriteError(code: EFBIG) }
        let partialName = ".project.json.\(UUID().uuidString).partial"
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let descriptor = openat(root, partialName, flags, 0o600)
        guard descriptor >= 0 else { throw WriteError(code: errno) }
        var failure: Int32?
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = writeBytes(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    failure = count < 0 ? errno : EIO
                    return
                }
                offset += count
            }
        }
        if failure == nil, !flushToDisk(descriptor) { failure = errno }
        close(descriptor)
        if failure == nil, renameat(root, partialName, root, ProjectFile.fileName) != 0 { failure = errno }
        if let failure {
            unlinkat(root, partialName, 0)
            throw WriteError(code: failure)
        }
    }

    /// Deletes half-written project files that a crash or power loss left behind.
    ///
    /// Only files untouched for `age` go: another ClipCut, or another Mac on a shared
    /// volume, may be part way through a write, and a write takes seconds at most.
    func removeLeftoverParts(olderThan age: TimeInterval = 3600, now: Date = Date()) {
        let cutoff = now.timeIntervalSince1970 - age
        // Listed and deleted through the held folder, never its path, so a folder swapped
        // in at the old path is never touched and this package's own leftovers are found.
        for name in leftoverPartNames() {
            var info = stat()
            guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            #if canImport(Darwin)
                let modified = info.st_mtimespec.tv_sec
            #else
                let modified = info.st_mtim.tv_sec
            #endif
            guard Double(modified) < cutoff else { continue }
            unlinkat(root, name, 0)
        }
    }

    /// The part-file names in the package folder, read through the held descriptor. Only
    /// matching names are kept, so a folder with a great many entries costs no memory.
    private func leftoverPartNames() -> [String] {
        // A new open of the folder, so the listing has its own position.
        let descriptor = openat(root, ".", O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        guard let folder = fdopendir(descriptor) else {
            close(descriptor)
            return []
        }
        defer { closedir(folder) }
        var names: [String] = []
        while let entry = readdir(folder) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { field in
                field.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: field.pointee)) {
                    String(validatingCString: $0)
                }
            }
            if let name, Self.isLeftoverPart(name) { names.append(name) }
        }
        return names
    }

    /// Whether `name` is a part file `write` makes: `.project.json.<UUID>.partial`.
    static func isLeftoverPart(_ name: String) -> Bool {
        let prefix = ".project.json."
        let suffix = ".partial"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        return middle.count == 36 && UUID(uuidString: String(middle)) != nil
    }

    /// The folder the package is in, as the status line names it.
    static func folderName(of package: URL, home: String = CaptureEngine.home) -> SaveFolderName {
        SaveFolderName(package.deletingLastPathComponent().standardizedFileURL, home: home)
    }

    /// Reads `project.json` through the held folder, without following a link, and never
    /// more than the size limit.
    private func readProject() throws -> Data {
        // O_NONBLOCK keeps a FIFO from blocking the open; it does not affect regular files.
        let descriptor = openat(root, ProjectFile.fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw EditorOpenFailure.unreadable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            Int(info.st_size) <= ProjectFile.maxSize
        else { throw EditorOpenFailure.unreadable }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= ProjectFile.maxSize {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw EditorOpenFailure.unreadable
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[..<count])
        }
        guard data.count <= ProjectFile.maxSize else { throw EditorOpenFailure.unreadable }
        return data
    }

    /// Whether a regular file is at `path` inside the package, reached without following links.
    private func hasFile(at path: String) -> Bool {
        guard PackagePath.isSafe(path) else { return false }
        var components = path.split(separator: "/").map(String.init)
        let last = components.removeLast()
        var folder = dup(root)
        guard folder >= 0 else { return false }
        defer { close(folder) }
        for component in components {
            let next = openat(folder, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return false }
            close(folder)
            folder = next
        }
        var info = stat()
        return fstatat(folder, last, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }
}

// The type's own `open` and `write` hide the system calls inside it.
private func openFolder(_ path: String) -> Int32 {
    // O_NONBLOCK keeps a FIFO at the path from blocking the open; it then fails O_DIRECTORY.
    open(path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
}

/// Asks the drive itself to store the file, so a power cut never leaves a damaged
/// project after the rename. On macOS `fsync` only reaches the drive's cache.
private func flushToDisk(_ descriptor: Int32) -> Bool {
    #if canImport(Darwin)
        if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
    #endif
    return fsync(descriptor) == 0
}

private func writeBytes(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    write(descriptor, bytes, count)
}

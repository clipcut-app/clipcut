import ClipCutCore
import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Gives a file or a package another name in the folder it is in, and never replaces
/// anything there.
///
/// Everything goes through the open folder, so a folder that is moved or swapped meanwhile
/// changes nothing. What is renamed is checked before and after: the thing under the name
/// has to be the one that was asked for.
struct FileRename {
    struct Failure: Error, Equatable {
        var code: Int32
    }

    enum Kind { case file, folder }

    /// The open folder. Whoever made this closes it.
    let folder: Int32
    let kind: Kind
    /// `false` in tests, to rename as on a volume that can't do so without replacing.
    var usesExclusiveRename = true

    /// Which thing in the folder has `name`, without following a link.
    func identity(of name: String) -> EditorPackage.Identity? {
        var info = stat()
        return EditorPackage.Identity(fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW), info)
    }

    /// Renames `name` to the first of `candidates` that is free, and returns that one. The
    /// name it has already counts as free, also in another letter case.
    func move(
        _ name: String, _ identity: EditorPackage.Identity, to candidates: some Sequence<String>
    ) throws(Failure) -> String {
        guard self.identity(of: name) == identity else { throw Failure(code: ENOENT) }
        for candidate in candidates {
            if candidate.utf8.elementsEqual(name.utf8) { return name }
            var failure = renameExclusively(name, to: candidate)
            if failure == EEXIST {
                guard self.identity(of: candidate) == identity else { continue }
                // Its own name in another letter case. Nothing else can be there.
                failure = renameat(folder, name, folder, candidate) == 0 ? 0 : errno
            }
            guard failure == 0 else { throw Failure(code: failure) }
            guard self.identity(of: candidate) == identity else {
                // Something took its place just before the rename. That goes back.
                _ = renameExclusively(candidate, to: name)
                throw Failure(code: ENOENT)
            }
            // Best effort: the new name reaches the drive too. Not every volume can do this.
            fsync(folder)
            return candidate
        }
        throw Failure(code: EEXIST)
    }

    /// Returns the error number, or 0. `EEXIST` if the name is taken.
    private func renameExclusively(_ name: String, to candidate: String) -> Int32 {
        #if canImport(Darwin)
            if usesExclusiveRename {
                if renameatx_np(folder, name, folder, candidate, UInt32(RENAME_EXCL)) == 0 { return 0 }
                // Some volumes, such as network shares, cannot rename without replacing.
                if errno != ENOTSUP && errno != EINVAL { return errno }
            }
        #endif
        return renameOverPlaceholder(name, to: candidate)
    }

    /// Takes the name with something empty, which fails if anything is there, then renames
    /// over that. A folder only ever replaces an empty one. A file would replace whatever
    /// took the empty file's place in the same instant, and such volumes offer nothing closer.
    private func renameOverPlaceholder(_ name: String, to candidate: String) -> Int32 {
        switch kind {
        case .folder:
            guard mkdirat(folder, candidate, 0o700) == 0 else { return errno }
        case .file:
            let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
            let placeholder = openat(folder, candidate, flags, 0o600)
            guard placeholder >= 0 else { return errno }
            close(placeholder)
        }
        if renameat(folder, name, folder, candidate) == 0 { return 0 }
        let failure = errno
        unlinkat(folder, candidate, kind == .folder ? AT_REMOVEDIR : 0)
        return failure
    }
}

extension EditorPackage {
    /// Renames the package where it is now, to `name` or the first of `name 2`, `name 3` and
    /// on that is free, as Finder does. Returns the name it got, without its extension.
    ///
    /// The window goes on reading and writing through the folder it holds, so a rename needs
    /// no pause in either. Waits for the disk, so call it off the main thread.
    @discardableResult
    func rename(to name: String, usesExclusiveRename: Bool = true) throws(FileRename.Failure) -> String {
        // The folder the package is in, whatever its path is by now.
        let parent = openParent()
        guard parent >= 0 else { throw FileRename.Failure(code: errno) }
        defer { close(parent) }
        let suffix = "." + ProjectFile.packageExtension
        let rename = FileRename(folder: parent, kind: .folder, usesExclusiveRename: usesExclusiveRename)
        let moved = try rename.move(
            currentURL.lastPathComponent, identity,
            to: (1...10_000).lazy.map { ($0 == 1 ? name : "\(name) \($0)") + suffix })
        return String(moved.dropLast(suffix.count))
    }
}

extension MP4Saver.Saved {
    /// Renames the file to `name` with its extension, or the first of `name-2`, `name-3` and
    /// on that is free, as a save would name it. Nil when it is no longer where it was saved.
    /// Waits for the disk, so call it off the main thread.
    func renamed(to name: String, usesExclusiveRename: Bool = true) throws(FileRename.Failure) -> Self? {
        let parent = open(
            url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
        guard parent >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw FileRename.Failure(code: errno)
        }
        defer { close(parent) }
        var info = stat()
        // The same look as the file chip's: another size means another file.
        guard fstatat(parent, fileName, &info, AT_SYMLINK_NOFOLLOW) == 0,
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), Int(info.st_size) == bytes,
            let identity = EditorPackage.Identity(0, info)
        else { return nil }
        let rename = FileRename(folder: parent, kind: .file, usesExclusiveRename: usesExclusiveRename)
        let moved = try rename.move(
            fileName, identity, to: (1...10_000).lazy.map { ($0 == 1 ? name : "\(name)-\($0)") + ".mp4" })
        var file = self
        file.url = url.deletingLastPathComponent().appendingPathComponent(moved)
        return file
    }
}

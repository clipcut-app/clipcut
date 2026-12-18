import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

public enum BoundedFileError: Error, Equatable, CustomStringConvertible {
    case notARegularFile
    case tooLarge(limit: Int)
    case unreadable(errno: Int32)

    public var description: String {
        switch self {
        case .notARegularFile: "is not a regular file (links, folders and devices are refused)"
        case .tooLarge(let limit): "is larger than the \(limit)-byte limit"
        case .unreadable(let code): "could not be read (\(String(cString: strerror(code))))"
        }
    }
}

/// Reads files that may have been supplied by someone else.
public enum BoundedFile {
    /// Returns the contents of a regular file of at most `limit` bytes.
    ///
    /// The final path component may not be a symbolic link, the size check and the read
    /// use the same open file, and no more than `limit + 1` bytes are ever read.
    public static func contents(of url: URL, limit: Int) throws(BoundedFileError) -> Data {
        // O_NONBLOCK keeps a FIFO from blocking the open; it does not affect regular files.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ELOOP ? .notARegularFile : .unreadable(errno: errno)
        }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .unreadable(errno: errno) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw .notARegularFile }
        guard Int(info.st_size) <= limit else { throw .tooLarge(limit: limit) }

        // Reserve the size the file had when opened. It can still grow, so reading
        // stops at `limit + 1` bytes whatever the size was.
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let wanted = min(buffer.count - 1, limit - data.count) + 1
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR { continue }
                throw .unreadable(errno: errno)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[..<count])
        }
        guard data.count <= limit else { throw .tooLarge(limit: limit) }
        return data
    }
}

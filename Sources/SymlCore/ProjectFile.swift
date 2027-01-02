import Foundation

public enum ProjectFileError: Error, Equatable, CustomStringConvertible {
    case tooLarge(bytes: Int)
    case malformed(String)
    case unsupportedVersion(Int)
    case newerVersion(Int)
    case invalid([ProjectIssue])
    case pathEscapesPackage(String)
    case unreadable(String)

    public var description: String {
        switch self {
        case .tooLarge:
            "project.json is larger than the \(ProjectFile.maxSize)-byte limit"
        case .malformed(let detail):
            "project.json could not be read: \(detail)"
        case .unsupportedVersion(let version):
            "project format version \(version) is not supported"
        case .newerVersion(let version):
            "project format version \(version) was written by a newer Syml; update to open it"
        case .invalid(let issues):
            "project is invalid:\n" + issues.map { "  \($0)" }.joined(separator: "\n")
        case .pathEscapesPackage(let path):
            "\(path) points outside the project"
        case .unreadable(let reason):
            "project.json \(reason)"
        }
    }
}

/// Reading and writing `project.json`.
///
/// Project files can come from anyone, so decoding is size-limited, migrates old
/// versions, refuses newer ones and validates the result before returning it.
public enum ProjectFile {
    public static let fileName = "project.json"
    public static let packageExtension = "syml"
    /// Recordings made while the app was called ClipCut end in the second one. They are
    /// opened like any other, and no new ones are made.
    public static let readableExtensions = [packageExtension, "clipcut"]
    public static let maxSize = 4 * 1024 * 1024

    public static func decode(_ data: Data) throws(ProjectFileError) -> Project {
        guard data.count <= maxSize else { throw .tooLarge(bytes: data.count) }

        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ProjectFileError.malformed("the top level must be an object")
            }
            object = parsed
        } catch let error as ProjectFileError {
            throw error
        } catch {
            throw .malformed("not valid JSON")
        }

        guard let version = object["formatVersion"] as? Int else {
            throw .malformed("formatVersion is missing")
        }
        if version > Project.currentFormatVersion { throw .newerVersion(version) }
        if version < 1 { throw .unsupportedVersion(version) }

        var steps: [ProjectMigration.Step] = []
        for from in version..<Project.currentFormatVersion {
            guard let step = ProjectMigration.steps[from] else { throw .unsupportedVersion(version) }
            steps.append(step)
        }

        var project: Project
        do {
            let decoder = makeDecoder()
            decoder.userInfo[.projectFormatVersion] = version
            project = try decoder.decode(Project.self, from: data)
        } catch let error as DecodingError {
            throw .malformed(error.summary)
        } catch {
            throw .malformed(String(describing: error))
        }
        // Two parsers read the file, and may each take another one of two repeated keys.
        guard project.formatVersion == version else { throw .malformed("formatVersion has more than one value") }
        // Some parsers take a fraction of a second, which is not written.
        project.createdAt = Date(timeIntervalSince1970: project.createdAt.timeIntervalSince1970.rounded(.down))
        for step in steps { step(&project) }
        project.formatVersion = Project.currentFormatVersion

        let issues = project.validate()
        guard issues.isEmpty else { throw .invalid(issues) }
        return project
    }

    /// Compact JSON with sorted keys, so the same project always gives the same bytes.
    /// The largest valid project fits within `maxSize` this way; indented, it would not.
    ///
    /// Throws `ProjectFileError.tooLarge` rather than return more than `maxSize` bytes,
    /// so nothing Syml writes is refused when read back.
    public static func encode(_ project: Project) throws -> Data {
        try encode(project, maxSize: maxSize)
    }

    static func encode(_ project: Project, maxSize: Int) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(project)
        data.append(0x0A)
        guard data.count <= maxSize else { throw ProjectFileError.tooLarge(bytes: data.count) }
        return data
    }

    public static func load(package: URL) throws -> Project {
        let data: Data
        do {
            data = try BoundedFile.contents(of: package.appendingPathComponent(fileName), limit: maxSize)
        } catch .tooLarge {
            throw ProjectFileError.tooLarge(bytes: maxSize + 1)
        } catch {
            throw ProjectFileError.unreadable(error.description)
        }
        return try decode(data)
    }

    /// Writes nothing if the project is invalid or too large.
    public static func save(_ project: Project, package: URL) throws {
        try save(project, package: package, maxSize: maxSize)
    }

    static func save(_ project: Project, package: URL, maxSize: Int) throws {
        let issues = project.validate()
        guard issues.isEmpty else { throw ProjectFileError.invalid(issues) }
        let data = try encode(project, maxSize: maxSize)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try data.write(to: package.appendingPathComponent(fileName), options: .atomic)
    }

    /// Turns a path from the project into a file URL, refusing any path that leaves the package,
    /// including through symbolic links. The file itself does not have to exist yet.
    public static func resolve(_ relativePath: String, in package: URL) throws -> URL {
        guard PackagePath.isSafe(relativePath) else { throw ProjectFileError.pathEscapesPackage(relativePath) }
        let fileManager = FileManager.default
        let root = package.standardizedFileURL.resolvingSymlinksInPath()
        var current = root
        for component in relativePath.split(separator: "/") {
            let next = current.appendingPathComponent(String(component))
            if (try? fileManager.destinationOfSymbolicLink(atPath: next.path)) != nil {
                // A link must point at something that exists, so its real location can be checked.
                guard fileManager.fileExists(atPath: next.path) else {
                    throw ProjectFileError.pathEscapesPackage(relativePath)
                }
                current = next.resolvingSymlinksInPath()
            } else {
                current = next
            }
        }
        guard current.path.hasPrefix(root.path + "/") else { throw ProjectFileError.pathEscapesPackage(relativePath) }
        return current
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension CodingUserInfoKey {
    fileprivate static let projectFormatVersion = CodingUserInfoKey(rawValue: "projectFormatVersion")!
}

extension Decoder {
    /// Whether the project being read is of `version` or later. Older versions ignored the
    /// keys that `version` added, so those are not read from them, whatever they hold.
    func reads(version: Int) -> Bool {
        (userInfo[.projectFormatVersion] as? Int ?? Project.currentFormatVersion) >= version
    }
}

extension DecodingError {
    var summary: String {
        func path(_ context: Context) -> String {
            let keys = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return keys.isEmpty ? "top level" : String(keys.drop { $0 == "." })
        }
        switch self {
        case .keyNotFound(let key, let context):
            let parent = path(context)
            return parent == "top level" ? "\(key.stringValue) is missing" : "\(parent).\(key.stringValue) is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "\(path(context)) has the wrong type"
        case .dataCorrupted(let context) where context.codingPath.isEmpty:
            return "not valid JSON"
        case .dataCorrupted(let context):
            // The debug description can quote the offending input, so it is not shown.
            return "\(path(context)) has an invalid value"
        @unknown default:
            return "unreadable"
        }
    }
}

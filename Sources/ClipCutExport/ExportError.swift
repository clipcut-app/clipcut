import ClipCutCore

public enum ExportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The project has problems that `Project.validate()` reports. Nothing is exported from it.
    case invalidProject([ProjectIssue])

    public var description: String {
        switch self {
        case .invalidProject(let issues):
            "the project cannot be exported:\n" + issues.map { "  \($0)" }.joined(separator: "\n")
        }
    }
}

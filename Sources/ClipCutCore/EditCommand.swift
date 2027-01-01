/// Every change to a project goes through one of these.
///
/// The editor, the command-line tool and any later automation all apply the same
/// commands, so there is one code path for editing and one place to test it.
public enum EditCommand: Hashable, Sendable, Codable {
    case trim(TimeRange)
    case cut(TimeRange)
    case removeCut(id: String)
    /// Cuts the film in two at a source time and removes nothing. Changes nothing where
    /// there is a split already.
    case split(at: MediaTime)
    case removeSplit(id: String)
    case setBackground(Background)
    case setPadding(Double)
    case setCornerRadius(Double)
    case setShadow(Double)
    case setCursorScale(Double)
    case setCursorSmoothing(Double)
    case setCursorHidesWhenIdle(Bool)
    case setZoomEnabled(Bool)
    case addZoom(range: TimeRange, scale: Double, focus: NormalizedPoint?)
    case removeZoom(id: String)
}

public enum EditError: Error, Equatable, CustomStringConvertible {
    case unknownCut(String)
    case unknownSplit(String)
    case unknownZoom(String)
    case invalid([ProjectIssue])

    public var description: String {
        switch self {
        case .unknownCut(let id): "no cut with id \(id)"
        case .unknownSplit(let id): "no split with id \(id)"
        case .unknownZoom(let id): "no zoom region with id \(id)"
        case .invalid(let issues): issues.map(\.description).joined(separator: "\n")
        }
    }
}

extension Project {
    /// Returns the project with `command` applied. Throws, leaving nothing changed,
    /// if the result would not be a valid project.
    public func applying(_ command: EditCommand) throws(EditError) -> Project {
        var project = self
        switch command {
        case .trim(let range):
            project.timeline.trim = range
        case .cut(let range):
            project.timeline.cuts.append(Timeline.Cut(id: timeline.nextCutID(), range: range))
        case .removeCut(let id):
            guard let index = timeline.cuts.firstIndex(where: { $0.id == id }) else { throw .unknownCut(id) }
            project.timeline.cuts.remove(at: index)
        case .split(let time):
            if !timeline.splits.contains(where: { $0.time == time }) {
                project.timeline.splits.append(Timeline.Split(id: timeline.nextSplitID(), time: time))
            }
        case .removeSplit(let id):
            guard let index = timeline.splits.firstIndex(where: { $0.id == id }) else { throw .unknownSplit(id) }
            project.timeline.splits.remove(at: index)
        case .setBackground(let background):
            project.style.background = background
        case .setPadding(let value):
            project.style.padding = value
        case .setCornerRadius(let value):
            project.style.cornerRadius = value
        case .setShadow(let value):
            project.style.shadow = value
        case .setCursorScale(let value):
            project.cursor.scale = value
        case .setCursorSmoothing(let value):
            project.cursor.smoothing = value
        case .setCursorHidesWhenIdle(let value):
            project.cursor.hideWhenIdle = value
        case .setZoomEnabled(let value):
            project.zoom.isEnabled = value
        case .addZoom(let range, let scale, let focus):
            project.zoom.regions.append(ZoomRegion(id: nextZoomID(), range: range, scale: scale, focus: focus))
        case .removeZoom(let id):
            guard let index = zoom.regions.firstIndex(where: { $0.id == id }) else { throw .unknownZoom(id) }
            project.zoom.regions.remove(at: index)
        }
        let issues = project.validate()
        guard issues.isEmpty else { throw .invalid(issues) }
        return project
    }

    private func nextZoomID() -> String {
        ElementID.next(prefix: "zoom-", existing: zoom.regions.map(\.id))
    }
}

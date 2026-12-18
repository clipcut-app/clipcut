/// A problem found in a project. `path` points at the field, for example `timeline.cuts[2].range`.
public struct ProjectIssue: Hashable, Sendable, Codable, CustomStringConvertible {
    public var path: String
    public var message: String

    public init(_ path: String, _ message: String) {
        self.path = path
        self.message = message
    }

    public var description: String { "\(path): \(message)" }
}

/// Limits that keep a hostile or broken project file from using unbounded time or memory.
public enum ProjectLimits {
    public static let maxDuration = MediaTime(seconds: 24 * 60 * 60)
    public static let maxPixelDimension = 16_384
    public static let maxCuts = 10_000
    public static let maxZoomRegions = 10_000
    public static let maxPathLength = 255
    public static let maxIDLength = 64
}

extension Project {
    /// Every problem in the project. An empty array means it is safe to preview and export.
    public func validate() -> [ProjectIssue] {
        var issues: [ProjectIssue] = []
        func check(_ condition: Bool, _ path: String, _ message: @autoclosure () -> String) {
            if !condition { issues.append(ProjectIssue(path, message())) }
        }
        func checkRange(_ value: Double, _ range: ClosedRange<Double>, _ path: String) {
            check(
                value.isFinite && range.contains(value), path,
                "must be between \(range.lowerBound) and \(range.upperBound)")
        }
        func checkID(_ id: String, _ path: String) {
            check(
                !id.isEmpty && id.count <= ProjectLimits.maxIDLength, path,
                "must be 1 to \(ProjectLimits.maxIDLength) characters")
        }

        check(formatVersion == Self.currentFormatVersion, "formatVersion", "must be \(Self.currentFormatVersion)")

        check(PackagePath.isSafe(recording.video), "recording.video", "must be a relative path inside the project")
        if let events = recording.events {
            check(PackagePath.isSafe(events), "recording.events", "must be a relative path inside the project")
        }
        let dimensions = 1...ProjectLimits.maxPixelDimension
        check(
            dimensions.contains(recording.pixelWidth), "recording.pixelWidth",
            "must be between 1 and \(dimensions.upperBound)")
        check(
            dimensions.contains(recording.pixelHeight), "recording.pixelHeight",
            "must be between 1 and \(dimensions.upperBound)")

        let source = TimeRange(start: .zero, end: timeline.sourceDuration)
        check(
            timeline.sourceDuration > .zero && timeline.sourceDuration <= ProjectLimits.maxDuration,
            "timeline.sourceDuration", "must be more than 0 and at most 24 hours")
        check(!timeline.trim.isEmpty, "timeline.trim", "end must be after start")
        check(
            timeline.trim.start >= .zero && timeline.trim.end <= timeline.sourceDuration,
            "timeline.trim", "must be inside the recording")
        check(
            timeline.cuts.count <= ProjectLimits.maxCuts, "timeline.cuts", "has more than \(ProjectLimits.maxCuts) cuts"
        )
        var cutIDs = Set<String>()
        for (index, cut) in timeline.cuts.enumerated() {
            let path = "timeline.cuts[\(index)]"
            checkID(cut.id, "\(path).id")
            check(cutIDs.insert(cut.id).inserted, "\(path).id", "is used by another cut")
            check(!cut.range.isEmpty, "\(path).range", "end must be after start")
            check(
                cut.range.start >= .zero && cut.range.end <= source.end, "\(path).range", "must be inside the recording"
            )
        }
        if issues.isEmpty {
            check(!timeline.keptSegments.isEmpty, "timeline", "cuts and trim remove the whole recording")
        }

        switch style.background {
        case .solid:
            break
        case .linearGradient(_, _, let angle):
            check(angle.isFinite, "style.background.angle", "must be a number")
        }
        checkRange(style.padding, Style.paddingRange, "style.padding")
        checkRange(style.cornerRadius, Style.cornerRadiusRange, "style.cornerRadius")
        checkRange(style.shadow, Style.shadowRange, "style.shadow")

        checkRange(cursor.scale, CursorSettings.scaleRange, "cursor.scale")
        checkRange(cursor.smoothing, CursorSettings.smoothingRange, "cursor.smoothing")

        check(
            zoom.regions.count <= ProjectLimits.maxZoomRegions, "zoom.regions",
            "has more than \(ProjectLimits.maxZoomRegions) regions")
        var zoomIDs = Set<String>()
        for (index, region) in zoom.regions.enumerated() {
            let path = "zoom.regions[\(index)]"
            checkID(region.id, "\(path).id")
            check(zoomIDs.insert(region.id).inserted, "\(path).id", "is used by another zoom region")
            check(!region.range.isEmpty, "\(path).range", "end must be after start")
            check(
                region.range.start >= .zero && region.range.end <= source.end, "\(path).range",
                "must be inside the recording")
            checkRange(region.scale, ZoomRegion.scaleRange, "\(path).scale")
            if let focus = region.focus {
                checkRange(focus.x, 0...1, "\(path).focus.x")
                checkRange(focus.y, 0...1, "\(path).focus.y")
            }
        }
        return issues
    }
}

/// Paths stored in a project are relative to the project package and may not leave it.
public enum PackagePath {
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= ProjectLimits.maxPathLength else { return false }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return false }
        guard !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

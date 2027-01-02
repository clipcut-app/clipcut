import Foundation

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
    public static let maxDuration = MediaTime(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
    public static let maxPixelDimension = 16_384
    public static let maxCuts = 10_000
    public static let maxSplits = 4_000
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
        func checkRange(_ value: Double, _ range: ClosedRange<Double>, _ path: String, _ message: String) {
            check(value.isFinite && range.contains(value), path, message)
        }
        func checkID(_ id: String, _ path: String) {
            check(
                ElementID.isValid(id), path,
                "must be 1 to \(ProjectLimits.maxIDLength) characters from A-Z, a-z, 0-9, '.', '_' and '-'")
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
        if let pixelsPerPoint = recording.pixelsPerPoint {
            checkRange(
                pixelsPerPoint, Recording.pixelsPerPointRange, "recording.pixelsPerPoint", RangeMessage.pixelsPerPoint)
        }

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
        check(
            timeline.splits.count <= ProjectLimits.maxSplits, "timeline.splits",
            "has more than \(ProjectLimits.maxSplits) splits")
        var splitIDs = Set<String>()
        var splitTimes = Set<MediaTime>()
        for (index, split) in timeline.splits.enumerated() {
            let path = "timeline.splits[\(index)]"
            checkID(split.id, "\(path).id")
            check(splitIDs.insert(split.id).inserted, "\(path).id", "is used by another split")
            check(
                split.time > .zero && split.time < source.end, "\(path).time",
                "must be between the start and end of the recording")
            check(splitTimes.insert(split.time).inserted, "\(path).time", "is the time of another split")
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
        checkRange(style.padding, Style.paddingRange, "style.padding", RangeMessage.padding)
        checkRange(style.cornerRadius, Style.cornerRadiusRange, "style.cornerRadius", RangeMessage.cornerRadius)
        checkRange(style.shadow, Style.shadowRange, "style.shadow", RangeMessage.shadow)

        checkRange(cursor.scale, CursorSettings.scaleRange, "cursor.scale", RangeMessage.cursorScale)
        checkRange(cursor.smoothing, CursorSettings.smoothingRange, "cursor.smoothing", RangeMessage.cursorSmoothing)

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
            checkRange(region.scale, ZoomRegion.scaleRange, "\(path).scale", RangeMessage.zoomScale)
            if let focus = region.focus {
                checkRange(focus.x, 0...1, "\(path).focus.x", RangeMessage.unit)
                checkRange(focus.y, 0...1, "\(path).focus.y", RangeMessage.unit)
            }
        }
        return issues
    }
}

/// Built once, so a file with thousands of out-of-range values does not format each message again.
private enum RangeMessage {
    static let pixelsPerPoint = rangeMessage(Recording.pixelsPerPointRange, pixels: false)
    static let padding = rangeMessage(Style.paddingRange, pixels: true)
    static let cornerRadius = rangeMessage(Style.cornerRadiusRange, pixels: true)
    static let shadow = rangeMessage(Style.shadowRange, pixels: false)
    static let cursorScale = rangeMessage(CursorSettings.scaleRange, pixels: false)
    static let cursorSmoothing = rangeMessage(CursorSettings.smoothingRange, pixels: false)
    static let zoomScale = rangeMessage(ZoomRegion.scaleRange, pixels: false)
    static let unit = rangeMessage(0...1, pixels: false)
}

/// "must be between 0 and 0.284 (0 to 128 px)". Bounds are rounded to three decimal
/// places for reading only: the check uses the exact range. Pass `pixels` for sizes
/// that are fractions of the frame, to add the range in design pixels.
func rangeMessage(_ range: ClosedRange<Double>, pixels: Bool) -> String {
    func decimal(_ value: Double) -> String {
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
    var message = "must be between \(decimal(range.lowerBound)) and \(decimal(range.upperBound))"
    if pixels {
        let low = Int((range.lowerBound * Style.referenceSize).rounded())
        let high = Int((range.upperBound * Style.referenceSize).rounded())
        message += " (\(low) to \(high) px)"
    }
    return message
}

/// IDs of cuts, splits and zoom regions: 1 to 64 ASCII letters, digits, `.`, `_` or `-`.
public enum ElementID {
    public static func isValid(_ id: String) -> Bool {
        (1...ProjectLimits.maxIDLength).contains(id.utf8.count)
            && id.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                    true
                default:
                    false
                }
            }
    }

    /// `prefix` followed by one more than the highest number in use, or the lowest unused
    /// number if the highest is already `Int.max`.
    static func next(prefix: String, existing: [String]) -> String {
        let numbers = Set(
            existing.compactMap { id -> Int? in
                guard id.hasPrefix(prefix), let number = Int(id.dropFirst(prefix.count)), number > 0 else { return nil }
                return number
            })
        if let highest = numbers.max(), highest < Int.max {
            return prefix + String(highest + 1)
        }
        var candidate = 1
        while numbers.contains(candidate) { candidate += 1 }
        return prefix + String(candidate)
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

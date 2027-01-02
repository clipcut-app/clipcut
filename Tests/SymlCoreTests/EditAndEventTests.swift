import Foundation
import Testing

@testable import SymlCore

@Suite struct EditCommandTests {
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(20))

    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    @Test func cutsGetSequentialIDs() throws {
        let edited = try project.applying(.cut(range(2, 3))).applying(.cut(range(5, 6)))
        #expect(edited.timeline.cuts.map(\.id) == ["cut-1", "cut-2"])
        #expect(edited.timeline.outputDuration == .seconds(18))

        let restored = try edited.applying(.removeCut(id: "cut-1"))
        #expect(restored.timeline.cuts.map(\.id) == ["cut-2"])
    }

    @Test func unknownIDsThrow() {
        #expect(throws: EditError.unknownCut("cut-9")) { try project.applying(.removeCut(id: "cut-9")) }
        #expect(throws: EditError.unknownZoom("zoom-9")) { try project.applying(.removeZoom(id: "zoom-9")) }
    }

    @Test func invalidResultsAreRejected() {
        let message = "must be between 0 and 0.284 (0 to 128 px)"
        #expect(throws: EditError.invalid([ProjectIssue("style.padding", message)])) {
            try project.applying(.setPadding(0.9))
        }
        #expect(throws: EditError.invalid([ProjectIssue("timeline.trim", "must be inside the recording")])) {
            try project.applying(.trim(range(1, 25)))
        }
        #expect(throws: EditError.invalid([ProjectIssue("timeline", "cuts and trim remove the whole recording")])) {
            try project.applying(.cut(range(0, 20)))
        }
    }

    @Test func zoomRegions() throws {
        let edited = try project.applying(.setZoomEnabled(true))
            .applying(.addZoom(range: range(4, 6), scale: 2, focus: nil))
            .applying(.addZoom(range: range(8, 9), scale: 1.5, focus: NormalizedPoint(x: 0.5, y: 0.5)))
        #expect(edited.zoom.isEnabled)
        #expect(edited.zoom.regions.map(\.id) == ["zoom-1", "zoom-2"])
        #expect(try edited.applying(.removeZoom(id: "zoom-1")).zoom.regions.map(\.id) == ["zoom-2"])
        #expect(throws: EditError.self) {
            try project.applying(.addZoom(range: range(4, 6), scale: 2, focus: NormalizedPoint(x: 1.5, y: 0)))
        }
    }

    @Test func editingAProjectWithTheLargestCutIDDoesNotTrap() throws {
        var crafted = project
        crafted.timeline.cuts = [Timeline.Cut(id: "cut-\(Int.max)", range: range(1, 2))]
        #expect(crafted.validate().isEmpty)
        #expect(try crafted.applying(.cut(range(3, 4))).timeline.cuts.map(\.id) == ["cut-\(Int.max)", "cut-1"])
    }

    @Test func idsWithControlCharactersAreInvalid() {
        var crafted = project
        crafted.timeline.cuts = [Timeline.Cut(id: "cut-\u{1B}]0;x\u{07}", range: range(1, 2))]
        #expect(crafted.validate().map(\.path) == ["timeline.cuts[0].id"])
    }

    @Test func commandsAreCodable() throws {
        let commands: [EditCommand] = [
            .cut(range(1, 2)), .setBackground(.solid(RGBAColor(red: 1, green: 2, blue: 3))), .setZoomEnabled(true),
        ]
        let data = try JSONEncoder().encode(commands)
        #expect(try JSONDecoder().decode([EditCommand].self, from: data) == commands)
    }
}

@Suite struct InputEventLogTests {
    let header = #"{"format":"syml-events","version":1}"#

    func decode(_ lines: [String]) throws(InputEventLogError) -> [InputEvent] {
        try InputEventLog.decode(Data(lines.joined(separator: "\n").utf8))
    }

    @Test func roundTrips() throws {
        let events: [InputEvent] = [
            InputEvent(time: .zero, kind: .move(x: 10, y: 20)),
            InputEvent(time: .milliseconds(16), kind: .press(.left, x: 10, y: 20)),
            InputEvent(time: .milliseconds(90), kind: .release(.left, x: 11, y: 20)),
            InputEvent(time: .milliseconds(90), kind: .scroll(dx: 0, dy: -3)),
            InputEvent(time: .milliseconds(120), kind: .cursorShape("iBeam")),
        ]
        #expect(try InputEventLog.decode(InputEventLog.encode(events)) == events)
    }

    @Test func readsTheDocumentedFormat() throws {
        let events = try decode([
            header,
            #"{"t":0,"type":"move","x":100.5,"y":200}"#,
            #"{"t":16000000,"type":"press","button":"left","x":100.5,"y":200}"#,
            "",
        ])
        #expect(events.count == 2)
        #expect(events[1].kind == .press(.left, x: 100.5, y: 200))
    }

    @Test func recordingsFromBeforeTheNewNameAreRead() throws {
        let events = try decode([#"{"format":"clipcut-events","version":1}"#, #"{"t":0,"type":"move","x":1,"y":2}"#])
        #expect(events.map(\.kind) == [.move(x: 1, y: 2)])
        #expect(String(decoding: try InputEventLog.encode(events), as: UTF8.self).hasPrefix(header))
        #expect(ProjectFile.readableExtensions == ["syml", "clipcut"])
        #expect(ProjectFile.packageExtension == "syml")
    }

    @Test func headerIsRequired() {
        #expect(throws: InputEventLogError.missingHeader) { try decode([#"{"t":0,"type":"move","x":1,"y":2}"#]) }
        #expect(throws: InputEventLogError.unsupportedVersion(7)) {
            try decode([#"{"format":"syml-events","version":7}"#])
        }
    }

    @Test func badLinesReportTheirNumber() {
        #expect(throws: InputEventLogError.malformedLine(3, "not valid JSON")) {
            try decode([header, #"{"t":0,"type":"move","x":1,"y":2}"#, "{nope"])
        }
        #expect(throws: InputEventLogError.malformedLine(2, "x is missing")) {
            try decode([header, #"{"t":0,"type":"move","y":2}"#])
        }
    }

    @Test func limitsAreTheDocumentedOnes() {
        #expect(InputEventLog.maxSize == 64 * 1024 * 1024)
        #expect(InputEventLog.maxLineLength == 4096)
        #expect(InputEventLog.maxEvents == 2_000_000)
        #expect(InputEventLog.maxLines == 4_000_000)
        let standard = InputEventLog.Limits.standard
        #expect(standard.size == InputEventLog.maxSize)
        #expect(standard.lineLength == InputEventLog.maxLineLength)
        #expect(standard.events == InputEventLog.maxEvents)
        #expect(standard.lines == InputEventLog.maxLines)
    }

    @Test func publicEntryPointsApplyTheShippedLimits() {
        // The size check comes first, so the zeroed buffer is never read.
        let oversized = Data(count: InputEventLog.maxSize + 1)
        #expect(throws: InputEventLogError.tooLarge(bytes: InputEventLog.maxSize + 1)) {
            try InputEventLog.decode(oversized)
        }
        // The event count is checked before anything is encoded.
        let event = InputEvent(time: .zero, kind: .move(x: 1, y: 2))
        let events = Array(repeating: event, count: InputEventLog.maxEvents + 1)
        #expect(throws: InputEventLogError.tooManyEvents) { try InputEventLog.encode(events) }
    }

    @Test func blankLinesCountTowardTheLineLimit() throws {
        let limits = InputEventLog.Limits(lines: 10)
        // A header and n newlines make n lines: the header and n - 1 blank ones.
        let atLimit = Data((header + String(repeating: "\n", count: 10)).utf8)
        #expect(try InputEventLog.decode(atLimit, limits: limits).isEmpty)
        let overLimit = Data((header + String(repeating: "\n", count: 11)).utf8)
        #expect(throws: InputEventLogError.tooManyLines) { try InputEventLog.decode(overLimit, limits: limits) }
    }

    @Test func refusesToReadTooManyEvents() throws {
        let limits = InputEventLog.Limits(events: 3)
        let line = #"{"t":0,"type":"move","x":1,"y":2}"#
        let three = Data(([header] + Array(repeating: line, count: 3)).joined(separator: "\n").utf8)
        #expect(try InputEventLog.decode(three, limits: limits).count == 3)
        let four = Data(([header] + Array(repeating: line, count: 4)).joined(separator: "\n").utf8)
        #expect(throws: InputEventLogError.tooManyEvents) { try InputEventLog.decode(four, limits: limits) }
    }

    @Test func refusesToReadAFileOverTheSizeLimit() throws {
        let data = try InputEventLog.encode([InputEvent(time: .zero, kind: .move(x: 1, y: 2))])
        #expect(try InputEventLog.decode(data, limits: InputEventLog.Limits(size: data.count)).count == 1)
        #expect(throws: InputEventLogError.tooLarge(bytes: data.count)) {
            try InputEventLog.decode(data, limits: InputEventLog.Limits(size: data.count - 1))
        }
    }

    @Test func longHeaderIsRefused() {
        let padding = String(repeating: " ", count: InputEventLog.maxLineLength)
        #expect(throws: InputEventLogError.missingHeader) {
            try decode([#"{"format":"syml-events","version":1,"x":""# + padding + #""}"#])
        }
    }

    @Test func cursorShapesUseIDCharacters() {
        #expect(throws: InputEventLogError.malformedLine(2, "has an invalid value")) {
            try decode([header, #"{"t":0,"type":"cursor","shape":"a b"}"#])
        }
    }

    @Test func eventsMustBeInTimeOrder() {
        #expect(throws: InputEventLogError.outOfOrder(line: 3)) {
            try decode([header, #"{"t":50,"type":"move","x":1,"y":2}"#, #"{"t":10,"type":"move","x":1,"y":2}"#])
        }
    }

    @Test func refusesNegativeTimes() {
        #expect(throws: InputEventLogError.malformedLine(2, "has an invalid value")) {
            try decode([header, #"{"t":-1,"type":"move","x":1,"y":2}"#])
        }
    }

    @Test func refusesValuesPastTheLimits() {
        #expect(throws: InputEventLogError.malformedLine(2, "has an invalid value")) {
            try decode([header, #"{"t":9223372036854775807,"type":"move","x":1,"y":2}"#])
        }
        #expect(throws: InputEventLogError.malformedLine(2, "has an invalid value")) {
            try decode([header, #"{"t":0,"type":"press","button":"left","x":1e308,"y":2}"#])
        }
        #expect(throws: InputEventLogError.malformedLine(2, "has an invalid value")) {
            try decode([header, #"{"t":0,"type":"scroll","dx":0,"dy":-1000001}"#])
        }
    }

    @Test func refusesToWriteAnInvalidEvent() {
        let good = InputEvent(time: .zero, kind: .move(x: 1, y: 2))
        let bad = InputEvent(time: .milliseconds(5), kind: .scroll(dx: .nan, dy: 0))
        #expect(throws: InputEventLogError.malformedLine(3, "has an invalid value")) {
            try InputEventLog.encode([good, bad])
        }
    }

    @Test func refusesToWriteEventsOutOfOrder() {
        let events = [
            InputEvent(time: .milliseconds(50), kind: .move(x: 1, y: 2)),
            InputEvent(time: .milliseconds(10), kind: .move(x: 1, y: 2)),
        ]
        #expect(throws: InputEventLogError.outOfOrder(line: 3)) { try InputEventLog.encode(events) }
    }

    @Test func refusesToWriteTooManyEvents() throws {
        let limits = InputEventLog.Limits(events: 3)
        let event = InputEvent(time: .zero, kind: .move(x: 1, y: 2))
        let written = try InputEventLog.encode(Array(repeating: event, count: 3), limits: limits)
        #expect(try InputEventLog.decode(written).count == 3)
        #expect(throws: InputEventLogError.tooManyEvents) {
            try InputEventLog.encode(Array(repeating: event, count: 4), limits: limits)
        }
    }

    @Test func refusesToWriteAFileOverTheSizeLimit() throws {
        let events = Array(repeating: InputEvent(time: .zero, kind: .cursorShape("iBeam")), count: 5)
        let size = try InputEventLog.encode(events).count
        // A file of exactly the limit is written and reads back; one byte less refuses it.
        let atLimit = try InputEventLog.encode(events, limits: InputEventLog.Limits(size: size))
        #expect(try InputEventLog.decode(atLimit, limits: InputEventLog.Limits(size: size)) == events)
        #expect(throws: InputEventLogError.tooLarge(bytes: size)) {
            try InputEventLog.encode(events, limits: InputEventLog.Limits(size: size - 1))
        }
    }
}

@Suite struct InputEventValidityTests {
    @Test(arguments: [
        InputEvent(time: .zero, kind: .move(x: 0, y: 0)),
        InputEvent(time: .milliseconds(1), kind: .move(x: -40, y: 99_999)),
        InputEvent(time: .milliseconds(2), kind: .press(.left, x: 1.5, y: 2)),
        InputEvent(time: .milliseconds(3), kind: .release(.other, x: 1, y: 2)),
        InputEvent(time: .milliseconds(4), kind: .scroll(dx: 0, dy: -3)),
        InputEvent(time: .milliseconds(5), kind: .cursorShape("iBeam")),
        InputEvent(time: .milliseconds(6), kind: .cursorShape(String(repeating: "a", count: 64))),
        InputEvent(time: ProjectLimits.maxDuration, kind: .move(x: 0, y: 0)),
        InputEvent(time: .zero, kind: .move(x: InputEvent.maxMagnitude, y: -InputEvent.maxMagnitude)),
        InputEvent(time: .zero, kind: .press(.left, x: -InputEvent.maxMagnitude, y: InputEvent.maxMagnitude)),
        InputEvent(time: .zero, kind: .scroll(dx: InputEvent.maxMagnitude, dy: -InputEvent.maxMagnitude)),
    ])
    func acceptsWellFormedEvents(_ event: InputEvent) {
        #expect(event.isValid)
    }

    @Test(arguments: [
        InputEvent(time: MediaTime(nanoseconds: -1), kind: .move(x: 0, y: 0)),
        InputEvent(time: .zero, kind: .move(x: .nan, y: 0)),
        InputEvent(time: .zero, kind: .move(x: 0, y: .infinity)),
        InputEvent(time: .zero, kind: .press(.left, x: -.infinity, y: 0)),
        InputEvent(time: .zero, kind: .release(.right, x: 0, y: .nan)),
        InputEvent(time: .zero, kind: .scroll(dx: .infinity, dy: 0)),
        InputEvent(time: .zero, kind: .scroll(dx: 0, dy: .nan)),
        InputEvent(time: .zero, kind: .cursorShape("")),
        InputEvent(time: .zero, kind: .cursorShape("a b")),
        InputEvent(time: .zero, kind: .cursorShape("../x")),
        InputEvent(time: .zero, kind: .cursorShape(String(repeating: "a", count: 65))),
        InputEvent(time: ProjectLimits.maxDuration + MediaTime(nanoseconds: 1), kind: .move(x: 0, y: 0)),
        InputEvent(time: MediaTime(nanoseconds: .max), kind: .move(x: 0, y: 0)),
        InputEvent(time: .zero, kind: .move(x: InputEvent.maxMagnitude.nextUp, y: 0)),
        InputEvent(time: .zero, kind: .move(x: 0, y: -InputEvent.maxMagnitude.nextUp)),
        InputEvent(time: .zero, kind: .press(.left, x: .greatestFiniteMagnitude, y: 0)),
        InputEvent(time: .zero, kind: .release(.left, x: 0, y: -.greatestFiniteMagnitude)),
        InputEvent(time: .zero, kind: .scroll(dx: -InputEvent.maxMagnitude.nextUp, dy: 0)),
        InputEvent(time: .zero, kind: .scroll(dx: 0, dy: 1e300)),
    ])
    func refusesMalformedEvents(_ event: InputEvent) {
        #expect(!event.isValid)
    }
}

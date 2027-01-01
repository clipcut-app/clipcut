import Foundation
import Testing

@testable import ClipCutCore

@Suite struct SplitTests {
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(20))

    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    /// `project` with a split at each time, in seconds.
    func split(at times: Double...) throws -> Project {
        try times.reduce(project) { try $0.applying(.split(at: .seconds($1))) }
    }

    // MARK: Commands

    @Test func splitsGetSequentialIDsAndKeepTheirOrder() throws {
        let edited = try split(at: 12, 5)
        #expect(
            edited.timeline.splits == [
                Timeline.Split(id: "split-1", time: .seconds(12)), Timeline.Split(id: "split-2", time: .seconds(5)),
            ])
    }

    @Test func removingASplitLeavesTheOthers() throws {
        let edited = try split(at: 5, 12).applying(.removeSplit(id: "split-1"))
        #expect(edited.timeline.splits == [Timeline.Split(id: "split-2", time: .seconds(12))])
    }

    @Test func anUnknownIDThrows() {
        #expect(throws: EditError.unknownSplit("split-9")) { try project.applying(.removeSplit(id: "split-9")) }
        #expect(EditError.unknownSplit("split-9").description == "no split with id split-9")
    }

    @Test func splittingWhereThereIsASplitChangesNothing() throws {
        let edited = try split(at: 5)
        #expect(try edited.applying(.split(at: .seconds(5))) == edited)

        var history = EditHistory(project: edited)
        try history.apply(.split(at: .seconds(5)))
        #expect(!history.canUndo)
    }

    @Test(arguments: [-1, 0, 20, 21])
    func aSplitOutsideTheRecordingOrAtItsEdgeIsRefused(_ time: Double) {
        let issue = ProjectIssue("timeline.splits[0].time", "must be between the start and end of the recording")
        #expect(throws: EditError.invalid([issue])) { try project.applying(.split(at: .seconds(time))) }
    }

    @Test func eachCommandIsOneStepForUndoAndRedo() throws {
        var history = EditHistory(project: project)
        try history.apply(.split(at: .seconds(5)))
        let withSplit = history.project
        try history.apply(.removeSplit(id: "split-1"))
        #expect(history.project == project)

        #expect(history.undo() == .removeSplit(id: "split-1"))
        #expect(history.project == withSplit)
        #expect(history.undo() == .split(at: .seconds(5)))
        #expect(history.project == project)
        #expect(!history.canUndo)

        #expect(history.redo() == .split(at: .seconds(5)))
        #expect(history.project == withSplit)
        #expect(history.redo() == .removeSplit(id: "split-1"))
        #expect(history.project == project)
    }

    @Test func theLargestIDDoesNotTrap() throws {
        var crafted = project
        crafted.timeline.splits = [Timeline.Split(id: "split-\(Int.max)", time: .seconds(5))]
        let edited = try crafted.applying(.split(at: .seconds(6)))
        #expect(edited.timeline.splits.map(\.id) == ["split-\(Int.max)", "split-1"])
    }

    @Test func commandsAreCodable() throws {
        let commands: [EditCommand] = [.split(at: .seconds(5)), .removeSplit(id: "split-1")]
        let data = try JSONEncoder().encode(commands)
        #expect(try JSONDecoder().decode([EditCommand].self, from: data) == commands)
    }

    // MARK: What plays

    /// Splits in kept, cut and trimmed footage, and on the edges of each.
    @Test func splitsDoNotChangeWhatPlays() throws {
        let plain = try project.applying(.trim(range(2, 18))).applying(.cut(range(6, 9))).timeline
        var withSplits = plain
        withSplits.splits = [1, 2, 4, 6, 7, 9, 12, 18, 19].enumerated().map {
            Timeline.Split(id: "split-\($0 + 1)", time: .seconds($1))
        }
        #expect(withSplits != plain)
        #expect(withSplits.keptSegments == [range(2, 6), range(9, 18)])
        #expect(withSplits.outputDuration == plain.outputDuration)
        #expect(withSplits.makeMap() == plain.makeMap())
    }

    /// A split inside footage that is taken out is there again when the footage is put back.
    @Test func cutsAndTrimsLeaveSplitsAsTheyAre() throws {
        let edited = try split(at: 5, 7, 12)
        let splits = edited.timeline.splits
        let cut = try edited.applying(.cut(range(5, 12)))
        #expect(cut.timeline.splits == splits)
        #expect(try cut.applying(.removeCut(id: "cut-1")) == edited)

        let trimmed = try edited.applying(.trim(range(8, 20)))
        #expect(trimmed.timeline.splits == splits)
        #expect(try trimmed.applying(.trim(range(0, 20))) == edited)
    }

    // MARK: Validation

    func issues(_ splits: [Timeline.Split]) -> [ProjectIssue] {
        var crafted = project
        crafted.timeline.splits = splits
        return crafted.validate()
    }

    @Test func idsMustBeValidAndUnique() {
        #expect(
            issues([
                Timeline.Split(id: "a", time: .seconds(5)), Timeline.Split(id: "a", time: .seconds(6)),
            ]) == [ProjectIssue("timeline.splits[1].id", "is used by another split")])
        #expect(
            issues([Timeline.Split(id: "\u{1B}]0;x\u{07}", time: .seconds(5))]).map(\.path) == ["timeline.splits[0].id"]
        )
    }

    @Test func twoSplitsAtOneTimeAreRefused() {
        #expect(
            issues([
                Timeline.Split(id: "a", time: .seconds(5)), Timeline.Split(id: "b", time: .seconds(5)),
            ]) == [ProjectIssue("timeline.splits[1].time", "is the time of another split")])
    }

    @Test func theFirstAndLastNanosecondInsideTheRecordingAreValid() {
        let nanosecond = MediaTime(nanoseconds: 1)
        #expect(
            issues([
                Timeline.Split(id: "a", time: nanosecond), Timeline.Split(id: "b", time: .seconds(20) - nanosecond),
            ]).isEmpty)
    }

    @Test func thereIsALimit() {
        func splits(_ count: Int) -> [Timeline.Split] {
            (1...count).map { Timeline.Split(id: "split-\($0)", time: MediaTime(nanoseconds: Int64($0))) }
        }
        #expect(issues(splits(ProjectLimits.maxSplits)).isEmpty)
        #expect(
            issues(splits(ProjectLimits.maxSplits + 1)) == [
                ProjectIssue("timeline.splits", "has more than \(ProjectLimits.maxSplits) splits")
            ])
    }

    // MARK: In a file

    @Test func splitsAreKeptThroughASaveAndLoad() throws {
        let edited = try split(at: 12, 5)
        let encoded = try ProjectFile.encode(edited)
        #expect(
            String(decoding: encoded, as: UTF8.self).contains(
                #""splits":[{"id":"split-1","time":12000000000},{"id":"split-2","time":5000000000}]"#))
        #expect(try ProjectFile.decode(encoded) == edited)
    }

    /// `project`, as a file of `version` with `splits` as it stands, or without the key.
    func file(version: Int = Project.currentFormatVersion, splits: String?) throws -> Data {
        var text = String(decoding: try ProjectFile.encode(project), as: UTF8.self)
        for (old, new) in [
            (#","splits":[]"#, splits.map { #","splits":\#($0)"# } ?? ""),
            (#""formatVersion":\#(Project.currentFormatVersion)"#, #""formatVersion":\#(version)"#),
        ] {
            #expect(text.contains(old))
            text = text.replacingOccurrences(of: old, with: new)
        }
        return Data(text.utf8)
    }

    @Test func aFileWithoutTheKeyHasNoSplits() throws {
        for data in [try file(splits: nil), try file(splits: "null")] {
            #expect(try ProjectFile.decode(data) == project)
        }
    }

    @Test func aMalformedListIsRefused() throws {
        #expect(throws: ProjectFileError.malformed("timeline.splits has the wrong type")) {
            try ProjectFile.decode(file(splits: "3"))
        }
        #expect(throws: ProjectFileError.malformed("timeline.splits[0].time is missing")) {
            try ProjectFile.decode(file(splits: #"[{"id":"split-1"}]"#))
        }
    }

    /// Versions 1 to 3 had no such key and ignored it, whatever it held.
    @Test(arguments: [1, 2, 3])
    func olderVersionsHaveNoSplits(_ version: Int) throws {
        for splits in [nil, #"[{"id":"a","time":5}]"#, #"[{"id":"a","time":-5}]"#, "3", #"[{"id":7}]"#] {
            #expect(try ProjectFile.decode(file(version: version, splits: splits)).timeline.splits.isEmpty)
        }
    }
}

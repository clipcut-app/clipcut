import Foundation
import Testing

@testable import ClipCutCore

@Suite struct PlayingZoomsTests {
    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    /// Each zoom is named after its place in the list: `zoom-1` is the first.
    func project(_ zooms: [(TimeRange, isAdded: Bool)], enabled: Bool = true) -> Project {
        var project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1000, pixelHeight: 500), duration: .seconds(60))
        project.zoom = ZoomSettings(
            isEnabled: enabled,
            regions: zooms.enumerated().map {
                ZoomRegion(id: "zoom-\($0 + 1)", range: $1.0, scale: 1.6, isAdded: $1.isAdded)
            })
        return project
    }

    func playing(_ project: Project) -> [String] { project.playingZooms.map(\.id) }

    // MARK: Which zooms play

    @Test func addedZoomsPlayWhileClickZoomsAreOff() {
        let zooms = [(range(1, 3), isAdded: false), (range(10, 12), isAdded: true), (range(5, 7), isAdded: true)]
        #expect(playing(project(zooms)) == ["zoom-1", "zoom-3", "zoom-2"])
        #expect(playing(project(zooms, enabled: false)) == ["zoom-3", "zoom-2"])
        #expect(ZoomCamera(project: project(zooms, enabled: false), events: []).regionCount == 2)
    }

    @Test func ofTwoTooCloseTheLaterInTheListPlays() {
        let (early, late) = ((range(1, 3), isAdded: true), (range(3.499, 5), isAdded: true))
        #expect(playing(project([early, late])) == ["zoom-2"])
        #expect(playing(project([late, early])) == ["zoom-2"])
        #expect(playing(project([(range(0, 60), isAdded: true), early])) == ["zoom-2"])
        #expect(playing(project([early, (range(0, 60), isAdded: true)])) == ["zoom-2"])
        // Half a second is enough, and is the time the camera takes to pull back.
        #expect(playing(project([(range(3.5, 5), isAdded: true), early])) == ["zoom-2", "zoom-1"])
        #expect(ZoomSettings.leastGap.seconds == ZoomCamera.zoomOut)
    }

    /// A zoom that is covered itself doesn't keep another from playing.
    @Test func aZoomWithRoomPlaysAgain() throws {
        let covered = project([
            (range(1, 3), isAdded: false), (range(2, 6), isAdded: true), (range(5, 8), isAdded: true),
        ])
        #expect(playing(covered) == ["zoom-1", "zoom-3"])
        #expect(covered.zoom.regions.count == 3)
        #expect(playing(try covered.applying(.removeZoom(id: "zoom-3"))) == ["zoom-2"])
        // A hidden click zoom takes no room.
        let hidden = project([(range(1, 3), isAdded: true), (range(2, 6), isAdded: false)], enabled: false)
        #expect(playing(hidden) == ["zoom-1"])
    }

    @Test func zoomsWithNothingToShowAreLeftOut() throws {
        var edited = project([
            (range(1, 5), isAdded: true), (range(5, 9), isAdded: true), (range(12, 13), isAdded: true),
            (range(30, 31), isAdded: true), (range(40, 42), isAdded: true),
        ])
        edited.timeline.trim = range(5, 41)
        edited.timeline.cuts = [Timeline.Cut(id: "cut-1", range: range(11, 14))]
        edited.zoom.regions[3].scale = 1
        #expect(playing(edited) == ["zoom-2", "zoom-5"])
        // One in cut footage doesn't keep another from playing either.
        edited.zoom.regions.append(ZoomRegion(id: "zoom-6", range: range(13.9, 20), scale: 2, isAdded: true))
        edited.zoom.regions.append(ZoomRegion(id: "zoom-7", range: range(12, 13.8), scale: 2, isAdded: true))
        #expect(playing(edited) == ["zoom-2", "zoom-6", "zoom-5"])
    }

    /// Planned zooms all play, as they did when the earlier of two would have.
    @Test func everyPlannedZoomPlays() {
        var random = SplitMix64(seed: 468)
        for _ in 0..<20 {
            var planned = project([])
            let presses = (0..<40).map { _ in
                InputEvent(time: .milliseconds(Int64(random.next(in: 0...59_999))), kind: .press(.left, x: 5, y: 5))
            }
            planned.zoom.regions = ZoomPlanner.regions(for: presses, in: planned)
            #expect(planned.playingZooms == planned.zoom.regions)
        }
    }

    /// Against the rule written out: from the last, each plays if it is apart from all that do.
    @Test func manyZoomsFollowTheSameRule() {
        var random = SplitMix64(seed: 469)
        for _ in 0..<30 {
            let crowded = project(
                (0..<60).map { _ in
                    let start = Double(random.next(in: 0...55_000)) / 1000
                    return (range(start, start + Double(random.next(in: 1...3000)) / 1000), isAdded: true)
                })
            var expected: [ZoomRegion] = []
            for region in crowded.zoom.regions.reversed()
            where expected.allSatisfy({
                region.range.start - $0.range.end >= .milliseconds(500)
                    || $0.range.start - region.range.end >= .milliseconds(500)
            }) {
                expected.append(region)
            }
            #expect(crowded.playingZooms == expected.sorted { $0.range.start < $1.range.start })
        }
    }

    @Test func rangesAtTheEndsOfTimeStaySafe() {
        let (first, last) = (MediaTime(nanoseconds: .min), MediaTime(nanoseconds: .max))
        let zooms = [
            (TimeRange(start: .seconds(5), end: last), isAdded: true),
            (TimeRange(start: first, end: .seconds(1)), isAdded: true),
            (TimeRange(start: first, end: last), isAdded: true),
        ]
        #expect(playing(project(zooms)) == ["zoom-3"])
        #expect(playing(project(Array(zooms.prefix(2)))) == ["zoom-2", "zoom-1"])
    }

    // MARK: Commands

    @Test func aZoomFromACommandIsAnAddedOne() throws {
        let edited = try project([]).applying(.addZoom(range: range(1, 3), scale: 2, focus: nil))
        #expect(edited.zoom.regions == [ZoomRegion(id: "zoom-1", range: range(1, 3), scale: 2, isAdded: true)])
    }

    /// Each command, as one step for Undo and Redo, and what it leaves of a click zoom and an added one.
    @Test func changingAZoomIsOneStep() throws {
        let before = project([(range(1, 3), isAdded: false), (range(10, 12), isAdded: true)], enabled: false)
        let focus = NormalizedPoint(x: 0.2, y: 0.7)
        let changes: [(EditCommand, (inout [ZoomRegion]) -> Void)] = [
            (.setZoomRange(id: "zoom-1", range: range(2, 6)), { $0[0].range = self.range(2, 6) }),
            (.setZoomScale(id: "zoom-2", scale: 3), { $0[1].scale = 3 }),
            (.setZoomFocus(id: "zoom-1", focus: focus), { $0[0].focus = focus }),
            (.setEveryZoomScale(2.4), { zooms in for index in zooms.indices { zooms[index].scale = 2.4 } }),
            (
                .zoomWholeRecording(id: "zoom-1"),
                {
                    $0 = [
                        $0[1], ZoomRegion(id: "zoom-1", range: self.range(0, 60), scale: 1.6, isAdded: true),
                    ]
                }
            ),
        ]
        for (command, change) in changes {
            var history = EditHistory(project: before)
            try history.apply(command)
            var after = before
            change(&after.zoom.regions)
            #expect(after != before)
            #expect(history.project == after)
            #expect(history.undo() == command)
            #expect(history.project == before)
            #expect(!history.canUndo)
            #expect(history.redo() == command)
            #expect(history.project == after)
        }
        let following = try before.applying(.setZoomFocus(id: "zoom-1", focus: focus))
        #expect(try following.applying(.setZoomFocus(id: "zoom-1", focus: nil)) == before)
    }

    @Test func aZoomOverTheWholeRecordingIsTheOnlyOneThatPlays() throws {
        let before = project([(range(1, 3), isAdded: false), (range(10, 12), isAdded: true)], enabled: false)
        let whole = try before.applying(.zoomWholeRecording(id: "zoom-1"))
        #expect(playing(whole) == ["zoom-1"])
    }

    @Test func aChangeThatIsNotPossibleIsRefused() {
        let before = project([(range(1, 3), isAdded: false)])
        for command: EditCommand in [
            .setZoomRange(id: "zoom-9", range: range(1, 2)), .setZoomScale(id: "zoom-9", scale: 2),
            .setZoomFocus(id: "zoom-9", focus: nil), .zoomWholeRecording(id: "zoom-9"),
        ] {
            #expect(throws: EditError.unknownZoom("zoom-9")) { try before.applying(command) }
        }
        func issues(_ command: EditCommand) -> [String] {
            do {
                _ = try before.applying(command)
                return []
            } catch .invalid(let issues) {
                return issues.map(\.path)
            } catch {
                return ["\(error)"]
            }
        }
        #expect(issues(.setZoomRange(id: "zoom-1", range: range(59, 61))) == ["zoom.regions[0].range"])
        #expect(issues(.setZoomScale(id: "zoom-1", scale: 4.1)) == ["zoom.regions[0].scale"])
        #expect(issues(.setEveryZoomScale(0.9)) == ["zoom.regions[0].scale"])
        let outside = NormalizedPoint(x: 1.1, y: 0)
        #expect(issues(.setZoomFocus(id: "zoom-1", focus: outside)) == ["zoom.regions[0].focus.x"])
    }

    @Test func commandsAreCodable() throws {
        let commands: [EditCommand] = [
            .setZoomRange(id: "zoom-1", range: range(1, 2)), .setZoomScale(id: "zoom-1", scale: 2),
            .setZoomFocus(id: "zoom-1", focus: NormalizedPoint(x: 0.1, y: 0.2)),
            .setZoomFocus(id: "zoom-1", focus: nil), .setEveryZoomScale(3), .zoomWholeRecording(id: "zoom-1"),
        ]
        let data = try JSONEncoder().encode(commands)
        #expect(try JSONDecoder().decode([EditCommand].self, from: data) == commands)
    }

    // MARK: In a file

    /// A project with one click zoom, as a file of `version` whose zoom has `isAdded` as it stands.
    func file(version: Int = Project.currentFormatVersion, isAdded: String) throws -> Data {
        var text = String(decoding: try ProjectFile.encode(project([(range(1, 3), isAdded: false)])), as: UTF8.self)
        for (old, new) in [
            (#""id":"zoom-1""#, #""id":"zoom-1","isAdded":\#(isAdded)"#),
            (#""formatVersion":\#(Project.currentFormatVersion)"#, #""formatVersion":\#(version)"#),
        ] {
            #expect(text.contains(old))
            text = text.replacingOccurrences(of: old, with: new)
        }
        return Data(text.utf8)
    }

    @Test func onlyAddedZoomsAreMarkedInTheFile() throws {
        func text(isAdded: Bool) throws -> String {
            String(decoding: try ProjectFile.encode(project([(range(1, 3), isAdded: isAdded)])), as: UTF8.self)
        }
        #expect(!(try text(isAdded: false)).contains("isAdded"))
        #expect(try text(isAdded: true).contains(#""isAdded":true"#))
        for (value, isAdded) in [("true", true), ("false", false), ("null", false)] {
            #expect(try ProjectFile.decode(file(isAdded: value)).zoom.regions.map(\.isAdded) == [isAdded])
        }
        #expect(throws: ProjectFileError.malformed("zoom.regions[0].isAdded has the wrong type")) {
            try ProjectFile.decode(file(isAdded: #""yes""#))
        }
    }

    /// Versions 1 to 3 had no such key and ignored it, whatever it held.
    @Test(arguments: [1, 2, 3])
    func olderVersionsHaveOnlyPlannedZooms(_ version: Int) throws {
        for value in ["true", #""yes""#, "[3]"] {
            let project = try ProjectFile.decode(file(version: version, isAdded: value))
            #expect(project.zoom.regions.map(\.isAdded) == [false])
        }
    }
}

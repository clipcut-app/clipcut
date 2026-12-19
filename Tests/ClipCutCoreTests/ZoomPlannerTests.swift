import Testing

@testable import ClipCutCore

@Suite struct ZoomPlannerTests {
    let duration = MediaTime.seconds(30)

    func press(_ seconds: Double, _ button: InputEvent.MouseButton = .left) -> InputEvent {
        InputEvent(time: .seconds(seconds), kind: .press(button, x: 10, y: 10))
    }

    func spans(_ regions: [ZoomRegion]) -> [ClosedRange<Double>] {
        regions.map { $0.range.start.seconds...$0.range.end.seconds }
    }

    @Test func clicksLessThanTwoSecondsApartShareOneZoom() {
        let events = [
            press(1), InputEvent(time: .seconds(1.1), kind: .release(.left, x: 10, y: 10)),
            press(2.5), press(4.4), press(10), press(20, .right),
        ]
        let regions = ZoomPlanner.regions(for: events, duration: duration)
        #expect(spans(regions) == [1...5.9, 10...11.5, 20...21.5])
        #expect(regions.map(\.id) == ["zoom-1", "zoom-2", "zoom-3"])
        #expect(regions.allSatisfy { $0.scale == 1.6 && $0.focus == nil })
    }

    @Test func clicksExactlyTwoSecondsApartAreSeparateZooms() {
        let regions = ZoomPlanner.regions(for: [press(1), press(3)], duration: duration)
        #expect(spans(regions) == [1...2.5, 3...4.5])
    }

    @Test func aZoomEndsWithTheRecording() {
        let regions = ZoomPlanner.regions(for: [press(29.5), press(30), press(31)], duration: duration)
        #expect(spans(regions) == [29.5...30])
    }

    @Test func noPressesMeansNoZooms() {
        let moves = [InputEvent(time: .seconds(1), kind: .move(x: 1, y: 1))]
        #expect(ZoomPlanner.regions(for: [], duration: duration).isEmpty)
        #expect(ZoomPlanner.regions(for: moves, duration: duration).isEmpty)
        #expect(ZoomPlanner.regions(for: [press(1)], duration: .zero).isEmpty)
    }

    @Test func invalidEventsAreIgnored() {
        let events = [
            InputEvent(time: MediaTime(nanoseconds: -1), kind: .press(.left, x: 0, y: 0)),
            InputEvent(time: .seconds(5), kind: .press(.left, x: .nan, y: 0)),
            InputEvent(time: MediaTime(nanoseconds: .max), kind: .press(.left, x: 0, y: 0)),
            press(8),
        ]
        let huge = MediaTime(nanoseconds: .max)
        #expect(spans(ZoomPlanner.regions(for: events, duration: huge)) == [8...9.5])
    }

    @Test func pressesOutOfOrderArePlannedInTimeOrder() {
        let regions = ZoomPlanner.regions(for: [press(10), press(1), press(2)], duration: duration)
        #expect(spans(regions) == [1...3.5, 10...11.5])
    }

    @Test func zoomsStopAtTheRegionLimit() {
        let presses = (0...ProjectLimits.maxZoomRegions).map { index in
            InputEvent(time: MediaTime(nanoseconds: Int64(index) * 3_000_000_000), kind: .press(.left, x: 0, y: 0))
        }
        let regions = ZoomPlanner.regions(for: presses, duration: ProjectLimits.maxDuration)
        #expect(regions.count == ProjectLimits.maxZoomRegions)
    }

    /// Any event list gives regions that a project accepts: in order, apart, inside the recording.
    @Test func plannedZoomsAlwaysMakeAValidProject() {
        var random = SplitMix64(seed: 25)
        for _ in 0..<60 {
            let length = MediaTime(nanoseconds: Int64(random.next(in: 1...60_000)) * 1_000_000)
            let events = (0..<Int(random.next(in: 0...40))).map { _ in
                InputEvent(
                    time: MediaTime(nanoseconds: Int64(random.next(in: 0...70_000)) * 1_000_000),
                    kind: .press(.left, x: 0, y: 0))
            }
            var project = Project(
                recording: Recording(video: "media/screen.mov", pixelWidth: 100, pixelHeight: 100), duration: length)
            project.zoom.regions = ZoomPlanner.regions(for: events, duration: length)
            #expect(project.validate().isEmpty)
            for (earlier, later) in zip(project.zoom.regions, project.zoom.regions.dropFirst()) {
                #expect(earlier.range.end < later.range.start)
            }
        }
    }
}

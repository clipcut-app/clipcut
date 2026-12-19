import Testing

@testable import ClipCutCore

@Suite struct ZoomPlannerTests {
    let duration = MediaTime.seconds(30)

    func project(_ length: MediaTime) -> Project {
        Project(recording: Recording(video: "media/screen.mov", pixelWidth: 1280, pixelHeight: 720), duration: length)
    }

    func plan(_ events: [InputEvent], _ length: MediaTime? = nil) -> [ZoomRegion] {
        ZoomPlanner.regions(for: events, in: project(length ?? duration))
    }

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
        let regions = plan(events)
        #expect(spans(regions) == [1...5.9, 10...11.5, 20...21.5])
        #expect(regions.map(\.id) == ["zoom-1", "zoom-2", "zoom-3"])
        #expect(regions.allSatisfy { $0.scale == 1.6 && $0.focus == nil })
    }

    @Test func clicksExactlyTwoSecondsApartAreSeparateZooms() {
        let regions = plan([press(1), press(3)])
        #expect(spans(regions) == [1...2.5, 3...4.5])
    }

    @Test func aZoomEndsWithTheRecording() {
        let regions = plan([press(29.5), press(30), press(31)])
        #expect(spans(regions) == [29.5...30])
    }

    @Test func noPressesMeansNoZooms() {
        let moves = [InputEvent(time: .seconds(1), kind: .move(x: 1, y: 1))]
        #expect(plan([]).isEmpty)
        #expect(plan(moves).isEmpty)
        #expect(plan([press(1)], .zero).isEmpty)
    }

    @Test func invalidEventsAreIgnored() {
        let events = [
            InputEvent(time: MediaTime(nanoseconds: -1), kind: .press(.left, x: 0, y: 0)),
            InputEvent(time: .seconds(5), kind: .press(.left, x: .nan, y: 0)),
            InputEvent(time: MediaTime(nanoseconds: .max), kind: .press(.left, x: 0, y: 0)),
            press(8),
        ]
        #expect(spans(plan(events)) == [8...9.5])
    }

    @Test func pressesOutsideThePictureAreIgnored() {
        let outside = [(-1.0, 10.0), (1280, 10), (10, -0.5), (10, 720), (3000, 200)].enumerated().map { index, point in
            InputEvent(time: .seconds(Double(index) * 3), kind: .press(.left, x: point.0, y: point.1))
        }
        let corner = InputEvent(time: .seconds(20), kind: .press(.left, x: 1279.9, y: 0))
        #expect(spans(plan(outside + [corner])) == [20...21.5])
    }

    @Test func pressesOutOfOrderArePlannedInTimeOrder() {
        let regions = plan([press(10), press(1), press(2)])
        #expect(spans(regions) == [1...3.5, 10...11.5])
    }

    @Test func zoomsStopAtTheRegionLimit() {
        let presses = (0...ProjectLimits.maxZoomRegions).map { index in
            InputEvent(time: MediaTime(nanoseconds: Int64(index) * 3_000_000_000), kind: .press(.left, x: 0, y: 0))
        }
        let regions = plan(presses, ProjectLimits.maxDuration)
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
            var planned = self.project(length)
            planned.zoom.regions = ZoomPlanner.regions(for: events, in: planned)
            #expect(planned.validate().isEmpty)
            for (earlier, later) in zip(planned.zoom.regions, planned.zoom.regions.dropFirst()) {
                #expect(earlier.range.end < later.range.start)
            }
        }
    }
}

import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCapture

@Suite struct ZoomPressesTests {
    static let frame = MediaTime(nanoseconds: 16_666_667)

    func project(width: Int = 320, height: Int = 180, duration: MediaTime) -> Project {
        Project(
            recording: Recording(
                video: Recorder.videoPath, events: Recorder.eventsPath, pixelWidth: width, pixelHeight: height),
            duration: duration)
    }

    func press(_ time: MediaTime, x: Double = 10, y: Double = 10) -> InputEvent {
        InputEvent(time: time, kind: .press(.left, x: x, y: y))
    }

    /// Feeds `events` in between frames every `frame` up to `end`, as the recorder does, and
    /// returns what it keeps.
    func kept(_ events: [InputEvent], framesUntil end: MediaTime, every step: MediaTime = frame) -> [InputEvent] {
        var presses = ZoomPresses()
        var next = events.startIndex
        var time = MediaTime.zero
        while time < end {
            while next < events.endIndex, events[next].time <= time {
                presses.add(events[next])
                next += 1
            }
            presses.settle(through: time, width: 320, height: 180)
            time = time + step
        }
        for event in events[next...] { presses.add(event) }
        return presses.presses
    }

    @Test func plansTheSameZoomsAsEveryPress() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var events: [InputEvent] = []
            var time = MediaTime.zero
            for _ in 0..<Int.random(in: 0...60, using: &random) {
                time = time + .milliseconds(Int64.random(in: 0...2_600, using: &random))
                let x = Double.random(in: -20...340, using: &random)
                let y = Double.random(in: -20...200, using: &random)
                let kind: InputEvent.Kind =
                    Bool.random(using: &random) ? .press(.left, x: x, y: y) : .release(.left, x: x, y: y)
                events.append(InputEvent(time: time, kind: kind))
            }
            // Frames stop before the last events, so some come after the recording's end. A frame
            // every 100 ms keeps the test quick; how often frames come does not change the answer.
            let end = MediaTime(nanoseconds: time.nanoseconds / 10 * Int64.random(in: 5...11, using: &random))
            let project = project(duration: end + Self.frame)
            #expect(
                ZoomPlanner.regions(for: kept(events, framesUntil: end, every: .milliseconds(100)), in: project)
                    == ZoomPlanner.regions(for: events, in: project))
        }
    }

    @Test func aClickEveryMillisecondKeepsAboutOneASecond() {
        let events = (0..<60_000).map { press(.milliseconds(Int64($0))) }
        let kept = kept(events, framesUntil: .milliseconds(61_000))
        // No three in a row within the join gap: the ones between hold the zoom together.
        #expect(kept.count <= 61)
        #expect(kept.first == events.first)
        #expect(kept.last == events.last)
        let project = project(duration: .milliseconds(61_000))
        #expect(ZoomPlanner.regions(for: kept, in: project) == ZoomPlanner.regions(for: events, in: project))
    }

    @Test func pressesAfterTheLastFrameAreKeptWhole() {
        // The last press comes after the recording's end, so the planner leaves it out and the
        // zoom lets go after the one before it. That one must not have been dropped for it.
        let events = [press(.milliseconds(1000)), press(.milliseconds(1100)), press(.milliseconds(2700))]
        var presses = ZoomPresses()
        // All three arrive before the last frame is written.
        for event in events { presses.add(event) }
        presses.settle(through: .milliseconds(2600), width: 320, height: 180)
        let kept = presses.presses
        #expect(kept == events)
        let regions = ZoomPlanner.regions(for: kept, in: project(duration: .milliseconds(2650)))
        #expect(
            regions == [
                ZoomRegion(
                    id: "zoom-1", range: TimeRange(start: .milliseconds(1000), end: .milliseconds(2600)),
                    scale: ZoomPlanner.scale)
            ])
    }

    @Test func nothingIsKeptPastThePlannersLimit() {
        let limit = ProjectLimits.maxZoomRegions
        let events = (0..<(limit + 5)).map { press(.milliseconds(Int64($0) * 2_100)) }
        let end = MediaTime.milliseconds(Int64(limit + 6) * 2_100)
        let kept = kept(events, framesUntil: end, every: .milliseconds(1_000))
        #expect(kept.count == limit)
        let project = project(duration: end)
        let regions = ZoomPlanner.regions(for: kept, in: project)
        #expect(regions.count == limit)
        #expect(regions == ZoomPlanner.regions(for: events, in: project))
    }
}

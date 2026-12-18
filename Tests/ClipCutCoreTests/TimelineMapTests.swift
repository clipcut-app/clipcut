import Testing

@testable import ClipCutCore

@Suite struct TimelineMapTests {
    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    /// A plain linear walk over the kept segments, kept here so the map is checked
    /// against something that does not share its search code.
    struct Reference {
        let segments: [TimeRange]

        func sourceTime(atOutput output: MediaTime) -> MediaTime? {
            guard output >= .zero else { return nil }
            var elapsed = MediaTime.zero
            for segment in segments {
                if output - elapsed < segment.duration { return segment.start + (output - elapsed) }
                elapsed += segment.duration
            }
            return nil
        }

        func outputTime(atSource source: MediaTime) -> MediaTime? {
            var elapsed = MediaTime.zero
            for segment in segments {
                if segment.contains(source) { return elapsed + (source - segment.start) }
                elapsed += segment.duration
            }
            return nil
        }
    }

    /// Every segment edge, one nanosecond either side of it, and the midpoint.
    func probes(around segments: [TimeRange]) -> [MediaTime] {
        segments.flatMap { segment -> [MediaTime] in
            let middle = MediaTime(nanoseconds: (segment.start.nanoseconds + segment.end.nanoseconds) / 2)
            return [segment.start, segment.end, middle].flatMap { time in
                [time - MediaTime(nanoseconds: 1), time, time + MediaTime(nanoseconds: 1)]
            }
        }
    }

    @Test func matchesTimeline() {
        let timeline = Timeline(
            sourceDuration: .seconds(10), trim: range(1, 9),
            cuts: [.init(id: "cut-1", range: range(2, 4)), .init(id: "cut-2", range: range(3, 5))])
        let map = TimelineMap(timeline)
        #expect(map.keptSegments == [range(1, 2), range(5, 9)])
        #expect(map.outputDuration == .seconds(5))
        #expect(map.sourceTime(atOutput: .zero) == .seconds(1))
        #expect(map.sourceTime(atOutput: .seconds(1)) == .seconds(5))
        #expect(map.sourceTime(atOutput: .seconds(5)) == nil)
        #expect(map.outputTime(atSource: .seconds(1.5)) == .seconds(0.5))
        #expect(map.outputTime(atSource: .seconds(2)) == nil)
        #expect(map.outputTime(atSource: .seconds(5)) == .seconds(1))
        #expect(map.outputTime(atSource: .seconds(9)) == nil)
        #expect(timeline.makeMap() == map)
    }

    @Test func emptyTimelineMapsNothing() {
        let map = TimelineMap(Timeline(sourceDuration: .seconds(10), cuts: [.init(id: "cut-1", range: range(0, 10))]))
        #expect(map.keptSegments.isEmpty)
        #expect(map.outputDuration == .zero)
        #expect(map.sourceTime(atOutput: .zero) == nil)
        #expect(map.outputTime(atSource: .seconds(5)) == nil)
    }

    @Test func negativeAndOutOfRangeTimesMapToNil() {
        let map = TimelineMap(Timeline(sourceDuration: .seconds(10)))
        #expect(map.sourceTime(atOutput: MediaTime(nanoseconds: -1)) == nil)
        #expect(map.sourceTime(atOutput: MediaTime(nanoseconds: .min)) == nil)
        #expect(map.sourceTime(atOutput: MediaTime(nanoseconds: .max)) == nil)
        #expect(map.outputTime(atSource: MediaTime(nanoseconds: -1)) == nil)
        #expect(map.outputTime(atSource: MediaTime(nanoseconds: .min)) == nil)
        #expect(map.outputTime(atSource: MediaTime(nanoseconds: .max)) == nil)
    }

    /// Random timelines: the map agrees with a linear walk at every segment edge.
    @Test(arguments: 0..<200)
    func agreesWithLinearWalk(seed: Int) {
        var random = SplitMix64(seed: UInt64(seed) &+ 10_000)
        let duration = MediaTime(nanoseconds: Int64(random.next(in: 1...600_000)) * 1_000_000)
        let start = MediaTime(nanoseconds: Int64(random.next(in: 0...UInt64(duration.nanoseconds / 2))))
        let end = MediaTime(
            nanoseconds: Int64(random.next(in: UInt64(start.nanoseconds + 1)...UInt64(duration.nanoseconds))))
        let cuts = (0..<Int(random.next(in: 0...40))).map { index in
            let a = Int64(random.next(in: 0...UInt64(duration.nanoseconds)))
            let b = Int64(random.next(in: 0...UInt64(duration.nanoseconds)))
            return Timeline.Cut(
                id: "cut-\(index + 1)",
                range: TimeRange(start: MediaTime(nanoseconds: min(a, b)), end: MediaTime(nanoseconds: max(a, b))))
        }
        let timeline = Timeline(sourceDuration: duration, trim: TimeRange(start: start, end: end), cuts: cuts)
        let map = TimelineMap(timeline)
        let reference = Reference(segments: timeline.keptSegments)

        #expect(map.keptSegments == timeline.keptSegments)
        #expect(map.outputDuration == timeline.outputDuration)
        for source in probes(around: map.keptSegments) {
            #expect(map.outputTime(atSource: source) == reference.outputTime(atSource: source))
        }
        var output = MediaTime.zero
        for segment in map.keptSegments {
            for time in [
                output - MediaTime(nanoseconds: 1), output, output + segment.duration - MediaTime(nanoseconds: 1),
            ] {
                #expect(map.sourceTime(atOutput: time) == reference.sourceTime(atOutput: time))
            }
            output += segment.duration
        }
        #expect(map.sourceTime(atOutput: output) == nil)
    }

    /// At the cut limit the map still agrees with a linear walk.
    @Test func handlesTheCutLimit() {
        let cutCount = ProjectLimits.maxCuts
        let cuts = (0..<cutCount).map { index in
            let start = Int64(index) * 1_000_000_000 + 500_000_000
            return Timeline.Cut(
                id: "cut-\(index + 1)",
                range: TimeRange(
                    start: MediaTime(nanoseconds: start), end: MediaTime(nanoseconds: start + 250_000_000)))
        }
        let timeline = Timeline(sourceDuration: .seconds(Double(cutCount)), cuts: cuts.reversed())
        let map = TimelineMap(timeline)
        let reference = Reference(segments: map.keptSegments)

        #expect(map.keptSegments.count == cutCount + 1)
        #expect(map.outputDuration == MediaTime(nanoseconds: Int64(cutCount) * 750_000_000))
        for index in stride(from: 0, to: cutCount, by: 97) {
            let source = MediaTime(nanoseconds: Int64(index) * 1_000_000_000 + 400_000_000)
            #expect(map.outputTime(atSource: source) == reference.outputTime(atSource: source))
            let output = MediaTime(nanoseconds: Int64(index) * 750_000_000 + 600_000_000)
            #expect(map.sourceTime(atOutput: output) == reference.sourceTime(atOutput: output))
        }
    }
}

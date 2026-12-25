import Testing

@testable import ClipCutCore

@Suite struct TimelineTests {
    let tenSeconds = MediaTime.seconds(10)

    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    @Test func untouchedTimelineKeepsEverything() {
        let timeline = Timeline(sourceDuration: tenSeconds)
        #expect(timeline.keptSegments == [range(0, 10)])
        #expect(timeline.outputDuration == tenSeconds)
    }

    @Test func trimKeepsOnlyTheWindow() {
        let timeline = Timeline(sourceDuration: tenSeconds, trim: range(1, 9))
        #expect(timeline.keptSegments == [range(1, 9)])
        #expect(timeline.sourceTime(atOutput: .zero) == .seconds(1))
        #expect(timeline.outputTime(atSource: .seconds(0.5)) == nil)
    }

    @Test func overlappingCutsAreMerged() {
        let timeline = Timeline(
            sourceDuration: tenSeconds,
            cuts: [
                .init(id: "cut-1", range: range(2, 4)),
                .init(id: "cut-2", range: range(3, 5)),
                .init(id: "cut-3", range: range(7, 8)),
            ])
        #expect(timeline.keptSegments == [range(0, 2), range(5, 7), range(8, 10)])
        #expect(timeline.outputDuration == .seconds(6))
    }

    @Test func cutsOutsideTheTrimAreIgnored() {
        let timeline = Timeline(
            sourceDuration: tenSeconds, trim: range(2, 8),
            cuts: [.init(id: "cut-1", range: range(0, 3)), .init(id: "cut-2", range: range(7, 10))])
        #expect(timeline.keptSegments == [range(3, 7)])
    }

    @Test func mappingSkipsCuts() {
        let timeline = Timeline(sourceDuration: tenSeconds, cuts: [.init(id: "cut-1", range: range(2, 4))])
        #expect(timeline.sourceTime(atOutput: .seconds(1)) == .seconds(1))
        #expect(timeline.sourceTime(atOutput: .seconds(2)) == .seconds(4))
        #expect(timeline.sourceTime(atOutput: .seconds(8)) == nil)
        #expect(timeline.outputTime(atSource: .seconds(3)) == nil)
        #expect(timeline.outputTime(atSource: .seconds(5)) == .seconds(3))
    }

    @Test func removingEverythingLeavesNoSegments() {
        let timeline = Timeline(sourceDuration: tenSeconds, cuts: [.init(id: "cut-1", range: range(0, 10))])
        #expect(timeline.keptSegments.isEmpty)
        #expect(timeline.outputDuration == .zero)
    }

    @Test func nextCutIDSkipsUsedNumbers() {
        let timeline = Timeline(
            sourceDuration: tenSeconds,
            cuts: [.init(id: "cut-3", range: range(1, 2)), .init(id: "custom", range: range(3, 4))])
        #expect(timeline.nextCutID() == "cut-4")
    }

    @Test func nextCutIDNeverOverflows() {
        let timeline = Timeline(
            sourceDuration: tenSeconds,
            cuts: [.init(id: "cut-\(Int.max)", range: range(1, 2)), .init(id: "cut-1", range: range(3, 4))])
        #expect(timeline.nextCutID() == "cut-2")
    }

    @Test func elementIDs() {
        #expect(ElementID.isValid("cut-1"))
        #expect(ElementID.isValid("Zoom_2.b"))
        #expect(!ElementID.isValid(""))
        #expect(!ElementID.isValid(String(repeating: "a", count: 65)))
        #expect(!ElementID.isValid("cut 1"))
        #expect(!ElementID.isValid("cut-\u{1B}[31m"))
        #expect(!ElementID.isValid("e\u{301}"))
    }

    /// Random timelines: segments are ordered and disjoint, durations add up,
    /// and output → source → output returns the same time.
    @Test(arguments: 0..<200)
    func mappingRoundTrips(seed: Int) throws {
        var random = SplitMix64(seed: UInt64(seed))
        let duration = MediaTime(nanoseconds: Int64(random.next(in: 1...600_000)) * 1_000_000)
        let start = MediaTime(nanoseconds: Int64(random.next(in: 0...UInt64(duration.nanoseconds / 2))))
        let end = MediaTime(
            nanoseconds: Int64(random.next(in: UInt64(start.nanoseconds + 1)...UInt64(duration.nanoseconds))))
        let cuts = (0..<Int(random.next(in: 0...8))).map { index in
            let a = Int64(random.next(in: 0...UInt64(duration.nanoseconds)))
            let b = Int64(random.next(in: 0...UInt64(duration.nanoseconds)))
            return Timeline.Cut(
                id: "cut-\(index + 1)",
                range: TimeRange(start: MediaTime(nanoseconds: min(a, b)), end: MediaTime(nanoseconds: max(a, b))))
        }
        let timeline = Timeline(sourceDuration: duration, trim: TimeRange(start: start, end: end), cuts: cuts)

        let segments = timeline.keptSegments
        for (a, b) in zip(segments, segments.dropFirst()) {
            #expect(a.end < b.start)
        }
        #expect(segments.allSatisfy { !$0.isEmpty })
        #expect(segments.reduce(MediaTime.zero) { $0 + $1.duration } == timeline.outputDuration)

        for _ in 0..<20 where timeline.outputDuration > .zero {
            let output = MediaTime(
                nanoseconds: Int64(random.next(in: 0...UInt64(timeline.outputDuration.nanoseconds - 1))))
            let source = try #require(timeline.sourceTime(atOutput: output))
            #expect(timeline.outputTime(atSource: source) == output)
            #expect(cuts.allSatisfy { !$0.range.contains(source) })
        }
        #expect(timeline.sourceTime(atOutput: timeline.outputDuration) == nil)
    }
}

/// A small, seedable generator so property tests fail the same way every run.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<UInt64>) -> UInt64 {
        let width = range.upperBound - range.lowerBound
        return width == .max ? next() : range.lowerBound + next() % (width + 1)
    }
}

import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct TimelineTextTests {
    func time(_ seconds: Double) -> MediaTime { MediaTime(nanoseconds: Int64((seconds * 1e9).rounded())) }

    @Test func timecodeIsMinutesSecondsAndHundredths() {
        #expect(TimelineText.timecode(.zero) == "00:00.00")
        #expect(TimelineText.timecode(time(12.4)) == "00:12.40")
        #expect(TimelineText.timecode(time(31)) == "00:31.00")
        #expect(TimelineText.timecode(time(754.056)) == "12:34.06")
        // A frame time is rounded down to the nanosecond: it reads as the hundredth it is on.
        #expect(TimelineText.timecode(MediaTime(nanoseconds: 49_999_999)) == "00:00.05")
        #expect(TimelineText.timecode(time(59.996)) == "01:00.00")
        #expect(TimelineText.timecode(time(6000)) == "100:00.00")
        #expect(TimelineText.timecode(time(-1)) == "00:00.00")
    }

    @Test func lengthsAreSecondsUnderAMinuteAndMinutesFromThere() {
        #expect(TimelineText.length(time(4.2)) == "4.2 s")
        #expect(TimelineText.length(time(4.25)) == "4.3 s")
        #expect(TimelineText.length(time(0.04)) == "0.0 s")
        #expect(TimelineText.length(time(31)) == "31.0 s")
        #expect(TimelineText.length(time(59.94)) == "59.9 s")
        #expect(TimelineText.length(time(59.96)) == "1:00")
        #expect(TimelineText.length(time(65.4)) == "1:05")
        #expect(TimelineText.length(time(3725)) == "62:05")
        #expect(TimelineText.length(MediaTime(nanoseconds: .max)) == "153722867:17")
    }

    @Test func theReadoutNamesWhatIsSelected() {
        #expect(TimelineReadout.hint.text == "Press C to cut at the playhead, or drag across the film to mark a span.")
        #expect(TimelineReadout.tooShort.text == "Too short to trim or cut.")
        #expect(
            TimelineReadout.marked(length: time(4.2), from: time(12.4), to: time(16.6)).text
                == "4.2 s marked, 00:12.40 to 00:16.60")
        #expect(TimelineReadout.splice(removed: time(4.2)).text == "4.2 s cut here")
        #expect(TimelineReadout.trimmed(.start, length: time(1.8)).text == "1.8 s trimmed from the start")
        #expect(TimelineReadout.trimmed(.end, length: time(75)).text == "1:15 trimmed from the end")
        #expect(TimelineReadout.cutDone(length: time(4.2), left: time(31)).text == "Cut 4.2 s. 0:31 left.")
        #expect(TimelineReadout.cutDone(length: time(90), left: time(725.4)).text == "Cut 1:30. 12:05 left.")
        #expect(TimelineReadout.hint.isHint)
        #expect(TimelineReadout.tooShort.isHint)
        #expect(!TimelineReadout.splice(removed: time(4.2)).isHint)
    }

    @Test func rulerLabelsAreWholeSeconds() {
        #expect(TimelineText.rulerLabel(.zero) == "00:00")
        #expect(TimelineText.rulerLabel(time(5)) == "00:05")
        #expect(TimelineText.rulerLabel(time(750)) == "12:30")
    }

    @Test(arguments: [
        (600.0, 1.0), (80, 1), (79, 2), (40, 2), (33.3, 5), (16, 5), (15, 10), (8, 10), (7, 30), (2.7, 30), (2.6, 60),
        (1.4, 60), (1.3, 300), (0.27, 300), (0.26, 600), (0.14, 600), (0.13, 1800), (0.02, 7200), (0.0001, 86_400),
    ])
    func rulerLabelsStayEightyPointsApart(pointsPerSecond: Double, step: Double) {
        #expect(TimelineText.rulerStep(pointsPerSecond: pointsPerSecond) == time(step))
    }
}

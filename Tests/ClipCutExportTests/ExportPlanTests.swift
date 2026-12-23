import ClipCutCore
import Testing

@testable import ClipCutExport

func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value)! }

func makeProject(width: Int = 1920, height: Int = 1080, duration: MediaTime = seconds(10)) -> Project {
    Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: width, pixelHeight: height), duration: duration)
}

@Suite struct ExportPlanTests {
    func plan(
        width: Int = 1920, height: Int = 1080, duration: MediaTime = seconds(10), rate: Double = 60,
        settings: ExportSettings = ExportSettings()
    ) throws -> ExportPlan {
        try ExportPlan(
            project: makeProject(width: width, height: height, duration: duration),
            recordingFramesPerSecond: rate, settings: settings)
    }

    @Test(arguments: [
        // At or under 1920 x 1080 the recording's own size is kept.
        ((1280, 720), (1280, 720)),
        ((1920, 1080), (1920, 1080)),
        ((640, 1080), (640, 1080)),
        // Larger recordings are scaled down to fit, keeping their shape.
        ((3840, 2160), (1920, 1080)),
        ((2560, 1440), (1920, 1080)),
        ((3456, 2234), (1670, 1080)),
        ((5120, 1440), (1920, 540)),
        ((1080, 1920), (608, 1080)),
        ((1921, 1080), (1920, 1080)),
        // Odd sizes lose a pixel: the encoder needs even numbers, and nothing is scaled up.
        ((1281, 721), (1280, 720)),
        ((1919, 1079), (1918, 1078)),
        // No side is ever less than 2 pixels.
        ((16384, 1), (1920, 2)),
        ((1, 16384), (2, 1080)),
        ((1, 1), (2, 2)),
        ((16384, 16384), (1080, 1080)),
    ])
    func fitsInside1080pAndIsNeverScaledUp(recording: (Int, Int), expected: (Int, Int)) throws {
        let plan = try plan(width: recording.0, height: recording.1)
        #expect(plan.width == expected.0)
        #expect(plan.height == expected.1)
    }

    @Test func sizeLimitsComeFromTheSettings() throws {
        let small = ExportSettings(maxWidth: 641, maxHeight: 361)
        let plan = try plan(width: 1920, height: 1080, settings: small)
        #expect(plan.width == 640)
        #expect(plan.height == 360)
        // Limits that make no sense still give a size an encoder can take.
        let none = try self.plan(settings: ExportSettings(maxWidth: 0, maxHeight: -5))
        #expect(none.width == 2 && none.height == 2)
    }

    @Test(arguments: [
        (30.0, 30), (60.0, 60), (24.0, 24), (59.94, 60), (29.97, 30), (30.4, 30),
        // Never more than 60.
        (120.0, 60), (240.0, 60), (60.4, 60), (1e300, 60), (Double.infinity, 60),
        // A recording slower than one frame a second still gets one.
        (0.2, 1), (0.5, 1), (1.0, 1),
        // A rate that says nothing gets the highest, so no frame of the recording is lost.
        (0.0, 60), (-30.0, 60), (Double.nan, 60), (-Double.infinity, 60),
    ])
    func usesTheRecordingsFrameRateUpTo60(recorded: Double, expected: Int) throws {
        #expect(try plan(rate: recorded).framesPerSecond == expected)
    }

    @Test func frameRateLimitComesFromTheSettings() throws {
        #expect(try plan(rate: 60, settings: ExportSettings(maxFramesPerSecond: 30)).framesPerSecond == 30)
        #expect(try plan(rate: 60, settings: ExportSettings(maxFramesPerSecond: 0)).framesPerSecond == 1)
        #expect(try plan(rate: 1000, settings: ExportSettings(maxFramesPerSecond: 100_000)).framesPerSecond == 240)
    }

    @Test(arguments: [
        (1_500_000_000, 30, 45),
        (1_000_000_000, 60, 60),
        // A last part shorter than a frame still gets a frame.
        (1_000_000_001, 30, 31),
        (1_033_333_333, 30, 31),
        (1_033_333_334, 30, 32),
        (1, 60, 1),
        // The longest project.
        (86_400_000_000_000, 60, 5_184_000),
    ])
    func framesCoverTheWholeVideo(nanoseconds: Int64, rate: Int, expected: Int) throws {
        let duration = MediaTime(nanoseconds: nanoseconds)
        let plan = try plan(duration: duration, rate: Double(rate))
        #expect(plan.duration == duration)
        #expect(plan.frameCount == expected)
        // The last frame starts inside the video and ends at or after its end, less than a frame late.
        #expect(plan.time(ofFrame: plan.frameCount - 1) < duration)
        #expect(plan.time(ofFrame: plan.frameCount) >= duration)
        #expect(plan.time(ofFrame: plan.frameCount) - duration < plan.time(ofFrame: 1))
    }

    @Test func frameTimesAreWholeFramesFromZero() throws {
        let plan = try plan(duration: seconds(2), rate: 30)
        #expect(plan.time(ofFrame: 0) == .zero)
        #expect(plan.time(ofFrame: 1) == MediaTime(nanoseconds: 33_333_333))
        #expect(plan.time(ofFrame: 2) == MediaTime(nanoseconds: 66_666_666))
        #expect(plan.time(ofFrame: 30) == seconds(1))
        // An index outside the video gives its nearest end instead of a time that overflows.
        #expect(plan.time(ofFrame: -1) == .zero)
        #expect(plan.time(ofFrame: .max) == seconds(2))
        #expect(plan.sourceTime(ofFrame: -1) == nil)
        #expect(plan.sourceTime(ofFrame: 60) == nil)
    }

    @Test(arguments: [1, 7, 24, 30, 60, 240])
    func everyFrameShowsUntilTheNextOneStarts(rate: Int) throws {
        let plan = try plan(
            duration: seconds(2.01), rate: Double(rate), settings: ExportSettings(maxFramesPerSecond: 240))
        for index in 0..<plan.frameCount {
            let start = plan.time(ofFrame: index)
            #expect(plan.frame(showingAt: start) == index)
            if index > 0 { #expect(plan.frame(showingAt: start - MediaTime(nanoseconds: 1)) == index - 1) }
        }
        #expect(plan.frame(showingAt: plan.duration) == plan.frameCount - 1)
        #expect(plan.frame(showingAt: MediaTime(nanoseconds: .max)) == plan.frameCount - 1)
        #expect(plan.frame(showingAt: MediaTime(nanoseconds: -1)) == 0)
    }

    @Test func framesSkipTrimmedAndCutSpans() throws {
        var project = makeProject(duration: seconds(3))
        project.timeline.trim = TimeRange(start: seconds(0.5), end: seconds(2.5))
        project.timeline.cuts = [Timeline.Cut(id: "cut-1", range: TimeRange(start: seconds(1), end: seconds(1.5)))]
        let plan = try ExportPlan(project: project, recordingFramesPerSecond: 30)

        #expect(plan.duration == seconds(1.5))
        #expect(plan.duration == project.timeline.outputDuration)
        #expect(plan.frameCount == 45)
        #expect(plan.sourceTime(ofFrame: 0) == seconds(0.5))
        // Frame 14 is the last before the cut, and frame 15 the first after it.
        #expect(plan.sourceTime(ofFrame: 14) == seconds(0.5) + plan.time(ofFrame: 14))
        #expect(plan.sourceTime(ofFrame: 15) == seconds(1.5))
        #expect(plan.sourceTime(ofFrame: 44) == seconds(1.5) + plan.time(ofFrame: 29))
    }

    @Test(arguments: [1, 7, 24, 30, 60])
    func everyFrameShowsALaterMomentOfTheRecording(rate: Int) throws {
        var project = makeProject(duration: seconds(4))
        project.timeline.trim = TimeRange(start: MediaTime(nanoseconds: 123_456_789), end: seconds(3.7))
        project.timeline.cuts = [
            Timeline.Cut(id: "cut-1", range: TimeRange(start: seconds(1), end: MediaTime(nanoseconds: 1_333_333_337))),
            Timeline.Cut(id: "cut-2", range: TimeRange(start: seconds(2.2), end: seconds(2.9))),
        ]
        let plan = try ExportPlan(project: project, recordingFramesPerSecond: Double(rate))
        let kept = project.timeline.keptSegments
        var last: MediaTime?
        for index in 0..<plan.frameCount {
            let time = try #require(plan.sourceTime(ofFrame: index))
            #expect(kept.contains { $0.contains(time) })
            if let last { #expect(time > last) }
            last = time
        }
    }

    @Test func refusesAProjectThatIsNotValid() {
        var project = makeProject()
        project.recording.pixelWidth = 0
        project.timeline.trim = TimeRange(start: seconds(4), end: seconds(4))
        #expect(throws: ExportError.invalidProject(project.validate())) {
            try ExportPlan(project: project, recordingFramesPerSecond: 60)
        }
        #expect(project.validate().count == 2)
    }

    @Test func bitRateFollowsSizeAndRate() throws {
        // 0.07 bits for each pixel of each frame.
        #expect(try plan(rate: 60).bitRate == 8_709_120)
        #expect(try plan(rate: 30).bitRate == 4_354_560)
        #expect(try plan(width: 1280, height: 720, rate: 60).bitRate == 3_870_720)
        // Small videos get enough to stay readable.
        #expect(try plan(width: 64, height: 16, rate: 1).bitRate == 200_000)
    }

    @Test func estimatesTheFileSizeFromTheBitRate() throws {
        // 31 s at 8,709,120 bits a second is 33,747,840 bytes, plus 1% for the file's own tables.
        #expect(try plan(duration: seconds(31), rate: 60).estimatedFileSize == 34_085_318)
        // The longest project at the largest size a compositor can draw.
        let largest = ExportSettings(maxWidth: 16384, maxHeight: 16384, maxFramesPerSecond: 240)
        let plan = try plan(
            width: 16384, height: 16384, duration: ProjectLimits.maxDuration, rate: 240, settings: largest)
        #expect(plan.bitRate == 4_509_715_660)
        #expect(plan.estimatedFileSize == 49_191_978_419_280)
    }
}

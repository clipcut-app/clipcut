import ClipCutCore
import ClipCutExport
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct PreviewPlaybackTests {
    /// A 2880 × 1800 recording of 10 s with 2 s to 4 s cut: 8 s of finished video.
    func makeProject() throws -> Project {
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 2880, pixelHeight: 1800),
            duration: .milliseconds(10_000))
        return try project.applying(.cut(TimeRange(start: .milliseconds(2_000), end: .milliseconds(4_000))))
    }

    func makePlayback(_ project: Project? = nil, rate: Double = 30) throws -> PreviewPlayback {
        PreviewPlayback(plan: try ExportPlan(project: project ?? makeProject(), recordingFramesPerSecond: rate))
    }

    @Test func readsOutWhatSavingWrites() throws {
        let playback = try makePlayback(rate: 120)
        #expect(playback.readout == "1728 × 1080 · 60 FPS")
        #expect(try makePlayback(rate: 30).readout == "1728 × 1080 · 30 FPS")
    }

    @Test func playsTheFinishedVideoSkippingTheCut() throws {
        let playback = try makePlayback()
        playback.togglePlay(clock: 100)
        #expect(playback.isPlaying)
        playback.tick(clock: 101.5)
        #expect(playback.playhead == .milliseconds(1_500))
        #expect(playback.sourceTime == .milliseconds(1_500))
        // Past the splice the recording jumps 2 s ahead; the finished video does not.
        playback.tick(clock: 102.5)
        #expect(playback.playhead == .milliseconds(2_500))
        #expect(playback.sourceTime == .milliseconds(4_500))
    }

    @Test func stopsOnTheLastFrameThenStartsAgainFromTheBeginning() throws {
        let playback = try makePlayback()
        playback.togglePlay(clock: 0)
        playback.tick(clock: 60)
        #expect(!playback.isPlaying)
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(playback.frameIndex == playback.plan.frameCount - 1)
        #expect(playback.lastFrameTime < playback.plan.duration)

        playback.togglePlay(clock: 61)
        #expect(playback.isPlaying)
        #expect(playback.playhead == .zero)
    }

    @Test func followsAPlayerAndStopsAtTheEnd() throws {
        let playback = try makePlayback()
        playback.follow(.milliseconds(500))
        #expect(playback.playhead == .zero)

        playback.togglePlay(clock: 0)
        playback.follow(.milliseconds(1_510))
        #expect(playback.playhead == .milliseconds(1_500))
        // A player reporting a little behind never moves the playhead back.
        playback.follow(.milliseconds(1_400))
        #expect(playback.playhead == .milliseconds(1_500))
        playback.follow(.milliseconds(8_000))
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(!playback.isPlaying)
    }

    @Test func aClockFarAheadStopsAtTheEndWithoutOverflowing() throws {
        let playback = try makePlayback()
        playback.togglePlay(clock: 0)
        playback.tick(clock: 1e18)
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(!playback.isPlaying)
    }

    @Test func pausingKeepsThePlayhead() throws {
        let playback = try makePlayback()
        playback.togglePlay(clock: 0)
        playback.tick(clock: 1)
        playback.togglePlay(clock: 1.5)
        #expect(!playback.isPlaying)
        playback.tick(clock: 5)
        #expect(playback.playhead == .milliseconds(1_000))
    }

    @Test func theClockGoingBackDoesNotMoveThePlayheadBack() throws {
        let playback = try makePlayback()
        playback.seek(to: .milliseconds(3_000))
        playback.togglePlay(clock: 10)
        playback.tick(clock: 9)
        #expect(playback.playhead == .milliseconds(3_000))
    }

    @Test func theplayheadSitsOnFramesInsideTheVideo() throws {
        let playback = try makePlayback()
        playback.seek(to: .milliseconds(1_010))
        #expect(playback.playhead == .milliseconds(1_000))
        playback.seek(to: MediaTime(nanoseconds: -5))
        #expect(playback.playhead == .zero)
        playback.seek(to: .milliseconds(60_000))
        #expect(playback.playhead == playback.lastFrameTime)
    }

    @Test func framesThatDoNotFallOnWholeNanosecondsStepOneAtATime() throws {
        let playback = try makePlayback(rate: 60)
        for index in 1...120 {
            playback.step(frames: 1)
            #expect(playback.frameIndex == index)
            #expect(playback.playhead == playback.plan.time(ofFrame: index))
        }
        playback.step(frames: -1)
        #expect(playback.frameIndex == 119)
    }

    @Test func stepsBySecondsAndJumpsToTheEnds() throws {
        let playback = try makePlayback()
        playback.step(seconds: 1)
        #expect(playback.playhead == .milliseconds(1_000))
        playback.step(seconds: -5)
        #expect(playback.playhead == .zero)
        playback.toEnd()
        #expect(playback.playhead == playback.lastFrameTime)
        playback.step(frames: 1)
        #expect(playback.playhead == playback.lastFrameTime)
        playback.toStart()
        #expect(playback.playhead == .zero)
    }

    @Test func movingThePlayheadPauses() throws {
        let playback = try makePlayback()
        playback.togglePlay(clock: 0)
        playback.step(frames: 1)
        #expect(!playback.isPlaying)
    }

    @Test func anEditThatEndsTheVideoBeforeThePlayheadMovesItToTheEnd() throws {
        let project = try makeProject()
        let playback = try makePlayback(project)
        playback.seek(to: .milliseconds(7_000))
        playback.togglePlay(clock: 0)

        let shorter = try project.applying(.trim(TimeRange(start: .zero, end: .milliseconds(6_000))))
        playback.update(try ExportPlan(project: shorter, recordingFramesPerSecond: 30))
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(playback.playhead < .milliseconds(4_000))
        #expect(!playback.isPlaying)
    }

    @Test func learningTheRateKeepsPlayingFromTheSamePlace() throws {
        let project = try makeProject()
        let playback = PreviewPlayback(
            plan: try ExportPlan(project: project, recordingFramesPerSecond: 0), isRateKnown: false)
        playback.step(frames: 61)
        playback.togglePlay(clock: 0)
        playback.update(try ExportPlan(project: project, recordingFramesPerSecond: 30))
        #expect(playback.isPlaying)
        #expect(playback.playhead == .milliseconds(1_000))
        #expect(playback.frameIndex == 30)
    }

    @Test func anEditBeforeTheEndKeepsThePlayheadAndPlaying() throws {
        let project = try makeProject()
        let playback = try makePlayback(project)
        playback.seek(to: .milliseconds(1_000))
        playback.togglePlay(clock: 0)
        let edited = try project.applying(.setPadding(0.1))
        playback.update(try ExportPlan(project: edited, recordingFramesPerSecond: 30))
        #expect(playback.isPlaying)
        #expect(playback.playhead == .milliseconds(1_000))
    }

    @Test func voiceOverReadsWhereThePreviewIs() throws {
        let playback = try makePlayback()
        #expect(playback.accessibilityValue == "paused at 0 seconds of 8 seconds")
        playback.seek(to: .milliseconds(1_000))
        #expect(playback.accessibilityValue == "paused at 1 second of 8 seconds")
        playback.seek(to: .milliseconds(2_400))
        playback.togglePlay(clock: 0)
        #expect(playback.accessibilityValue == "playing at 2.4 seconds of 8 seconds")
        #expect(PreviewPlayback.spoken(.milliseconds(12_400)) == "12.4 seconds")
        #expect(PreviewPlayback.spoken(.milliseconds(65_000)) == "1 minute 5 seconds")
    }

    @Test func theFrameIsCentredWithItsMarginAndFillsTheRoom() {
        // Also past one saved pixel to one screen pixel.
        let small = PreviewFit(
            stage: CGSize(width: 1120, height: 594), savedWidth: 1280, savedHeight: 720, scale: 2
        ).frame
        #expect(small == CGRect(x: 89, y: 32, width: 942, height: 530))

        // Too big for the stage: fitted inside the 32 pt margin, proportions kept.
        let big = PreviewFit(
            stage: CGSize(width: 800, height: 600), savedWidth: 1920, savedHeight: 1080, scale: 1
        ).frame
        #expect(big.minX == 32)
        #expect(big.width == 736)
        #expect(abs(big.height - 414) < 0.001)
        #expect(abs(big.midY - 300) < 0.001)

        // A tall frame on a wide stage is held by its height.
        let tall = PreviewFit(
            stage: CGSize(width: 1000, height: 400), savedWidth: 1080, savedHeight: 1920, scale: 1
        ).frame
        #expect(tall.minY == 32)
        #expect(tall.height == 336)
        #expect(abs(tall.midX - 500) <= 0.5)

        // Room kept under the frame for a taller readout row moves the frame up.
        let raised = PreviewFit(
            stage: CGSize(width: 800, height: 600), savedWidth: 1920, savedHeight: 1080, scale: 2, bottomMargin: 64
        ).frame
        #expect(raised.minY >= 32)
        #expect(raised.maxY <= 536)

        // Every edge falls on a whole screen pixel.
        let odd = PreviewFit(
            stage: CGSize(width: 801.3, height: 577.7), savedWidth: 1918, savedHeight: 1078, scale: 2
        ).frame
        for edge in [odd.minX, odd.minY, odd.width, odd.height] {
            #expect((edge * 2).rounded() == edge * 2)
        }

        // A stage smaller than the margins gives an empty frame in its middle.
        let none = PreviewFit(stage: CGSize(width: 40, height: 40), savedWidth: 1920, savedHeight: 1080, scale: 2).frame
        #expect(none.width == 0)
        #expect(none.midX == 20)
    }

    @Test func theEditorPlansAgainAfterEveryEdit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PreviewPlaybackTests-\(UUID().uuidString)")
        let package = folder.appendingPathComponent("Recording.clipcut")
        try ProjectFile.save(try makeProject(), package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let model = EditorModel(try EditorPackage.open(package))
        let playback = try #require(model.playback)
        #expect(playback.plan.duration == .milliseconds(8_000))
        #expect(playback.plan.framesPerSecond == 60)
        #expect(playback.readout == "1728 × 1080")

        model.setRecordingFramesPerSecond(30)
        #expect(playback.plan.framesPerSecond == 30)
        #expect(playback.readout == "1728 × 1080 · 30 FPS")
        try model.apply(.trim(TimeRange(start: .zero, end: .milliseconds(9_000))))
        #expect(playback.plan.duration == .milliseconds(7_000))
        model.undo()
        #expect(playback.plan.duration == .milliseconds(8_000))
    }

    @Test func keptSpansKeepTheirPlannedTimesWhereTheMovieHasNoFrames() {
        func range(_ start: Int64, _ end: Int64) -> TimeRange {
            TimeRange(start: .milliseconds(start), end: .milliseconds(end))
        }
        // The movie's frames start 200 ms in: the first span's first 200 ms stay empty.
        let placed = PreviewMovieRules.place([range(0, 1_000), range(2_000, 3_000)], track: range(200, 2_500))
        #expect(
            placed == [
                PlacedSpan(source: range(200, 1_000), at: .milliseconds(200)),
                PlacedSpan(source: range(2_000, 2_500), at: .milliseconds(1_000)),
            ])
        // A span with no frames at all still takes its time.
        let later = PreviewMovieRules.place([range(0, 100), range(500, 900)], track: range(200, 2_500))
        #expect(later == [PlacedSpan(source: range(500, 900), at: .milliseconds(100))])
    }

    @Test func aMomentOfTheFinishedVideoIsFoundInTheRecording() {
        let time = MediaTime.milliseconds
        let spans = [
            PlacedSpan(source: TimeRange(start: time(0), end: time(500)), at: time(0)),
            PlacedSpan(source: TimeRange(start: time(1_050), end: time(2_000)), at: time(500)),
        ]
        #expect(PreviewMovieRules.span(at: time(499), in: spans) == spans[0])
        #expect(PreviewMovieRules.span(at: time(500), in: spans) == spans[1])
        #expect(PreviewMovieRules.span(at: time(0), in: []) == nil)
        #expect(PreviewMovieRules.sourceTime(at: time(500), in: spans[1]) == time(1_050))
        #expect(PreviewMovieRules.sourceTime(at: time(520), in: spans[1]) == time(1_070))
        // The part of a span with no frames shows its last one.
        #expect(PreviewMovieRules.sourceTime(at: time(1_600), in: spans[1]) < time(2_000))
        #expect(PreviewMovieRules.shownAt(time(1_200), in: spans[1]) == time(650))
        // Only the end of this frame is left, so it starts showing at the splice.
        #expect(PreviewMovieRules.shownAt(time(1_000), in: spans[1]) == time(500))
    }

    @Test func refusesMovieFramesOfNoSizeOrOverTheLimit() {
        #expect(PreviewMovieRules.isReadable(size: CGSize(width: 1920, height: 1080)))
        #expect(PreviewMovieRules.isReadable(size: CGSize(width: 16_384, height: 1)))
        #expect(!PreviewMovieRules.isReadable(size: .zero))
        #expect(!PreviewMovieRules.isReadable(size: CGSize(width: 0.5, height: 100)))
        #expect(!PreviewMovieRules.isReadable(size: CGSize(width: 16_385, height: 100)))
        #expect(!PreviewMovieRules.isReadable(size: CGSize(width: 100, height: CGFloat.nan)))
    }

    /// The refreshes of a display with `rate` of them a second, from its first.
    private func refresh(_ index: Int, of rate: Double) -> PreviewRefresh {
        PreviewRefresh(time: 100 + Double(index) / rate, duration: 1 / rate)
    }

    /// A zoom that has moved by so many steps.
    private func motion(_ steps: Int) -> PreviewMotion {
        PreviewMotion(
            view: CameraView(scale: 1 + Double(steps) / 1_000, center: NormalizedPoint(x: 0.5, y: 0.5)), cursor: nil)
    }

    @Test func aRefreshWithNothingNewAndNothingMovedDrawsNothing() {
        var redraw = PreviewRedraw()
        let still = motion(0)
        func draws(isNew: Bool = false, _ index: Int) -> Bool {
            redraw.shouldDraw(isNew: isNew, motion: still, at: refresh(index, of: 60), framesPerSecond: 60)
        }
        #expect(draws(0))
        redraw.drew(still, at: refresh(0, of: 60))
        // Playing a still screen: refreshes keep coming, frames do not.
        for index in 1...120 {
            #expect(!draws(index))
            let pauses = redraw.refreshed(isNew: false, isBusy: true)
            #expect(!pauses)
        }
        #expect(draws(isNew: true, 121))
        redraw.wake()
        #expect(!draws(121))
        redraw.invalidate()
        #expect(draws(121))
    }

    /// A second of a still screen, with something over it moving all the time.
    @Test(arguments: [(60, 60, 60), (120, 60, 60), (60, 30, 30), (120, 30, 30), (59.94, 60, 60)])
    func whatMovesIsDrawnAtTheSavedVideosRate(display: Double, saved: Int, expected: Int) {
        var redraw = PreviewRedraw()
        var drawn: [Int] = []
        for index in 0..<Int(display.rounded()) {
            let now = refresh(index, of: display)
            let moved = motion(index)
            guard redraw.shouldDraw(isNew: index == 0, motion: moved, at: now, framesPerSecond: saved) else { continue }
            redraw.drew(moved, at: now)
            drawn.append(index)
        }
        #expect(drawn.count == expected)
        // Evenly, or it would still look uneven.
        #expect(Set(zip(drawn, drawn.dropFirst()).map { $1 - $0 }).count == 1)
    }

    @Test func aPausedPictureIsDrawnAsSoonAsSomethingMoved() {
        var redraw = PreviewRedraw()
        redraw.drew(motion(0), at: refresh(0, of: 120))
        #expect(!redraw.shouldDraw(isNew: false, motion: motion(1), at: refresh(1, of: 120), framesPerSecond: 60))
        #expect(redraw.shouldDraw(isNew: false, motion: motion(1), at: refresh(1, of: 120), framesPerSecond: nil))
        #expect(!redraw.shouldDraw(isNew: false, motion: motion(0), at: refresh(1, of: 120), framesPerSecond: nil))
    }

    @Test func theCursorIsDrawnWhereTheMovieIsWhilePlayingAndAtThePlayheadWhenPaused() throws {
        let playback = try makePlayback()
        playback.seek(to: .milliseconds(1_000))
        let playhead = playback.playhead
        #expect(playback.drawingTime(movieAt: .milliseconds(1_500)) == playhead)
        playback.hold(.firstFrame)
        #expect(playback.drawingTime(movieAt: nil) == .zero)
        playback.togglePlay(clock: 0)
        // Not started yet.
        #expect(playback.drawingTime(movieAt: nil) == playhead)
        // Between two frames of the saved video, never back and never past the end.
        #expect(playback.drawingTime(movieAt: .milliseconds(1_507)) == .milliseconds(1_507))
        #expect(playback.drawingTime(movieAt: .milliseconds(900)) == playhead)
        #expect(playback.drawingTime(movieAt: .milliseconds(3_600_000)) == playback.lastFrameTime)
    }

    @Test func drawingHasFailedForTooLongAfterTwoSecondsWithoutAFrame() {
        var failures = DrawFailures()
        let start = ContinuousClock.now
        #expect(!failures.isRecent(at: start))
        /// Whether a failure so many milliseconds after the start is one too many.
        func fail(_ milliseconds: Int) -> Bool { failures.failed(at: start + .milliseconds(milliseconds)) }
        #expect([0, 700, 1_400, 1_999, 2_000].map(fail) == [false, false, false, false, true])
        #expect(failures.isRecent(at: start + .milliseconds(3_000)))
        #expect(!failures.isRecent(at: start + .milliseconds(3_001)))
        // The Mac slept in between.
        #expect(!fail(60_000))
        #expect(!fail(61_000))
        failures.drew()
        #expect(!failures.isRecent(at: start + .milliseconds(61_000)))
        #expect([61_900, 62_100].map(fail) == [false, false])
    }

    @Test func aMovieThatStopsAtOnePlaceFourTimesIsStuck() {
        var stops = PlayStops()
        #expect((1...3).map { _ in stops.stopped(at: .milliseconds(500)) } == [false, false, false])
        // It got on for a bit.
        #expect((1...4).map { _ in stops.stopped(at: .milliseconds(600)) } == [false, false, false, true])
    }

    @Test func theLinkPausesAfterItsIdleRefreshes() {
        var redraw = PreviewRedraw()
        redraw.drew(motion(0), at: refresh(0, of: 60))
        var pauses: [Bool] = []
        for _ in 0...PreviewRedraw.idleLimit { pauses.append(redraw.refreshed(isNew: false, isBusy: false)) }
        #expect(pauses == Array(repeating: false, count: PreviewRedraw.idleLimit) + [true])
        redraw.wake()
        let pausesAfterWaking = redraw.refreshed(isNew: false, isBusy: false)
        #expect(!pausesAfterWaking)
    }

    @Test func keysMoveThePlayheadAsTheSpecLists() throws {
        let playback = try makePlayback()
        #expect(playback.press(.right, shift: false, clock: 0))
        #expect(playback.frameIndex == 1)
        #expect(playback.press(.right, shift: true, clock: 0))
        #expect(playback.frameIndex == 31)
        #expect(playback.press(.left, shift: false, clock: 0))
        #expect(playback.frameIndex == 30)
        #expect(playback.press(.left, shift: true, clock: 0))
        #expect(playback.frameIndex == 0)
        #expect(playback.press(.end, shift: false, clock: 0))
        #expect(playback.playhead == playback.lastFrameTime)
        #expect(playback.press(.home, shift: false, clock: 0))
        #expect(playback.playhead == .zero)
    }

    @Test func spacePlaysAndPausesAndAKeyPausesPlayback() throws {
        let playback = try makePlayback()
        #expect(playback.press(.space, shift: false, clock: 10))
        #expect(playback.isPlaying)
        #expect(playback.press(.space, shift: false, clock: 11))
        #expect(!playback.isPlaying)
        #expect(playback.press(.space, shift: false, clock: 12))
        #expect(playback.press(.right, shift: false, clock: 12))
        #expect(!playback.isPlaying)
    }

    @Test func shiftWithSpaceHomeOrEndIsLeftAlone() throws {
        let playback = try makePlayback()
        playback.seek(to: .milliseconds(1_000))
        for key in [PreviewKey.space, .home, .end] {
            #expect(!playback.press(key, shift: true, clock: 0))
        }
        #expect(playback.playhead == .milliseconds(1_000))
        #expect(!playback.isPlaying)
    }

    @Test func readsMacKeyCodes() {
        #expect(PreviewKey(keyCode: 49) == .space)
        #expect(PreviewKey(keyCode: 123) == .left)
        #expect(PreviewKey(keyCode: 124) == .right)
        #expect(PreviewKey(keyCode: 115) == .home)
        #expect(PreviewKey(keyCode: 119) == .end)
        #expect(PreviewKey(keyCode: 0) == nil)
    }
}

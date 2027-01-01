import Testing

@testable import ClipCutCore

@Suite struct ZoomCameraTests {
    func project(_ regions: [ZoomRegion], enabled: Bool = true) -> Project {
        var project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1000, pixelHeight: 500), duration: .seconds(60))
        project.zoom = ZoomSettings(isEnabled: enabled, regions: regions)
        return project
    }

    func region(_ start: Double, _ end: Double, scale: Double = 1.6, focus: NormalizedPoint? = nil) -> ZoomRegion {
        ZoomRegion(
            id: "zoom-\(Int(start * 1000))", range: TimeRange(start: .seconds(start), end: .seconds(end)), scale: scale,
            focus: focus)
    }

    func move(_ seconds: Double, _ x: Double, _ y: Double) -> InputEvent {
        InputEvent(time: .seconds(seconds), kind: .move(x: x, y: y))
    }

    let middle = NormalizedPoint(x: 0.5, y: 0.5)

    @Test func easeCameraCurve() {
        #expect(ZoomCamera.ease(0) == 0)
        #expect(ZoomCamera.ease(1) == 1)
        #expect(abs(ZoomCamera.ease(0.5) - 0.791245) < 1e-5)
        #expect(abs(ZoomCamera.ease(0.25) - 0.206806) < 1e-5)
        #expect(ZoomCamera.ease(-1) == 0 && ZoomCamera.ease(2) == 1 && ZoomCamera.ease(.nan) == 0)
    }

    @Test func zoomOffOrOutsideARegionIsTheWholePicture() {
        let regions = [region(1, 3, focus: middle)]
        let off = ZoomCamera(project: project(regions, enabled: false), events: [])
        #expect(off.view(at: .seconds(2)) == .whole)
        let on = ZoomCamera(project: project(regions), events: [])
        #expect(on.view(at: .seconds(0.5)) == .whole)
        #expect(on.view(at: .seconds(3.5)) == .whole)
        #expect(on.view(at: MediaTime(nanoseconds: .min)) == .whole)
        #expect(on.view(at: MediaTime(nanoseconds: .max)) == .whole)
    }

    @Test func closesInOver600msAndPullsBackOver500ms() {
        let camera = ZoomCamera(project: project([region(1, 3, focus: middle)]), events: [])
        func scale(_ seconds: Double) -> Double { camera.view(at: .seconds(seconds)).scale }
        #expect(scale(1) == 1)
        #expect(abs(scale(1.3) - (1 + 0.6 * ZoomCamera.ease(0.5))) < 1e-9)
        #expect(scale(1.6) == 1.6)
        #expect(scale(2.99) == 1.6)
        #expect(abs(scale(3.25) - (1 + 0.6 * (1 - ZoomCamera.ease(0.5)))) < 1e-9)
        #expect(scale(3.5) == 1)
    }

    @Test func aShortZoomPullsBackFromWhereItGot() {
        let camera = ZoomCamera(project: project([region(1, 1.3, focus: middle)]), events: [])
        let reached = 1 + 0.6 * ZoomCamera.ease(0.5)
        #expect(abs(camera.view(at: .seconds(1.3)).scale - reached) < 1e-9)
        #expect(abs(camera.view(at: .seconds(1.55)).scale - (1 + (reached - 1) * (1 - ZoomCamera.ease(0.5)))) < 1e-9)
    }

    @Test func focusIsKeptInsideThePicture() {
        let corner = NormalizedPoint(x: 0, y: 1)
        let view = ZoomCamera(project: project([region(1, 3, scale: 2, focus: corner)]), events: []).view(
            at: .seconds(2))
        #expect(view == CameraView(scale: 2, center: NormalizedPoint(x: 0.25, y: 0.75)))
    }

    @Test func followsAStillPointerAndStartsWhereItFirstAppears() {
        let camera = ZoomCamera(project: project([region(5, 9, scale: 2)]), events: [move(6, 600, 200)])
        for seconds in [5.6, 5.9, 8.5] {
            let center = camera.view(at: .seconds(seconds)).center
            #expect(abs(center.x - 0.6) < 1e-9 && abs(center.y - 0.4) < 1e-9)
        }
    }

    @Test func aFirstClickWithNoEarlierMovementIsClosedInOn() {
        let press = InputEvent(time: .seconds(2), kind: .press(.left, x: 600, y: 150))
        let camera = ZoomCamera(project: project([region(2, 4, scale: 4)]), events: [press])
        for milliseconds in stride(from: 2001, through: 4500, by: 100) {
            let view = camera.view(at: .milliseconds(Int64(milliseconds)))
            let margin = 0.5 / view.scale
            #expect(abs(view.center.x - min(max(0.6, margin), 1 - margin)) < 1e-9)
            #expect(abs(view.center.y - min(max(0.3, margin), 1 - margin)) < 1e-9)
        }
    }

    @Test func withNoPointerEventsTheViewCentres() {
        let camera = ZoomCamera(project: project([region(1, 3, scale: 2)]), events: [])
        #expect(camera.view(at: .seconds(2)) == CameraView(scale: 2, center: middle))
    }

    @Test func aZoomRunningToTheEndOfTheRecordingEndsZoomedIn() {
        let camera = ZoomCamera(project: project([region(58, 60)]), events: [])
        #expect(abs(camera.view(at: .seconds(60)).scale - 1.6) < 1e-12)
    }

    /// Of zooms too close to pull back in between, the later in the list plays, so a frame
    /// reads one region however many overlap.
    @Test func oneZoomMovesTheViewAtATime() {
        let camera = ZoomCamera(
            project: project([region(3, 4, scale: 3), region(1, 10), region(10.5, 12, scale: 2)]), events: [])
        #expect(camera.regionCount == 2)
        #expect(abs(camera.view(at: .seconds(3.8)).scale - 1.6) < 1e-12)
        #expect(camera.view(at: .seconds(10.5)) == .whole)
        #expect(camera.view(at: .seconds(11.5)).scale == 2)

        let pile = (0..<ProjectLimits.maxZoomRegions).map { index in
            ZoomRegion(
                id: "zoom-\(index)", range: TimeRange(start: .milliseconds(Int64(index)), end: .seconds(59)),
                scale: 2)
        }
        #expect(ZoomCamera(project: project(pile), events: []).regionCount == 1)
    }

    /// Planned zooms can be exactly `zoomOut` apart: clicks 2 s apart, held 1.5 s.
    /// Seconds as Double round 0.006 + 1.5 + 0.5 above 2.006, so the check is in nanoseconds.
    @Test func plannedZoomsExactlyAPullBackApartAreBothKept() {
        var planned = project([])
        let clicks = [6, 2006].map { milliseconds in
            InputEvent(time: .milliseconds(Int64(milliseconds)), kind: .press(.left, x: 500, y: 250))
        }
        planned.zoom.regions = ZoomPlanner.regions(for: clicks, in: planned)
        #expect(planned.zoom.regions.count == 2)
        let camera = ZoomCamera(project: planned, events: clicks)
        #expect(camera.regionCount == 2)
        #expect(abs(camera.view(at: .milliseconds(2606)).scale - 1.6) < 1e-12)
    }

    @Test func aPointerTrackIsReusedOnlyForTheSameRecordingSize() {
        let events = [move(0, 200, 100), move(1.5, 800, 400)]
        let edited = project([region(1, 3, scale: 2)])
        let track = PointerTrack(events: events, recording: edited.recording)
        let reused = ZoomCamera(project: edited, pointer: track)
        let fresh = ZoomCamera(project: edited, events: events)
        for milliseconds in stride(from: 1000, through: 3500, by: 50) {
            #expect(
                reused.view(at: .milliseconds(Int64(milliseconds)))
                    == fresh.view(at: .milliseconds(Int64(milliseconds))))
        }

        var other = edited
        other.recording.pixelWidth = 2000
        let mismatched = ZoomCamera(project: other, pointer: track)
        #expect(mismatched.pointerSampleCount == 0)
        #expect(mismatched.view(at: .seconds(2)).center == middle)
    }

    /// Leaving is one move to outside the area, and nothing until the pointer comes back.
    @Test func theViewStaysWhereThePointerWasLastSeenUntilItComesBack() {
        let inside = [move(0, 400, 250), move(1.5, 950, 200)]
        let zoomed = project([region(1, 9, scale: 2)])
        for out in [(1000.0, 200.0), (980, -1), (-1, 250), (700, 500), (-1, -1)] {
            let camera = ZoomCamera(project: zoomed, events: inside + [move(1.6, out.0, out.1), move(5, 300, 400)])
            let stayed = ZoomCamera(project: zoomed, events: inside)
            for milliseconds in stride(from: 1000, through: 4990, by: 10) {
                let time = MediaTime.milliseconds(Int64(milliseconds))
                #expect(camera.view(at: time) == stayed.view(at: time))
            }
            // Back inside, it goes to the pointer without a jump.
            var last = camera.view(at: .milliseconds(4990)).center
            for milliseconds in stride(from: 5000, through: 7000, by: 10) {
                let center = camera.view(at: .milliseconds(Int64(milliseconds))).center
                #expect(center.x <= last.x + 1e-12 && last.x - center.x < 0.05)
                last = center
            }
            #expect(abs(last.x - 0.3) < 1e-3 && abs(last.y - 0.75) < 1e-9)
        }
    }

    @Test func aPointerThatStartsOutsideCountsAsWhereItFirstComesIn() {
        let zoomed = project([region(1, 5, scale: 2)])
        let camera = ZoomCamera(project: zoomed, events: [move(0, 1000, 100), move(3, 400, 200)])
        for seconds in [1.6, 2.9, 3.0, 3.5, 4.9] {
            let center = camera.view(at: .seconds(seconds)).center
            #expect(abs(center.x - 0.4) < 1e-9 && abs(center.y - 0.4) < 1e-9)
        }
        // One that never comes in is followed nowhere.
        let never = ZoomCamera(project: zoomed, events: [move(0, 1000, 100)])
        #expect(never.view(at: .seconds(3)).center == middle)
    }

    /// The views of a pointer that stays inside, written down before positions outside were left out.
    @Test func aPointerThatStaysInsideIsFollowedAsItWas() {
        let events = [
            move(0, 0, 0), move(0.9, 410, 120), move(1.204, 733.25, 499.75), move(1.206, 740, 480),
            InputEvent(time: .seconds(1.7), kind: .press(.left, x: 999.75, y: 260)), move(2.4, 512, 0),
            move(2.5, 88, 77),
        ]
        let camera = ZoomCamera(project: project([region(1, 3, scale: 4)]), events: events)
        let expected: [(Int64, Double, Double, Double)] = [
            (1100, 1.2073378840733695, 0.4141342755791594, 0.4141342755791594),
            (1250, 2.9818557223456343, 0.3842450427055234, 0.2724697846141747),
            (1400, 3.7851172353663896, 0.5897372342971726, 0.6583018999904762),
            (1650, 4.0, 0.718268374924619, 0.875),
            (1800, 4.0, 0.802805653109486, 0.8313599942694814),
            (2100, 4.0, 0.875, 0.5595654457024746),
            (2450, 4.0, 0.875, 0.47492020164368615),
            (2600, 4.0, 0.5975994476174018, 0.2520056052525613),
            (2900, 4.0, 0.1461214549010419, 0.16073993849567492),
            (3000, 4.0, 0.125, 0.15661532086790758),
            (3200, 2.1220145849401613, 0.23562514770090495, 0.23562514770090495),
        ]
        for (milliseconds, scale, x, y) in expected {
            let view = camera.view(at: .milliseconds(milliseconds))
            #expect(abs(view.scale - scale) < 1e-12 && abs(view.center.x - x) < 1e-12 && abs(view.center.y - y) < 1e-12)
        }
    }

    @Test func followingNeverOvershootsThePointer() {
        let events = [move(0, 200, 250), move(2, 800, 250)]
        let camera = ZoomCamera(project: project([region(1, 6, scale: 4)]), events: events)
        var last = 0.0
        for step in 0...3000 {
            let x = camera.view(at: .milliseconds(1600 + Int64(step))).center.x
            #expect(x >= 0.2 - 1e-12 && x <= 0.8 + 1e-12)
            #expect(x >= last - 1e-12)
            last = x
        }
        #expect(abs(last - 0.8) < 1e-3)
    }

    @Test func noJumpWhenAPositionAgesOutOfTheWindow() {
        let events = [move(0, 200, 250), move(1, 800, 250)]
        let camera = ZoomCamera(project: project([region(0.5, 6, scale: 4)]), events: events)
        for crossing in [1.0, 2.0] {
            let before = camera.view(at: MediaTime(nanoseconds: Int64(crossing * 1e9) - 1_000)).center.x
            let after = camera.view(at: MediaTime(nanoseconds: Int64(crossing * 1e9) + 1_000)).center.x
            #expect(abs(after - before) < 1e-6)
        }
    }

    @Test func aZoomThatReachesTheFirstKeptFrameIsClosedInThere() {
        var whole = project([region(0, 60, scale: 2, focus: middle)])
        let closed = CameraView(scale: 2, center: middle)
        func views(_ project: Project, from start: Double) -> [CameraView] {
            let camera = ZoomCamera(project: project, events: [])
            return [0, 0.001, 0.3, 0.6, 5].map { camera.view(at: .seconds(start + $0)) }
        }
        #expect(views(whole, from: 0).allSatisfy { $0 == closed })
        // With its start trimmed off, and with the start of the video cut off.
        whole.timeline.trim.start = .seconds(20)
        #expect(views(whole, from: 20).allSatisfy { $0 == closed })
        whole.timeline.cuts = [Timeline.Cut(id: "cut-1", range: TimeRange(start: .seconds(15), end: .seconds(30)))]
        #expect(views(whole, from: 30).allSatisfy { $0 == closed })
        // A click zoom that the trim runs through, also just before its end.
        for end in [20.01, 25] {
            var planned = project([region(19.9, end, focus: middle)])
            planned.timeline.trim.start = .seconds(20)
            let camera = ZoomCamera(project: planned, events: [])
            #expect(abs(camera.view(at: .seconds(20)).scale - 1.6) < 1e-12)
            #expect(camera.view(at: .seconds(end + 0.5)) == .whole)
        }
        // One that starts a moment later closes in as always.
        var later = project([region(20.001, 30, focus: middle)])
        later.timeline.trim.start = .seconds(20)
        #expect(views(later, from: 20)[0] == .whole)
        #expect(views(later, from: 20)[2].scale < 1.6)
    }

    /// Random projects: views stay in frame, never jump between neighbouring
    /// milliseconds, and do not depend on the order they are asked for.
    @Test func viewsAreContinuousInFrameAndOrderFree() {
        var random = SplitMix64(seed: 124)
        for _ in 0..<12 {
            var regions: [ZoomRegion] = []
            for _ in 0..<Int(random.next(in: 1...4)) {
                let start = Double(random.next(in: 0...8000)) / 1000
                let scale = 1 + Double(random.next(in: 0...300)) / 100
                let focus = random.next(in: 0...1) == 0 ? nil : NormalizedPoint(x: 0.3, y: 0.9)
                regions.append(
                    region(start, start + Double(random.next(in: 100...3000)) / 1000, scale: scale, focus: focus))
            }
            let events = (0..<Int(random.next(in: 0...30))).map { index in
                move(Double(index) * 0.3, Double(random.next(in: 0...1000)), Double(random.next(in: 0...500)))
            }
            let camera = ZoomCamera(project: project(regions), events: events)
            let views = (0...1200).map { camera.view(at: .milliseconds(Int64($0) * 10)) }
            for (earlier, later) in zip(views, views.dropFirst()) {
                #expect(abs(later.scale - earlier.scale) <= 0.2)
                #expect(abs(later.center.x - earlier.center.x) <= 0.2 && abs(later.center.y - earlier.center.y) <= 0.2)
            }
            for view in views {
                let margin = 0.5 / view.scale - 1e-12
                #expect(view.scale >= 1 && view.scale <= 4)
                #expect(view.center.x >= margin && view.center.x <= 1 - margin)
                #expect(view.center.y >= margin && view.center.y <= 1 - margin)
            }
            for index in [1100, 3, 640, 0, 999] {
                #expect(camera.view(at: .milliseconds(Int64(index) * 10)) == views[index])
            }
        }
    }

    @Test func hostileRegionsAndEventsStaySafe() {
        let regions = [
            region(4, 6, scale: 9, focus: NormalizedPoint(x: .nan, y: 2)),
            region(1, 5, scale: .infinity, focus: nil),
            ZoomRegion(id: "zoom-x", range: TimeRange(start: .seconds(3), end: .seconds(2)), scale: 2),
        ]
        let flood = (0..<20_000).map { move(1 + Double($0) / 20_000, Double($0 % 1000), 100) }
        let events = [move(0.5, .infinity, 0)] + flood
        let camera = ZoomCamera(project: project(regions), events: events)
        #expect(camera.pointerSampleCount <= 101)
        let view = camera.view(at: .seconds(5))
        #expect(view.scale == 4)
        #expect(view.center == NormalizedPoint(x: 0.5, y: 0.875))
        #expect(camera.view(at: .seconds(2.5)).scale == 1)
    }
}

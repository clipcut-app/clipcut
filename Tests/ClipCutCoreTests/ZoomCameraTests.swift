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

    @Test func followsAStillPointerAndCentresBeforeAnyEvent() {
        let camera = ZoomCamera(project: project([region(5, 9, scale: 2)]), events: [move(6, 600, 200)])
        #expect(camera.view(at: .seconds(5.9)).center == middle)
        let settled = camera.view(at: .seconds(8.5)).center
        #expect(abs(settled.x - 0.6) < 1e-3 && abs(settled.y - 0.4) < 1e-3)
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

import ClipCutCore
import Foundation
import Testing

@testable import ClipCutRender

@Suite struct CursorSmoothingTests {
    let recording = Recording(video: "media/screen.mov", pixelWidth: 1000, pixelHeight: 500)

    func at(_ milliseconds: Double) -> MediaTime { MediaTime(nanoseconds: Int64(milliseconds * 1_000_000)) }

    func move(_ milliseconds: Double, _ x: Double, _ y: Double) -> InputEvent {
        InputEvent(time: at(milliseconds), kind: .move(x: x, y: y))
    }

    func path(_ events: [InputEvent]) -> CursorPath { CursorPath(events: events, recording: recording) }

    func place(_ path: CursorPath, at milliseconds: Double, _ smoothing: Double) -> SIMD2<Double>? {
        path.position(at: at(milliseconds), smoothing: smoothing).map { SIMD2($0.x, $0.y) }
    }

    /// A move every 60th of a second from 0 to `end` milliseconds.
    func moves(until end: Double, _ place: (Double) -> (x: Double, y: Double)) -> [InputEvent] {
        (0...Int(end * 60 / 1000)).map { index in
            let time = Double(index) * 1000 / 60
            return move(time, place(time).x, place(time).y)
        }
    }

    @Test func withoutSmoothingThePathIsTheRecordedOne() {
        let path = path(
            moves(until: 1000) { (100 + $0 / 2, 200 + 30 * sin($0 / 40)) } + [
                InputEvent(time: at(1100), kind: .press(.left, x: 620, y: 210)), move(1300, -1, 210), move(1500, 5, 5),
            ])
        for time in stride(from: -10.0, through: 1700, by: 3) {
            let recorded = path.position(at: at(time)).map { SIMD2($0.x, $0.y) }
            #expect(place(path, at: time, 0) == recorded)
            #expect(place(path, at: time, -1) == recorded)
        }
    }

    @Test(arguments: [0.1, 0.5, 1])
    func steadyMovementIsUnchangedAndDoesNotTrail(_ smoothing: Double) throws {
        let path = path(moves(until: 1000) { (100 + $0 / 2, 400 - $0 / 5) })
        for time in stride(from: 0.0, through: 1000 - 160 * smoothing, by: 7) {
            let position = try #require(place(path, at: time, smoothing))
            #expect(abs(position.x - (100 + time / 2)) < 0.001)
            #expect(abs(position.y - (400 - time / 5)) < 0.001)
        }
    }

    @Test func tremorIsTakenOut() throws {
        // A hand shakes about ten times a second.
        let path = path(moves(until: 2000) { (100 + $0 / 4, 200 + 3 * sin($0 / 1000 * 2 * .pi * 10)) })
        func shake(_ smoothing: Double) throws -> Double {
            try stride(from: 300.0, through: 1700, by: 5).map { time in
                abs(try #require(place(path, at: time, smoothing)).y - 200)
            }.max() ?? 0
        }
        #expect(try shake(0) > 2.5)
        #expect(try shake(0.5) < 0.75)
        #expect(try shake(1) < 0.1)
    }

    @Test(arguments: [0.1, 0.5, 1])
    func clicksLandWhereTheyWereMade(_ smoothing: Double) throws {
        // Pressed on the way through a sharp turn, and released further on.
        var events = moves(until: 1000) { $0 < 500 ? (100 + $0 / 2, 200) : (350, 200 + ($0 - 500) / 2) }
        events += [
            InputEvent(time: at(505), kind: .press(.left, x: 351, y: 203)),
            InputEvent(time: at(640), kind: .release(.left, x: 350.25, y: 270.75)),
        ]
        let path = path(events)
        #expect(place(path, at: 505, smoothing) == SIMD2(351, 203))
        #expect(place(path, at: 640, smoothing) == SIMD2(350.25, 270.75))
        // It gets there and leaves without a jump. The pointer moves half a pixel a millisecond.
        var last = try #require(place(path, at: 300, smoothing))
        for time in stride(from: 301.0, through: 900, by: 1) {
            let next = try #require(place(path, at: time, smoothing))
            let step = next - last
            #expect((step * step).sum().squareRoot() < 1, "at \(time) ms")
            last = next
        }
    }

    @Test func aRestIsKept() {
        let path = path([move(0, 100, 100), move(2000, 300, 100)])
        #expect(place(path, at: 1000, 1) == SIMD2(100, 100))
        // Smoothing of a half looks 80 ms ahead, and getting there takes 50 ms at most.
        #expect(place(path, at: 1869, 0.5) == SIMD2(100, 100))
        #expect(place(path, at: 2081, 0.5) == SIMD2(300, 100))
        #expect(place(path, at: 3_600_000, 1) == SIMD2(300, 100))
    }

    @Test(arguments: [0.1, 0.5, 1])
    func leavingAndComingBackAreNotSmoothedOver(_ smoothing: Double) throws {
        var events = moves(until: 400) { (400 - $0, 250) }
        events += [move(410, -1, 250), move(700, 999, 400)]
        events += stride(from: 716.0, through: 1000, by: 16).map { move($0, 999 - ($0 - 700), 400) }
        let path = path(events)
        #expect(place(path, at: 409, smoothing) != nil)
        #expect(place(path, at: 410, smoothing) == nil)
        #expect(place(path, at: 699, smoothing) == nil)
        #expect(place(path, at: 700, smoothing) == SIMD2(999, 400))
        // Still on its side of the recording right after, and where it was last seen right before.
        #expect(try #require(place(path, at: 705, smoothing)).x > 990)
        #expect(try #require(place(path, at: 409.9, smoothing)) == SIMD2(0, 250))
        #expect(place(path, at: -1, smoothing) == nil)
    }

    @Test func thePointerDoesNotMoveToWhereARecordingSaysItLeft() {
        // A window that is minimised hides a pointer at rest with a move to its far corner.
        let path = path([move(0, 400, 200), move(1000, 1000, 500)])
        for time in stride(from: 800.0, to: 1000, by: 3) {
            #expect(place(path, at: time, 1) == SIMD2(400, 200))
        }
        #expect(place(path, at: 1000, 1) == nil)
    }

    @Test func oddTimesAreSafe() {
        let sameTime = path([move(100, 1, 1), move(100, 2, 2), move(100, 3, 3)])
        #expect(place(sameTime, at: 100, 1) == SIMD2(3, 3))
        #expect(place(sameTime, at: 150, 1) == SIMD2(3, 3))
        let late = path([move(0, 1, 1), InputEvent(time: MediaTime(nanoseconds: .max), kind: .move(x: 9, y: 9))])
        for time in [Int64.max, .max - 1, .max - 200_000_000, 0, .min] {
            _ = late.position(at: MediaTime(nanoseconds: time), smoothing: 1)
        }
        #expect(path([]).position(at: .zero, smoothing: 1) == nil)
    }

    @Test func thePlanSmoothsByTheProjectsSetting() throws {
        let events = moves(until: 1000) { $0 < 500 ? (100 + $0, 100) : (600, $0 - 400) }
        let arrow = CursorMetrics(width: 10, height: 10, hotSpotX: 0, hotSpotY: 0)
        func corner(_ smoothing: Double) throws -> SIMD2<Double> {
            var project = makeProject(
                recordingWidth: 1000, recordingHeight: 500, style: Style(padding: 0, cornerRadius: 0, shadow: 0))
            project.cursor.smoothing = smoothing
            let frame = try #require(
                CompositionPlan(project: project, events: events)
                    .cursorFrame(atOutput: .milliseconds(500), width: 1000, height: 500, metrics: arrow))
            return SIMD2(frame.x, frame.y)
        }
        #expect(try corner(0) == SIMD2(600, 100))
        // The turn is rounded inwards, more with more smoothing.
        let half = try corner(0.5)
        let full = try corner(1)
        #expect(half.x < 595 && half.y > 105)
        #expect(full.x < half.x && full.y > half.y)
        // Outside the documented range, which only a hand-made project has.
        #expect(try corner(7) == full)
        #expect(try corner(-1) == corner(0))
        #expect(try corner(.nan) == corner(0))
    }
}

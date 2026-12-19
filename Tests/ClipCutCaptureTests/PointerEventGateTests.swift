import ClipCutCore
import Testing

@testable import ClipCutCapture

@Suite struct PointerEventGateTests {
    let most = InputEvent.maxMagnitude

    func event(_ milliseconds: Int64, _ kind: InputEvent.Kind) -> InputEvent {
        InputEvent(time: .milliseconds(milliseconds), kind: kind)
    }

    @Test func clampsScrollAmountsToWhatAProjectCanStore() {
        var gate = PointerEventGate()
        #expect(gate.admit(event(1, .scroll(dx: 3e9, dy: -3e9)))?.kind == .scroll(dx: most, dy: -most))
        #expect(gate.admit(event(2, .scroll(dx: -.infinity, dy: .infinity)))?.kind == .scroll(dx: -most, dy: most))
        #expect(gate.admit(event(3, .scroll(dx: 2, dy: -1.5)))?.kind == .scroll(dx: 2, dy: -1.5))
        #expect(gate.leftOut == 0)
    }

    @Test func leavesOutEventsThatCannotBeStored() {
        var gate = PointerEventGate()
        let unstorable: [InputEvent] = [
            event(1, .move(x: .nan, y: 0)),
            event(1, .move(x: 0, y: .infinity)),
            event(1, .press(.left, x: most * 2, y: 0)),
            event(1, .release(.left, x: 0, y: -most * 2)),
            event(1, .scroll(dx: .nan, dy: 0)),
            event(1, .cursorShape("../arrow")),
            event(1, .cursorShape("")),
            event(-1, .move(x: 0, y: 0)),
            InputEvent(time: ProjectLimits.maxDuration + .milliseconds(1), kind: .move(x: 0, y: 0)),
        ]
        for event in unstorable { #expect(gate.admit(event) == nil) }
        #expect(gate.leftOut == unstorable.count)
        #expect(gate.admitted == 0)
        // A pointer outside the recorded area is still stored.
        #expect(gate.admit(event(1, .move(x: -40, y: most))) != nil)
        #expect(gate.admit(InputEvent(time: ProjectLimits.maxDuration, kind: .cursorShape("arrow"))) != nil)
    }

    @Test func anEventTimedBeforeTheOneAheadOfItTakesThatTime() {
        var gate = PointerEventGate()
        #expect(gate.admit(event(50, .move(x: 1, y: 1)))?.time == .milliseconds(50))
        #expect(gate.admit(event(20, .press(.left, x: 1, y: 1))) == event(50, .press(.left, x: 1, y: 1)))
        #expect(gate.admit(event(60, .release(.left, x: 1, y: 1)))?.time == .milliseconds(60))
        // An event that was left out does not move the clock.
        #expect(gate.admit(event(90, .move(x: .nan, y: 1))) == nil)
        #expect(gate.admit(event(70, .move(x: 2, y: 1)))?.time == .milliseconds(70))
    }

    @Test func nearTheLimitOnlyPressesReleasesAndCursorChangesAreKept() {
        var gate = PointerEventGate(limit: 6, reserve: 3)
        for index in 0..<3 { #expect(gate.admit(event(Int64(index), .move(x: 1, y: 1))) != nil) }
        #expect(gate.admit(event(3, .move(x: 2, y: 2))) == nil)
        #expect(gate.admit(event(3, .scroll(dx: 1, dy: 1))) == nil)
        #expect(gate.admit(event(4, .press(.left, x: 2, y: 2))) != nil)
        #expect(gate.admit(event(5, .cursorShape("text"))) != nil)
        #expect(gate.admit(event(6, .release(.left, x: 2, y: 2))) != nil)
        // The file is full.
        #expect(gate.admit(event(7, .press(.left, x: 2, y: 2))) == nil)
        #expect(gate.admitted == 6)
        #expect(gate.leftOut == 3)
    }

    @Test func whatComesThroughCanBeWrittenToAnEventsFile() throws {
        var gate = PointerEventGate()
        let values: [Double] = [0, -0.0, 12.5, most, -most, most.nextUp, 1e300, -1e300, .infinity, -.infinity, .nan]
        let times: [Int64] = [-5, 0, 40, 10, 86_400_000, 86_400_001, 30]
        var offered: [InputEvent] = []
        for (index, a) in values.enumerated() {
            let b = values[(index * 7 + 3) % values.count]
            let time = times[index % times.count]
            offered += [
                event(time, .move(x: a, y: b)), event(time, .press(.right, x: b, y: a)),
                event(time, .release(.other, x: a, y: a)), event(time, .scroll(dx: a, dy: b)),
                event(time, .cursorShape(index.isMultiple(of: 2) ? "arrow" : "a/b")),
            ]
        }
        let admitted = offered.compactMap { gate.admit($0) }
        #expect(admitted.count == gate.admitted)
        #expect(admitted.count + gate.leftOut == offered.count)
        #expect(admitted.count > 10)
        #expect(admitted.filter(\.isValid).count == admitted.count)
        #expect(try InputEventLog.decode(InputEventLog.encode(admitted)) == admitted)
    }

    @Test func theLimitsAreThoseOfAnEventsFile() {
        let gate = PointerEventGate()
        #expect(gate.limit == InputEventLog.maxEvents)
        #expect(gate.moveLimit == InputEventLog.maxEvents - InputEventLog.maxEvents / 20)
    }
}

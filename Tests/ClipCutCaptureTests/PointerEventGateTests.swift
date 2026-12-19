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

    @Test func nearTheEventCountLimitOnlyPressesReleasesAndCursorChangesAreKept() {
        var gate = PointerEventGate(maxEvents: 20)
        for index in 0..<19 { #expect(gate.admit(event(Int64(index), .move(x: 1, y: 1))) != nil) }
        #expect(gate.admit(event(19, .move(x: 2, y: 2))) == nil)
        #expect(gate.admit(event(19, .scroll(dx: 1, dy: 1))) == nil)
        #expect(gate.admit(event(20, .cursorShape("text"))) != nil)
        // The file is full.
        #expect(gate.admit(event(21, .press(.left, x: 2, y: 2))) == nil)
        #expect(gate.admitted == 20)
        #expect(gate.leftOut == 3)
    }

    @Test func nearTheSizeLimitOnlyPressesReleasesAndCursorChangesAreKept() throws {
        // Room for 18 moves of 51 bytes below 95% of the file, then one press of 71 bytes.
        var gate = PointerEventGate(maxSize: 1064)
        var admitted: [InputEvent] = []
        for index in 0..<30 { admitted += [gate.admit(event(Int64(index), .move(x: 1, y: 1)))].compactMap { $0 } }
        #expect(admitted.count == 18)
        #expect(gate.admit(event(40, .scroll(dx: 1, dy: 1))) == nil)
        admitted += [gate.admit(event(41, .press(.left, x: 1, y: 1)))].compactMap { $0 }
        #expect(admitted.count == 19)
        #expect(gate.admit(event(42, .release(.left, x: 1, y: 1))) == nil)
        #expect(gate.admit(event(43, .cursorShape("text"))) == nil)
        let file = try InputEventLog.encode(admitted)
        #expect(file.count <= gate.size)
        #expect(gate.size < 1064)
    }

    /// The gate counts bytes without writing the file, so its count must never be under.
    @Test func noLineIsLongerThanTheGateCountsForIt() throws {
        let header = try InputEventLog.encode([]).count
        let numbers: [Double] = [
            0, -0.0, 1, -1, 0.1, 1.0 / 3, -2.0 / 3, 1e-7, -1e-7, Double.leastNonzeroMagnitude, 123456.789,
            999999.999999, most, -most,
            1234.5, 0.30000000000000004, -Double.leastNormalMagnitude, 4.9e-5, 100000.00000000001,
        ]
        let late = ProjectLimits.maxDuration
        var events: [InputEvent] = [
            InputEvent(time: late, kind: .cursorShape(String(repeating: "w", count: ProjectLimits.maxIDLength))),
            InputEvent(time: .zero, kind: .cursorShape("a")),
        ]
        for (index, a) in numbers.enumerated() {
            let b = numbers[(index * 5 + 2) % numbers.count]
            for time in [MediaTime.zero, late] {
                events += [
                    InputEvent(time: time, kind: .move(x: a, y: b)),
                    InputEvent(time: time, kind: .press(.other, x: a, y: b)),
                    InputEvent(time: time, kind: .release(.right, x: b, y: a)),
                    InputEvent(time: time, kind: .press(.left, x: a, y: a)),
                    InputEvent(time: time, kind: .scroll(dx: a, dy: b)),
                ]
            }
        }
        for event in events {
            let line = try InputEventLog.encode([event]).count - header
            let counted = PointerEventGate.lineSize(of: event)
            #expect(line <= counted, "\(event)")
            // And not so far over that a file fills long before it is full.
            #expect(counted - line <= 24, "\(event)")
        }
        #expect(header + 1 <= PointerEventGate.fileOverhead)
    }

    /// The same check over many numbers, since each system prints numbers its own way.
    @Test func noLineOfRandomNumbersIsLongerThanTheGateCountsForIt() throws {
        let header = try InputEventLog.encode([]).count
        var generator = SystemRandomNumberGenerator()
        var events: [InputEvent] = []
        for index in 0..<2000 {
            let x = Double.random(in: -most...most, using: &generator)
            // Small, short and long numbers.
            let y = [x / 1e9, (x * 4).rounded() / 4, Double(Int(x)), x][index % 4]
            let time = MediaTime(nanoseconds: Int64.random(in: 0...ProjectLimits.maxDuration.nanoseconds))
            let kinds: [InputEvent.Kind] = [
                .move(x: x, y: y), .press(.right, x: y, y: x), .release(.other, x: x, y: y), .scroll(dx: y, dy: x),
            ]
            events.append(InputEvent(time: time, kind: kinds[index % 4]))
        }
        let tooShort = try events.filter { event in
            try InputEventLog.encode([event]).count - header > PointerEventGate.lineSize(of: event)
        }
        #expect(tooShort.isEmpty)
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
        let file = try InputEventLog.encode(admitted)
        #expect(try InputEventLog.decode(file) == admitted)
        #expect(file.count <= gate.size)
    }

    @Test func theLimitsAreNeverAboveThoseOfAnEventsFile() {
        let gate = PointerEventGate()
        #expect(gate.maxEvents == InputEventLog.maxEvents)
        #expect(gate.maxSize == InputEventLog.maxSize)
        let wide = PointerEventGate(maxEvents: .max, maxSize: .max)
        #expect(wide.maxEvents == InputEventLog.maxEvents)
        #expect(wide.maxSize == InputEventLog.maxSize)
    }
}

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
        // Moves and scrolls may be 21 of them, and the last place is for hiding the cursor.
        var gate = PointerEventGate(maxEvents: 22)
        #expect(gate.admit(event(0, .move(x: 1, y: 1))) != nil)
        for index in 1..<21 { #expect(gate.admit(event(Int64(index), .scroll(dx: 1, dy: 1))) != nil) }
        #expect(gate.admit(event(21, .scroll(dx: 1, dy: 1))) == nil)
        // One place is left, and only a position that is left out may take it.
        #expect(gate.admit(event(23, .cursorShape("text"))) == nil)
        #expect(gate.admit(event(24, .press(.left, x: 2, y: 2))) == event(24, .move(x: -1, y: -1)))
        // The file is full.
        #expect(gate.admit(event(25, .move(x: 3, y: 3))) == nil)
        #expect(gate.admit(event(26, .press(.left, x: 3, y: 3))) == nil)
        #expect(gate.admitted == 22)
        #expect(gate.leftOut == 5)
    }

    @Test func nearTheSizeLimitOnlyPressesReleasesAndCursorChangesAreKept() throws {
        // Room for 54 moves of 51 bytes below 95% of the file, then a press of 71 bytes between
        // two moves of 53 bytes to outside the area.
        var gate = PointerEventGate(maxSize: 3000)
        var admitted: [InputEvent] = []
        for index in 0..<60 { admitted += [gate.admit(event(Int64(index), .move(x: 1, y: 1)))].compactMap { $0 } }
        #expect(admitted.count == 55)
        #expect(admitted.last == event(54, .move(x: -1, y: -1)))
        #expect(gate.admit(event(60, .scroll(dx: 1, dy: 1))) == nil)
        admitted += [gate.admit(event(61, .press(.left, x: 1, y: 1)))].compactMap { $0 }
        #expect(admitted.count == 56)
        #expect(gate.admit(event(63, .cursorShape("text"))) == nil)
        admitted += [gate.admit(event(64, .release(.left, x: 2, y: 1)))].compactMap { $0 }
        #expect(admitted.last == event(64, .move(x: -1, y: -1)))
        #expect(gate.admit(event(65, .move(x: 3, y: 1))) == nil)
        let file = try InputEventLog.encode(admitted)
        #expect(file.count <= gate.size)
        #expect(gate.size < 3000)
    }

    /// Without this the cursor would stay where the last move put it for the rest of the recording.
    @Test func theCursorIsHiddenWheneverThePointerMovesWithoutRoomForIt() {
        var gate = PointerEventGate(maxEvents: 200)
        for index in 0..<190 { #expect(gate.admit(event(Int64(index), .move(x: 5, y: 5))) != nil) }
        let unknown = PointerEventGate.unknownPosition
        // A move that could not be stored anyway says nothing about where the pointer is.
        #expect(gate.admit(event(190, .move(x: .nan, y: 5))) == nil)
        #expect(gate.admit(event(191, .move(x: 6, y: 5))) == event(191, unknown))
        #expect(gate.admit(event(192, .move(x: 7, y: 5))) == nil)
        // A click shows where it was, until the pointer moves on.
        #expect(gate.admit(event(193, .press(.left, x: 7, y: 5))) != nil)
        #expect(gate.admit(event(194, .release(.left, x: 7, y: 5))) != nil)
        #expect(gate.admit(event(195, .scroll(dx: 0, dy: 1))) == nil)
        #expect(gate.admit(event(196, .cursorShape("text"))) != nil)
        #expect(gate.admit(event(197, .move(x: 8, y: 5))) == event(197, unknown))
        #expect(gate.admit(event(198, .move(x: 9, y: 5))) == nil)
        #expect(gate.admitted == 195)
    }

    /// However the events come, the last position in a full file is not one the pointer has left.
    @Test func aFullFileAlwaysHasRoomToHideTheCursor() {
        for limit in 1...60 {
            for bySize in [false, true] {
                var gate =
                    bySize ? PointerEventGate(maxSize: 64 + limit * 23) : PointerEventGate(maxEvents: limit)
                var last: InputEvent.Kind?
                for index in 0..<200 {
                    let x = Double(index)
                    let kind: InputEvent.Kind =
                        switch index % 7 {
                        case 0, 3: .press(.left, x: x, y: 0.25)
                        case 1: .cursorShape("text")
                        case 2: .scroll(dx: 1, dy: 0)
                        default: .move(x: x, y: 0.25)
                        }
                    let delivered = gate.admit(event(Int64(index), kind))
                    if let delivered {
                        switch delivered.kind {
                        case .move, .press, .release: last = delivered.kind
                        case .scroll, .cursorShape: break
                        }
                    }
                    switch kind {
                    case .scroll, .cursorShape: break
                    case .move, .press, .release:
                        #expect(last == nil || last == kind || last == PointerEventGate.unknownPosition)
                    }
                }
                #expect(bySize ? gate.size < gate.maxSize || gate.admitted == 0 : gate.admitted <= gate.maxEvents)
            }
        }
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

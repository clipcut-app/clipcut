import ClipCutCore
import Testing

@testable import ClipCutCapture

@Suite struct RecordingClockTests {
    @Test func theFirstFrameIsTimeZero() {
        let clock = RecordingClock()
        #expect(clock.time(at: 5_000) == nil)
        #expect(clock.frameTime(at: 7_000_000_000) == .zero)
        #expect(clock.frameTime(at: 7_016_000_000) == .milliseconds(16))
        #expect(clock.time(at: 8_000_000_000) == .milliseconds(1000))
        // A frame stamped before the first one is before the recording.
        #expect(clock.frameTime(at: 6_999_000_000) == .milliseconds(-1))
    }

    @Test func clockTimesTooFarApartDoNotTrap() {
        let clock = RecordingClock()
        #expect(clock.frameTime(at: .min) == .zero)
        #expect(clock.frameTime(at: .max) == MediaTime(nanoseconds: .max))
        let late = RecordingClock()
        #expect(late.frameTime(at: .max) == .zero)
        #expect(late.time(at: .min) == MediaTime(nanoseconds: .min))
    }
}

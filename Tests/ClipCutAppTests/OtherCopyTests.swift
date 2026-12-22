import Foundation
import Testing

@testable import ClipCutApp

/// `scripts/check-app.sh` checks the rest with two real copies of the built app.
@MainActor @Suite struct OtherCopyTests {
    typealias Launch = OtherCopy.Launch

    @Test func theCopyOpenedFirstStays() {
        let early = Launch(processID: 900, date: Date(timeIntervalSince1970: 100))
        let late = Launch(processID: 20, date: Date(timeIntervalSince1970: 101))
        #expect(early.cameBefore(late))
        #expect(!late.cameBefore(early))
    }

    /// Exactly one of two copies stays, whatever macOS knows about when they were opened.
    @Test func oneOfTwoCopiesStays() {
        let dates: [Date?] = [nil, Date(timeIntervalSince1970: 100), Date(timeIntervalSince1970: 101)]
        for one in dates {
            for two in dates {
                let (a, b) = (Launch(processID: 20, date: one), Launch(processID: 900, date: two))
                #expect(a.cameBefore(b) != b.cameBefore(a))
            }
        }
    }
}

import Testing

@testable import ClipCutApp

@Suite struct DiskWarningTests {
    let gigabyte: Int64 = 1_000_000_000

    @Test func showsOnlyBelowTwoGigabytesFree() {
        #expect(DiskWarning(freeBytes: 2 * gigabyte, writtenBytes: gigabyte, recordedFor: .seconds(60)) == nil)
        #expect(DiskWarning(freeBytes: 2 * gigabyte - 1, writtenBytes: gigabyte, recordedFor: .seconds(60)) != nil)
    }

    @Test func wordsMatchTheSpec() {
        // 100 MB a minute with 1.8 GB free: 18 minutes left.
        let warning = DiskWarning(freeBytes: 1_800_000_000, writtenBytes: 500_000_000, recordedFor: .seconds(300))
        #expect(warning?.sentence == "1.8 GB free. About 18 min left at this size.")
    }

    @Test func minutesRoundDown() {
        let warning = DiskWarning(freeBytes: 1_000_000_000, writtenBytes: 300_000_000, recordedFor: .seconds(60))
        #expect(warning?.minutesLeft == 3)
        let lastMinute = DiskWarning(freeBytes: 590_000_000, writtenBytes: 300_000_000, recordedFor: .seconds(60))
        #expect(lastMinute?.sentence == "590 MB free. About 1 min left at this size.")
    }

    @Test func underAMinuteSaysSo() {
        let warning = DiskWarning(freeBytes: 20_000_000, writtenBytes: 300_000_000, recordedFor: .seconds(60))
        #expect(warning?.minutesLeft == 0)
        #expect(warning?.sentence == "20 MB free. Less than a minute left at this size.")
    }

    @Test func withoutARateItSaysOnlyWhatIsFree() {
        // Too early to tell, or nothing written yet.
        let early = DiskWarning(freeBytes: gigabyte, writtenBytes: 50_000_000, recordedFor: .seconds(5))
        #expect(early?.minutesLeft == nil)
        #expect(early?.sentence == "1.0 GB free.")
        let still = DiskWarning(freeBytes: gigabyte, writtenBytes: 0, recordedFor: .seconds(60))
        #expect(still?.minutesLeft == nil)
    }

    @Test func sizesRoundDownSoTheyNeverOverstate() {
        #expect(DiskWarning.size(1_999_999_999) == "1.9 GB")
        #expect(DiskWarning.size(2_000_000_000) == "2.0 GB")
        #expect(DiskWarning.size(999_999_999) == "999 MB")
        #expect(DiskWarning.size(1_500_000) == "1 MB")
        #expect(DiskWarning.size(400_000) == "0 MB")
        #expect(DiskWarning.size(-5) == "0 MB")
    }

}

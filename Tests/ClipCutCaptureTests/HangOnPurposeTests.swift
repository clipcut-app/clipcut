import Foundation
import Testing

// Temporary: shows what CI prints for a test run that hangs. Removed before merge.
@Suite struct HangOnPurposeTests {
    @Test func waitsForeverWithoutAThread() async {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
    }

    @Test func blocksAThreadForever() {
        Thread.sleep(forTimeInterval: 3600)
    }
}

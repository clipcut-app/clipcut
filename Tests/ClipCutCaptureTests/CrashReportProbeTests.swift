import Testing

/// Temporary: crashes the test process to check that CI keeps the crash report. Reverted before merge.
@Suite struct CrashReportProbeTests {
    @Test func crashes() {
        let pointer = UnsafeMutablePointer<Int>(bitPattern: 8)!
        pointer.pointee = 1
    }
}

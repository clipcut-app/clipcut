import Testing

@testable import ClipCutApp

struct FreeSpaceTests {
    @Test func theImportantUsageFigureComesFirst() {
        #expect(FreeSpace.bytes(importantUsage: 50, plain: 20) == 50)
        #expect(FreeSpace.bytes(importantUsage: 50, plain: 0) == 50)
        #expect(FreeSpace.bytes(importantUsage: 50, plain: nil) == 50)
    }

    @Test func thePlainFigureStandsInWhenTheFirstIsZeroOrMissing() {
        #expect(FreeSpace.bytes(importantUsage: 0, plain: 20) == 20)
        #expect(FreeSpace.bytes(importantUsage: nil, plain: 20) == 20)
    }

    @Test func aFullDiskStillReadsZero() {
        #expect(FreeSpace.bytes(importantUsage: 0, plain: 0) == 0)
        #expect(FreeSpace.bytes(importantUsage: nil, plain: 0) == 0)
        #expect(FreeSpace.bytes(importantUsage: 0, plain: nil) == 0)
    }

    @Test func aVolumeThatDoesNotSayIsNotFull() {
        #expect(FreeSpace.bytes(importantUsage: nil, plain: nil) == nil)
    }
}

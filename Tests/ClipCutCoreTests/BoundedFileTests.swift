import Foundation
import Testing

@testable import ClipCutCore

@Suite struct BoundedFileTests {
    func temporaryFile(_ contents: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try contents.write(to: url)
        return url
    }

    @Test(arguments: [0, 1, 65_535, 65_536, 65_537, 200_001])
    func readsTheWholeFile(size: Int) throws {
        let contents = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = try temporaryFile(contents)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(try BoundedFile.contents(of: url, limit: size) == contents)
        #expect(try BoundedFile.contents(of: url, limit: size + 1) == contents)
    }

    @Test func refusesAFileOneByteOverTheLimit() throws {
        let url = try temporaryFile(Data(count: 65_537))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(throws: BoundedFileError.tooLarge(limit: 65_536)) {
            try BoundedFile.contents(of: url, limit: 65_536)
        }
    }
}

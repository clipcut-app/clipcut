import ClipCutCapture
import ClipCutCore
import Foundation
import OSLog
import Testing

extension ExporterTests {
    /// Checks the numbers drawn in the frames of an exported movie.
    ///
    /// If they are wrong, the log gets what is needed to find out why: what each unreadable
    /// frame's band looks like, the numbers read from the same file a second time and from
    /// the recording, and both movies in base64.
    func expectNumbers(
        _ expected: [Int], in exported: Exported, at movie: URL, from recording: TestRecording,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let numbers = exported.frames.map(\.number)
        #expect(numbers == expected, sourceLocation: sourceLocation)
        guard numbers != expected else { return }
        // An export logs each frame it drew again. With nothing logged, it was lost after that.
        printExportLog()
        let recorded = recording.package.appendingPathComponent(recording.project.recording.video)
        for (index, frame) in exported.frames.enumerated() where frame.number == nil {
            let colors = bandColors(of: frame).joined(separator: " ")
            print("EVIDENCE frame \(index) at \(frame.seconds) s, band: \(colors)")
        }
        for (name, url) in [("exported", movie), ("recorded", recorded)] {
            do {
                let again = try await open(url).frames.map { $0.number.map(String.init) ?? "?" }
                print("EVIDENCE \(name), read again: \(again.joined(separator: " "))")
            } catch {
                print("EVIDENCE \(name), read again: \(error)")
            }
            printFile(url, as: name)
        }
    }

    /// Prints what the exports of this test run logged in the last minutes. Several run at the
    /// same time, so a line can be another test's.
    func printExportLog() {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(
                at: store.position(date: Date(timeIntervalSinceNow: -180)),
                matching: NSPredicate(format: "subsystem == %@", "io.github.clipcut-app.ClipCut"))
            for case let entry as OSLogEntryLog in entries where entry.category == "export" {
                print("EVIDENCE logged at \(entry.date): \(entry.composedMessage)")
            }
            print("EVIDENCE end of the export log")
        } catch {
            print("EVIDENCE no export log: \(error)")
        }
    }

    /// The colour in the middle of each cell of the band across the top, left to right, as
    /// blue/green/red. Every cell should be black or white.
    private func bandColors(of frame: ExportedFrame) -> [String] {
        let height = frame.width > 0 ? frame.pixels.count / 4 / frame.width : 0
        guard height > 0 else { return [] }
        let cell = frame.width / SyntheticPattern.bitCount
        return (0..<SyntheticPattern.bitCount).map { bit in
            let pixel = frame.pixel(
                x: bit * cell + cell / 2, y: SyntheticPattern.bandHeight(forHeight: height) / 2)
            return "\(pixel[0])/\(pixel[1])/\(pixel[2])"
        }
    }

    /// Prints a file in base64. Only for movies of `SyntheticPattern`, since a CI log is
    /// public, and only up to 300 kB, so a failure cannot flood it. Other tests print at
    /// the same time, so every line names the file and says which part it holds.
    private func printFile(_ url: URL, as name: String) {
        guard let data = try? Data(contentsOf: url), data.count <= 300_000 else {
            print("EVIDENCE \(name): missing or too large to print")
            return
        }
        let text = Array(data.base64EncodedString().utf8)
        let length = 2000
        let count = (text.count + length - 1) / length
        for part in 0..<count {
            let line = String(decoding: text[part * length..<min((part + 1) * length, text.count)], as: UTF8.self)
            print("EVIDENCE \(name) \(part + 1)/\(count) \(line)")
        }
    }
}

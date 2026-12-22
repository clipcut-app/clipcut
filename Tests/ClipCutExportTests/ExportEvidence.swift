import ClipCutCapture
import ClipCutCore
import Foundation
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
        let recorded = recording.package.appendingPathComponent(recording.project.recording.video)
        for (index, frame) in exported.frames.enumerated() where frame.number == nil {
            print("EVIDENCE frame \(index) at \(frame.seconds) s, band: \(bandLevels(of: frame))")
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

    /// The brightness in the middle of each cell of the band across the top, left to right.
    private func bandLevels(of frame: ExportedFrame) -> [Int] {
        let height = frame.width > 0 ? frame.pixels.count / 4 / frame.width : 0
        guard height > 0 else { return [] }
        let cell = frame.width / SyntheticPattern.bitCount
        return (0..<SyntheticPattern.bitCount).map { bit in
            let pixel = frame.pixel(
                x: bit * cell + cell / 2, y: SyntheticPattern.bandHeight(forHeight: height) / 2)
            return pixel.prefix(3).reduce(0) { $0 + Int($1) } / 3
        }
    }

    /// Prints a file in base64. Other tests print at the same time, so every line names the
    /// file and says which part it holds.
    private func printFile(_ url: URL, as name: String) {
        guard let data = try? Data(contentsOf: url), data.count <= 2_000_000 else {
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

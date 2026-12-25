import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct SilentTrial {
    static let flag = "/tmp/clipcut-blink"

    static func blink(_ on: Bool) {
        if on {
            _ = FileManager.default.createFile(atPath: flag, contents: nil)
        } else {
            try? FileManager.default.removeItem(atPath: flag)
        }
    }

    static func count(_ what: String) -> Int { TrialNotes.shared.notes.count { $0.contains(what) } }

    static func waitForPictures(_ wanted: Int, for seconds: Double) async throws -> Double? {
        let start = TrialNotes.shared.elapsed
        while TrialNotes.shared.elapsed < start + seconds, count("ENDED") == 0 {
            if count("got 0") >= wanted { return TrialNotes.shared.elapsed - start }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    @Test func trial() async throws {
        await KeeperWindow.ensure()
        let rounds = Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") ?? 5
        var held = 0
        for round in 1...rounds {
            Self.blink(false)
            TrialNotes.shared.reset()
            let clock = Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))
            do {
                let source = try DisplayCaptureSource(.init(framesPerSecond: 30))
                let samples = try await source.start()
                TrialNotes.shared.note("started")
                let reading = Task {
                    do {
                        for try await _ in samples {}
                        TrialNotes.shared.note("ENDED without an error")
                    } catch { TrialNotes.shared.note("ENDED \(error)") }
                }
                try await Task.sleep(for: .milliseconds(900))
                let (pictures, idle, answered) = (Self.count("got 0"), Self.count("got 1"), Self.count("ANSWERED"))
                TrialNotes.shared.note("BLINKS")
                Self.blink(true)
                let took = try await Self.waitForPictures(pictures + 3, for: 4)
                var line = "still: \(pictures) pictures, \(idle) idle, \(answered) taken; blinking: "
                if Self.count("ENDED") > 0 {
                    let end = TrialNotes.shared.notes.last { $0.contains("ENDED") } ?? ""
                    print("TRIAL \(clock) round \(round): \(line)\(end)")
                    await source.stop()
                    await reading.value
                    continue
                }
                line += took.map { String(format: "three pictures after %.2f", $0) }
                    ?? "\(Self.count("got 0") - pictures) pictures in 4 s DEAD"
                print("TRIAL \(clock) round \(round): \(line)")
                if took == nil {
                    // Once, long enough to see whether it comes back by itself.
                    held += 1
                    let before = Self.count("got")
                    let back = try await Self.waitForPictures(Self.count("got 0") + 3, for: held == 1 ? 120 : 8)
                    print(
                        "TRIAL    goes on blinking: \(back.map { "pictures again after \($0)" } ?? "never again"),"
                            + " \(Self.count("got") - before) samples")
                    for note in TrialNotes.shared.notes.prefix(30) { print("TRIAL    \(note)") }
                }
                await source.stop()
                await reading.value
            } catch {
                print("TRIAL \(clock) round \(round): ERROR \(error)")
                for note in TrialNotes.shared.notes.prefix(10) { print("TRIAL    \(note)") }
            }
        }
        Self.blink(false)
    }
}

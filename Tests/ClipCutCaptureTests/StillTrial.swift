import AppKit
import Synchronization
import Testing

@testable import ClipCutCapture

/// Films a still display, area or window, and looks at when the stream first sends anything.
@Suite(.serialized) struct StillTrial {
    static let flag = "/tmp/clipcut-blink"

    static func blink(_ on: Bool) {
        if on {
            _ = FileManager.default.createFile(atPath: flag, contents: nil)
        } else {
            try? FileManager.default.removeItem(atPath: flag)
        }
    }

    static func count(_ what: String) -> Int { TrialNotes.shared.notes.count { $0.contains(what) } }

    static func wait(for seconds: Double, until done: () -> Bool) async throws -> Bool {
        let end = TrialNotes.shared.elapsed + seconds
        while TrialNotes.shared.elapsed < end {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }

    /// The window of the other program that blinks.
    static func blinker() -> DisplayCaptureSource.Window? {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in all where window[kCGWindowOwnerName as String] as? String == "blink" {
            if let id = window[kCGWindowNumber as String] as? Int, let pid = window[kCGWindowOwnerPID as String] as? Int
            {
                return .init(id: CGWindowID(id), processID: pid_t(pid))
            }
        }
        return nil
    }

    @Test func trial() async throws {
        await KeeperWindow.ensure()
        let environment = ProcessInfo.processInfo.environment
        let rounds = Int(environment["ROUNDS"] ?? "") ?? 6
        let keepsGoing = environment["KEEP_GOING"] != nil
        let window = try #require(Self.blinker())
        let kinds: [(String, DisplayCaptureSource.Configuration)] = [
            ("display", .init(framesPerSecond: 30)),
            ("area", .init(area: CGRect(x: 60, y: 60, width: 160, height: 160), framesPerSecond: 30)),
            ("window", .init(window: window, framesPerSecond: 30)),
        ]
        for round in 1...rounds {
            let (kind, configuration) = kinds[round % 3]
            // Now and then a long one, well past the last look.
            let isLong = round % 40 < 3
            Self.blink(false)
            // The last colour change is over before the recording starts.
            try await Task.sleep(for: .milliseconds(200))
            TrialNotes.shared.reset()
            let clock = Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))
            let head = "TRIAL \(clock) round \(round) \(kind)\(isLong ? " long" : ""):"
            do {
                let source = try DisplayCaptureSource(configuration)
                let samples = try await source.start()
                TrialNotes.shared.note("started")
                let pictures = Atomic(0)
                let reading = Task {
                    do {
                        for try await sample in samples {
                            guard case .frame = sample else { continue }
                            if pictures.add(1, ordering: .relaxed).newValue == 1 { TrialNotes.shared.note("FRAME") }
                        }
                    } catch { TrialNotes.shared.note("ENDED \(error)") }
                }
                // Past the last look of a recording with no picture.
                let sent = try await Self.wait(for: 13) { Self.count("got") > 0 || Self.count("ENDED") > 0 }
                var line = ""
                if sent {
                    _ = try await Self.wait(for: 13) { Self.count("FRAME") > 0 || Self.count("ENDED") > 0 }
                    try await Task.sleep(for: isLong ? .seconds(13) : .milliseconds(300))
                } else {
                    // Silent for so long: is it alive after all?
                    Self.blink(true)
                    let alive = try await Self.wait(for: 6) { Self.count("got") > 0 }
                    line = alive ? "SILENT BUT ALIVE " : "DEAD "
                }
                let notes = TrialNotes.shared.notes
                func time(_ what: String) -> String {
                    notes.first { $0.contains(what) }.map { String($0.prefix { $0 != " " }) } ?? "-"
                }
                line += "started \(time("started")) sent \(time("got")) frame \(time("FRAME"))"
                line += " complete \(Self.count("got 0")) idle \(Self.count("got 1")) kept \(Self.count("KEPT"))"
                line += " used \(Self.count("USED")) taken \(Self.count("TAKEN"))"
                if let look = notes.first(where: { $0.contains("LAST LOOK") }) { line += " | \(look)" }
                if let end = notes.first(where: { $0.contains("ENDED") }) { line += " | \(end)" }
                print("\(head) \(line)")
                await source.stop()
                await reading.value
            } catch {
                print("\(head) ERROR \(error)")
            }
        }
        Self.blink(false)
        print("TRIAL done, keeps going: \(keepsGoing)")
    }
}

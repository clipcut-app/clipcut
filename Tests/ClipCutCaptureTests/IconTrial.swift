import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct IconTrial {
    /// The share of places nearer to `one` than to `other`.
    static func share(_ frame: [UInt8], like one: [UInt8], not other: [UInt8]) -> Double {
        var (near, all) = (0, 0)
        for (value, pair) in zip(frame, zip(one, other)) where abs(Int(pair.0) - Int(pair.1)) > 8 {
            all += 1
            if abs(Int(value) - Int(pair.0)) < abs(Int(value) - Int(pair.1)) { near += 1 }
        }
        return Double(near) / Double(max(all, 1))
    }

    @Test func trial() async throws {
        let rounds = Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") ?? 5
        try await OwnWindowCaptureTests.withFileOnDesktop { icons in
            let settings = DisplayCaptureSource.Configuration(displayID: CGMainDisplayID(), framesPerSecond: 30)
            var hiding = settings
            hiding.hidesDesktopIcons = true
            let shown = try #require(try await OwnWindowCaptureTests.brightness(settings, at: icons).last)
            let hidden = try #require(try await OwnWindowCaptureTests.brightness(hiding, at: icons).last)
            print("TRIAL \(icons.count) points, changed \(OwnWindowCaptureTests.changed(shown[...], hidden[...]))")
            for round in 1...rounds {
                do { try await one(round, hiding, icons, shown, hidden) } catch {
                    print("TRIAL round \(round): ERROR \(error)")
                    for note in TrialNotes.shared.notes.prefix(12) { print("TRIAL    \(note)") }
                }
            }
        }
    }

    func one(
        _ round: Int, _ hiding: DisplayCaptureSource.Configuration, _ icons: [CGPoint], _ shown: [UInt8],
        _ hidden: [UInt8]
    ) async throws {
        let isOpen = Mutex(false)
        let source = try DisplayCaptureSource(hiding) { configuration, output async throws(CaptureError) in
            try await DisplayCaptureSource.makeScreenStream(configuration, output: output) {
                TrialNotes.shared.note("look")
                return isOpen.withLock { $0 } ? DesktopIconWatch.openWindows() : []
            }
        }
        TrialNotes.shared.reset()
        let samples = try await source.start()
        TrialNotes.shared.note("started")
        // Seconds at which the first frame came, and the first without icons.
        let seen = Mutex<(first: Double?, firstShare: Double, gone: Double?, frames: Int)>((nil, 0, nil, 0))
        let watching = Task {
            for try await sample in samples {
                guard case .frame(let frame) = sample else { continue }
                let values = OwnWindowCaptureTests.brightness(of: frame.pixelBuffer, at: icons)
                let share = Self.share(values, like: shown, not: hidden)
                let now = TrialNotes.shared.elapsed
                seen.withLock {
                    $0.frames += 1
                    if $0.first == nil { ($0.first, $0.firstShare) = (now, share) }
                    if $0.gone == nil, share < 0.5 {
                        $0.gone = now
                        TrialNotes.shared.note("ICON GONE")
                    }
                }
            }
        }
        while seen.withLock({ $0.first }) == nil, TrialNotes.shared.elapsed < 15 { try await Task.sleep(for: .milliseconds(5)) }
        isOpen.withLock { $0 = true }
        TrialNotes.shared.note("window opens")
        let opened = TrialNotes.shared.elapsed
        var asked = false
        while seen.withLock({ $0.gone }) == nil, TrialNotes.shared.elapsed < opened + 14 {
            if !asked, TrialNotes.shared.elapsed > opened + 7 {
                asked = true
                TrialNotes.shared.note("asks for a screenshot")
                if let rescue = TrialNotes.shared.rescue.withLock({ $0 }) { Task { await rescue() } }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        await source.stop()
        _ = try? await watching.value
        let (first, firstShare, gone, frames) = seen.withLock { $0 }
        let took = gone.map { $0 - opened }
        print(
            "TRIAL round \(round): first \(first.map { String(format: "%.2f", $0) } ?? "never") like icon \(firstShare),"
                + " gone after \(took.map { String(format: "%.2f", $0) } ?? "NEVER"), \(frames) frames")
        if (took ?? 99) > 0.9 || firstShare < 0.5 || round <= 12 {
            var last = ""
            var again = 0
            for note in TrialNotes.shared.notes {
                // Runs of idle statuses are shortened.
                let kind = note.split(separator: " ").dropFirst().prefix(2).joined(separator: " ")
                if kind == last, kind.hasPrefix("got") { again += 1; continue }
                if again > 0 { print("TRIAL    ... \(again) more") }
                (last, again) = (kind, 0)
                print("TRIAL    \(note)")
            }
            if again > 0 { print("TRIAL    ... \(again) more") }
        }
    }
}

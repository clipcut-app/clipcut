import AppKit
import ClipCutCore
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// Pictures of the zoom lane to look at, and how long a scroll takes. Not for merging: it
/// always fails.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CLIPCUT_SCROLL"] != nil)) struct ZoomPictures {
    let width = 1400.0

    func zooms(_ spans: [(Double, Double)]) -> [ZoomRegion] {
        spans.enumerated().map { number, span in
            ZoomRegion(id: "zoom-\(number + 1)", range: range(span.0, span.1), scale: 1.6)
        }
    }

    func evenly(_ count: Int, every: Double, from: Double, lasting: [Double]) -> [(Double, Double)] {
        var spans: [(Double, Double)] = []
        for index in 0..<count {
            let start: Double = from + every * Double(index)
            spans.append((start, start + lasting[index % lasting.count]))
        }
        return spans
    }

    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .milliseconds(Int64(start * 1000)), end: .milliseconds(Int64(end * 1000)))
    }

    /// 60 scroll steps of 20 pt along an hour with 300 zooms, in the real view.
    @Test func scrolling() throws {
        var lines: [String] = []
        for (name, isOn, trial) in [("off", false, 60), ("every zoom", true, 10_000), ("as it is", true, 60)] {
            for round in 1...2 {
                zoomMost = trial
                let spans = evenly(300, every: 12, from: 1, lasting: [2])
                let timeline = try TimelineModelTests().makeTimeline(length: 3600, zooms: zooms(spans))
                if !isOn { try timeline.editor.apply(.setZoomEnabled(false)) }
                let full = width + 2 * Spacing.s5
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: full, height: EditorView.timelineHeight),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let view = NSHostingView(rootView: EditorTimeline(model: timeline.editor, timeline: timeline))
                window.contentView = view
                window.setContentSize(NSSize(width: full, height: EditorView.timelineHeight))
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
                #expect(timeline.stripWidth == width)
                _ = timeline.scrolled(.zoom(by: 8), atX: 700)
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
                var times: [Double] = []
                for _ in 0..<60 {
                    let began = ContinuousClock.now
                    #expect(timeline.scrolled(.move(by: -20), atX: 700))
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    CATransaction.flush()
                    times.append((ContinuousClock.now - began) / .milliseconds(1))
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
                }
                times.sort()
                let sum = times.reduce(0, +)
                lines.append(
                    "\(name) \(round): median \(times[30]) ms, mean \(sum / 60), 90th \(times[54]), most \(times[59])")
                window.contentView = nil
            }
        }
        zoomMost = 60
        for line in lines { print("SCROLL \(line)") }
    }
}

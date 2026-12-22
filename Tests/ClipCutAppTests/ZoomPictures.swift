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

    /// 60 scroll steps of 20 pt along an hour with 300 zooms, in the real view, and what
    /// it costs once the film stands still.
    @Test func scrolling() async throws {
        var lines: [String] = []
        let variants: [(name: String, isOn: Bool, cuts: Int)] = [
            ("off", false, 0), ("300 zooms", true, 0), ("off again", false, 0), ("300 zooms again", true, 0),
            ("off, 300 splices", false, 300),
        ]
        for variant in variants {
            for closer in [1.0, 2, 8] {
                let spans = evenly(300, every: 12, from: 1, lasting: [2])
                let timeline = try TimelineModelTests().makeTimeline(length: 3600, zooms: zooms(spans))
                if !variant.isOn { try timeline.editor.apply(.setZoomEnabled(false)) }
                for cut in 0..<variant.cuts {
                    try timeline.editor.apply(.cut(range(Double(cut) * 12 + 5, Double(cut) * 12 + 6)))
                }
                let full = width + 2 * Spacing.s5
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: full, height: EditorView.timelineHeight),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let view = NSHostingView(rootView: EditorTimeline(model: timeline.editor, timeline: timeline))
                window.contentView = view
                window.setContentSize(NSSize(width: full, height: EditorView.timelineHeight))
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(500))
                #expect(timeline.stripWidth == width)
                if closer > 1 { _ = timeline.scrolled(.zoom(by: closer), atX: 700) }
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(500))
                let resting = timeline.restingViewport
                #expect(resting == timeline.viewport)
                var times: [Double] = []
                for step in 0..<60 {
                    let began = ContinuousClock.now
                    if closer > 1 {
                        #expect(timeline.scrolled(.move(by: step < 40 ? -20 : 20), atX: 700))
                    } else {
                        timeline.markSpan(
                            from: .milliseconds(100_000), to: .milliseconds(Int64(200_000 + step * 20_000)))
                    }
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    CATransaction.flush()
                    times.append((ContinuousClock.now - began) / .milliseconds(1))
                    try await Task.sleep(for: .milliseconds(5))
                }
                #expect(timeline.restingViewport == resting)
                // The longest the main thread is taken after the last step.
                var stop = 0.0
                for _ in 0..<80 {
                    let began = ContinuousClock.now
                    try await Task.sleep(for: .milliseconds(5))
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    CATransaction.flush()
                    stop = max(stop, (ContinuousClock.now - began) / .milliseconds(1) - 5)
                }
                #expect(timeline.restingViewport == timeline.viewport)
                let middle = times.sorted()[30]
                lines.append(
                    "\(variant.name) at \(closer)x: median \(middle) ms, 90th \(times.sorted()[54]), most \(times.max() ?? 0), at rest \(stop)"
                )
                window.contentView = nil
            }
        }
        for line in lines { print("SCROLL \(line)") }
    }
}

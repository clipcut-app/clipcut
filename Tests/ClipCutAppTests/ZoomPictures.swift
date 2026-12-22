import AppKit
import ClipCutCore
import ClipCutDesign
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import ClipCutApp

/// Pictures of the zoom lane to look at, and how long a scroll takes. Not for merging: it
/// always fails.
@MainActor @Suite struct ZoomPictures {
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

    /// The strip as it is drawn, in the timeline's margins.
    func save(_ timeline: TimelineModel, focused: String? = nil, _ name: String) throws {
        let scale = timeline.viewport.scale(for: timeline.film, in: width)
        let selected = timeline.selectedZoom?.id
        let strip = ZStack(alignment: .topLeading) {
            TimelineDrawing(
                film: timeline.film, scale: scale, mark: nil, selectedSplice: nil, frameAspect: 16.0 / 9)
            ZoomLaneDrawing(zooms: timeline.zooms, scale: scale, selected: selected, focused: focused)
            if let zoom = timeline.zooms.first(where: { $0.id == focused }) {
                let box = ZoomLaneDrawing.box(zoom, scale: scale)
                let reach = zoom.id == selected && ZoomLaneDrawing.hasRing(box) ? ZoomLaneDrawing.ring : 0
                Color.clear
                    .frame(width: box.right - box.left, height: ZoomLaneDrawing.height)
                    .overlay { TimelineFocusBox(reach: reach) }
                    .position(x: (box.left + box.right) / 2, y: ZoomLaneDrawing.top + ZoomLaneDrawing.height / 2)
            }
            TimelinePlayhead(timeline: timeline, scale: scale)
        }
        .frame(width: width, height: EditorView.timelineHeight - EditorTimeline.barHeight)
        .padding(.horizontal, Spacing.s5)
        .background(Color(Palette.bench200))
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let folder = URL(
            filePath: ProcessInfo.processInfo.environment["CLIPCUT_GOLDEN_FAILURES"] ?? ".build/golden-failures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(name).actual.png")
        let to = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(to, image, nil)
        #expect(CGImageDestinationFinalize(to))
    }

    @Test func pictures() throws {
        let make = TimelineModelTests()
        let timeline = try make.makeTimeline(zooms: zooms([(4, 6), (9, 10.5), (14, 19), (31, 34)]))
        timeline.stripResized(to: width)
        try timeline.editor.apply(.trim(range(1.5, 40)))
        try timeline.editor.apply(.cut(range(23, 27)))
        try save(timeline, "zoom-lane-1-plain")
        try save(timeline, focused: "zoom-3", "zoom-lane-5-keyboard")
        timeline.selectZoom("zoom-3")
        try save(timeline, "zoom-lane-2-selected")
        try save(timeline, focused: "zoom-3", "zoom-lane-5-keyboard-selected")
        let start = try #require(timeline.selectedZoom).span.start
        _ = timeline.scrolled(.zoom(by: 4), atX: 0)
        let x = timeline.viewport.scale(for: timeline.film, in: width).x(of: start)
        _ = timeline.scrolled(.move(by: -(x + 200)), atX: 0)
        try save(timeline, "zoom-lane-4-starts-left-of-view")

        let spans = evenly(20, every: 170, from: 90, lasting: [2, 8, 14, 20])
        let hour = try make.makeTimeline(length: 3600, zooms: zooms(spans))
        hour.stripResized(to: width)
        try hour.editor.apply(.trim(range(60, 3500)))
        try hour.editor.apply(.cut(range(1500, 1700)))
        // The shortest kind: a bar.
        hour.selectZoom("zoom-5")
        try save(hour, "zoom-lane-3-hour")
        try save(hour, focused: "zoom-5", "zoom-lane-5-hour-keyboard-selected")
        hour.clearSelection()
        try save(hour, focused: "zoom-5", "zoom-lane-5-hour-keyboard")
        Issue.record("pictures drawn")
    }

    /// 60 scroll steps of 20 pt along an hour with 300 zooms, in the real view.
    @Test func scrolling() throws {
        var lines: [String] = []
        for (name, isOn, trial) in [("off", false, false), ("as it is", true, false), ("equatable", true, true)] {
            for round in 1...2 {
                zoomTrial = trial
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
        zoomTrial = false
        for line in lines { print("SCROLL \(line)") }
        Issue.record("timed: \(lines.joined(separator: "; "))")
    }
}

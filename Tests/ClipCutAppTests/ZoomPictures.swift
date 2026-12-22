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
            ("nothing", false, 0), ("300 splices", false, 300), ("300 zooms", true, 0), ("300 zooms again", true, 0),
        ]
        for variant in variants {
            for closer in [1.0, 2, 8] {
                let spans = evenly(300, every: 12, from: 1, lasting: [2])
                let timeline = try TimelineModelTests().makeTimeline(length: 3600, zooms: zooms(spans))
                if !variant.isOn { try timeline.editor.apply(.setZoomEnabled(false)) }
                for cut in 0..<variant.cuts {
                    try timeline.editor.apply(.cut(range(Double(cut) * 12 + 5, Double(cut) * 12 + 5.8)))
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
                try await Task.sleep(for: .milliseconds(900))
                #expect(timeline.stripWidth == width)
                if closer > 1 { _ = timeline.scrolled(.zoom(by: closer), atX: 700) }
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(900))
                let resting = timeline.restingViewport
                #expect(resting == timeline.viewport)
                var times: [Double] = []
                for step in 0..<60 {
                    let began = ContinuousClock.now
                    if closer > 1 {
                        #expect(timeline.scrolled(.move(by: step < 32 ? -20 : 20), atX: 700))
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
                for _ in 0..<160 {
                    let began = ContinuousClock.now
                    try await Task.sleep(for: .milliseconds(5))
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    CATransaction.flush()
                    stop = max(stop, (ContinuousClock.now - began) / .milliseconds(1) - 5)
                }
                #expect(timeline.restingViewport == timeline.viewport)
                if variant.isOn {
                    // The keyboard goes from zoom to zoom, as with Tab held down.
                    var steps: [Double] = []
                    for zoom in timeline.zooms.dropFirst(100).prefix(100) {
                        let began = ContinuousClock.now
                        timeline.reveal(zoom.span.start)
                        view.layoutSubtreeIfNeeded()
                        view.displayIfNeeded()
                        CATransaction.flush()
                        steps.append((ContinuousClock.now - began) / .milliseconds(1))
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    let sorted = steps.sorted()
                    lines.append(
                        "\(variant.name) at \(closer)x, tabbing: median \(sorted[50]) ms, 90th \(sorted[90]), most \(sorted[99])"
                    )
                }
                let middle = times.sorted()[30]
                lines.append(
                    "\(variant.name) at \(closer)x: median \(middle) ms, 90th \(times.sorted()[54]), most \(times.max() ?? 0), at rest \(stop)"
                )
                window.contentView = nil
            }
        }
        for count in [0, 300] {
            for closer in [1.0, 8] {
                for layered in [false, true, false, true] {
                    lines.append(try await marking(cuts: count, closer: closer, layered: layered))
                }
            }
        }
        for line in lines { print("SCROLL \(line)") }
    }

    /// The strip's drawing on its own, with a picture in every place on the film, while a
    /// span is marked. As it was, and with the mark in a layer of its own.
    func marking(cuts: Int, closer: Double, layered: Bool) async throws -> String {
        let timeline = try TimelineModelTests().makeTimeline(length: 3600)
        for cut in 0..<cuts {
            try timeline.editor.apply(.cut(range(Double(cut) * 12 + 5, Double(cut) * 12 + 5.8)))
        }
        let film = timeline.film
        var viewport = TimelineViewport()
        if closer > 1 { viewport.zoom(by: closer, around: 700, film: film, in: width) }
        let scale = viewport.scale(for: film, in: width)
        let places = FilmFrameLayout.places(
            on: film, scale: scale, frameWidth: FilmFrameLayout.height * 16.0 / 9, from: -12, to: width + 12)
        var frames: [MediaTime: FilmPicture] = [:]
        for (number, place) in places.enumerated() {
            frames[place.moment] = FilmPicture(
                image: try picture(number), from: place.moment, earliest: place.earliest)
        }
        func drawing(_ step: Int) -> AnyView {
            let mark = TimelineMark(start: .milliseconds(100_000), end: .milliseconds(Int64(200_000 + step * 20_000)))
            if layered {
                return AnyView(
                    TimelineDrawing(
                        film: film, scale: scale, mark: mark, selectedSplice: nil, frameAspect: 16.0 / 9,
                        frames: frames))
            }
            return AnyView(
                OldTimelineDrawing(
                    film: film, scale: scale, mark: mark, selectedSplice: nil, frameAspect: 16.0 / 9, frames: frames))
        }
        let frame = NSRect(x: 0, y: 0, width: width, height: EditorView.timelineHeight)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: drawing(0))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        var times: [Double] = []
        for step in 0..<60 {
            let began = ContinuousClock.now
            view.rootView = drawing(step)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            CATransaction.flush()
            times.append((ContinuousClock.now - began) / .milliseconds(1))
            try await Task.sleep(for: .milliseconds(5))
        }
        window.contentView = nil
        return
            "marking, drawing alone, \(layered ? "own layer" : "as before"), \(frames.count) pictures, \(cuts) cuts at \(closer)x: median \(times.sorted()[30]) ms, 90th \(times.sorted()[54])"
    }

    /// A picture of the size the film's are read at, with something in it.
    func picture(_ number: Int) throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for column in 0..<16 {
            context.setFillColor(red: Double(column) / 16, green: Double(number % 7) / 7, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: column * 10, y: 0, width: 10, height: 90))
        }
        return try #require(context.makeImage())
    }
}

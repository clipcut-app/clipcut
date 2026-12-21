import AppKit
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// The strip is measured once and its panel is given that width. A point too little, from
/// rounding on another display, must never wrap or squeeze a label.
@MainActor @Suite struct RecordingStripLayoutTests {
    enum Look: String, CaseIterable {
        case recording, lowDisk, saving, confirming, writeFailed
    }

    static func model(_ look: Look) -> RecorderToolbarModel {
        let model = RecorderToolbarModel()
        model.showsStrip = true
        model.phase = .recording
        model.recordingStartedAt = Date.now.addingTimeInterval(-3725)
        switch look {
        case .recording: break
        case .lowDisk:
            model.diskWarning = DiskWarning(
                freeBytes: 1_800_000_000, writtenBytes: 90_000_000, recordedFor: .seconds(60))
        case .saving:
            model.phase = .stopping(showsSaving: true)
        case .confirming:
            model.phase = .confirmingDiscard
        case .writeFailed:
            model.stopNotice = StopNotice(reason: .writeFailed, savedUpTo: .seconds(42), folder: "~/Movies/ClipCut")
        }
        return model
    }

    static func size(_ look: Look, offered width: CGFloat, scale: CGFloat) -> CGSize {
        let strip = RecordingStripView(model: model(look), actions: StripActions(), onMoved: {})
            .environment(\.displayScale, scale)
        let host = NSHostingController(rootView: strip)
        return host.sizeThatFits(in: CGSize(width: width, height: ToolbarPlacement.barSize.height))
    }

    /// Every label keeps its one line at full size, so the strip asks for the same width
    /// however little it is offered.
    @Test(arguments: Look.allCases, [CGFloat(1), 2])
    func noLabelGivesWay(look: Look, scale: CGFloat) {
        let ideal = NSHostingView(
            rootView: RecordingStripView(model: Self.model(look), actions: StripActions(), onMoved: {})
                .environment(\.displayScale, scale)
        ).fittingSize
        #expect(ideal.width > 200)
        #expect(ideal.height == ToolbarPlacement.barSize.height)
        for short in [CGFloat(1), 20, 100] {
            let given = Self.size(look, offered: ideal.width - short, scale: scale)
            // The measured width is rounded up to a whole point.
            #expect(given.width.rounded(.up) == ideal.width, "\(look.rawValue) at \(scale)x, \(short) pt short")
        }
    }
}

/// The panel can be narrower than what it holds, while it folds, unfolds or fits the strip.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RecordingToolbarEdgeTests {
    /// Where the SOURCE readout starts when the toolbar is laid out in `width`.
    static func sourceEdge(in width: CGFloat) async throws -> CGFloat {
        let defaults = try #require(UserDefaults(suiteName: "RecordingToolbarEdgeTests-\(UUID().uuidString)"))
        var edge: CGFloat?
        var view = RecordingToolbarView(
            model: RecorderToolbarModel(defaults: defaults), onClose: {}, onRecord: {}, onMoved: {})
        view.onSourceFrame = { edge = $0.minX }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: width, height: ToolbarPlacement.barSize.height),
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<100 where edge == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(edge)
    }

    @Test func theLeftEdgeStaysPutWhenThePanelIsNarrower() async throws {
        let full = try await Self.sourceEdge(in: ToolbarPlacement.barSize.width)
        #expect(full > 0)
        #expect(try await Self.sourceEdge(in: 500) == full)
    }
}

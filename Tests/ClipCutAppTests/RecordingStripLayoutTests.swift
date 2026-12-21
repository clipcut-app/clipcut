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

    static func size(_ look: Look, offered width: CGFloat?, scale: CGFloat = 2) -> CGSize {
        let strip = RecordingStripView(model: model(look), actions: StripActions(), onMoved: {})
            .environment(\.displayScale, scale)
        let host = NSHostingController(rootView: strip)
        return host.sizeThatFits(in: CGSize(width: width ?? 10_000, height: ToolbarPlacement.barSize.height))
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

// Temporary: numbers and pictures from the runner, to find out what squashes the label.
extension RecordingStripLayoutTests {
    @Test func printWhatTheStripLooksLike() throws {
        DesignFonts.useForTests(DesignFontsTests.fonts)
        for look in Look.allCases {
            let model = Self.model(look)
            for scale in [CGFloat(1), 2] {
                let host = NSHostingView(
                    rootView: RecordingStripView(model: model, actions: StripActions(), onMoved: {})
                        .environment(\.displayScale, scale))
                print("QA strip \(look.rawValue) \(scale)x fitting \(host.fittingSize)")
            }
            let detached = NSHostingView(
                rootView: RecordingStripView(model: model, actions: StripActions(), onMoved: {}))
            let width = ceil(detached.fittingSize.width)
            print("QA strip \(look.rawValue) detached \(detached.fittingSize) used \(width)")
            for given in [width, width - 3] {
                let host = NSHostingView(
                    rootView: RecordingToolbarView(model: model, onClose: {}, onRecord: {}, onMoved: {}))
                host.sizingOptions = []
                let window = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: given, height: 92), styleMask: [.borderless],
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: .now + 0.3)
                print("QA strip window scale \(window.backingScaleFactor)")
                let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let png = try #require(image.representation(using: .png, properties: [:]))
                print("##PNG \(look.rawValue)-\(Int(given))-\(Int(width)) \(png.base64EncodedString())")
                window.close()
            }
        }
    }
}

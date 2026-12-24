import AppKit
import SwiftUI
import Testing

@testable import ClipCutApp

/// The source's name is given two lines before any of it is cut.
@MainActor @Suite struct SourceReadoutTests {
    /// The width between the modes and Record.
    static let room: CGFloat = 162

    static func size(
        _ source: String, chevron: Bool = true, truncation: Text.TruncationMode = .tail, width: CGFloat = room
    ) -> CGSize {
        let view = SourceReadout(source: source, truncation: truncation, chevron: chevron)
        return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 92))
    }

    @Test func aNameTakesASecondLineBeforeItIsCut() {
        let one = Self.size("Studio Display")
        let whole = Self.size("Built-in Retina Display", width: 1000)
        let two = Self.size("Built-in Retina Display")
        #expect(whole.height == one.height)
        #expect(whole.width > Self.room)
        #expect(two.height >= one.height + 14)
        #expect(two.width <= Self.room)
        // Both lines fit beside Record.
        #expect(two.height <= 60)
    }

    @Test(arguments: [Text.TruncationMode.middle, .tail])
    func aNameTooLongForTwoLinesIsCutThere(truncation: Text.TruncationMode) {
        let long = "Safari, Release notes for the next version of everything, and then some more"
        let two = Self.size("Built-in Retina Display")
        let cut = Self.size(long, truncation: truncation)
        #expect(cut.height == two.height)
        #expect(cut.width <= Self.room)
    }

    /// The room the tests above count on, and Record keeps its place for any name.
    @Test func theToolbarKeepsItsParts() throws {
        var frames: [CGRect] = []
        let defaults = try #require(UserDefaults(suiteName: "SourceReadoutTests-\(UUID().uuidString)"))
        for name in ["LG", "Built-in Retina Display", String(repeating: "Display ", count: 20)] {
            let model = RecorderToolbarModel(defaults: defaults)
            model.displayName = name
            var view = RecordingToolbarView(model: model, onClose: {}, onRecord: {}, onMoved: {})
            view.onSourceFrame = { frames.append($0) }
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: ToolbarPlacement.barSize)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            #expect(host.fittingSize.height == ToolbarPlacement.barSize.height)
        }
        try #require(frames.count >= 3)
        #expect(Set(frames.map(\.minX)).count == 1)
        #expect(frames.allSatisfy { $0.maxX <= frames[0].minX + Self.room && $0.minY >= 16 && $0.maxY <= 76 })
    }
}

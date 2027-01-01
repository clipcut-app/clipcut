import AppKit
import SwiftUI
import Testing

@testable import ClipCutApp

/// The toolbar and the strip move when they are dragged by anything that is not a button.
@MainActor @Suite struct MoveHandleTests {
    @MainActor final class Bar {
        let model: RecorderToolbarModel
        let window: NSWindow
        var moves = 0

        init(_ model: RecorderToolbarModel) {
            self.model = model
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: ToolbarPlacement.barSize), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(
                rootView: RecordingToolbarView(
                    model: model, onClose: {}, onRecord: {}, onMoved: { [weak self] in self?.moves += 1 }))
            if model.showsStrip {
                let strip = RecordingStripView(model: model, actions: StripActions(), onMoved: {})
                window.setContentSize(NSHostingView(rootView: strip).fittingSize)
            }
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        /// What a press goes to, `x` from the bar's left end and `y` from its top.
        func handle(_ x: CGFloat, _ y: CGFloat = 46) -> MoveHandle.HandleView? {
            guard let view = window.contentView else { return nil }
            let point = CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
            return view.hitTest(view.convert(point, to: view.superview)) as? MoveHandle.HandleView
        }

        var width: CGFloat { window.frame.width }
    }

    static func model(_ mode: RecordingMode = .display) throws -> RecorderToolbarModel {
        let defaults = try #require(UserDefaults(suiteName: "MoveHandleTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        model.mode = mode
        model.displayName = "Built-in Retina Display"
        model.hasScreenAccess = true
        return model
    }

    /// Between Settings and the modes, between the modes and the source, over the source, by
    /// Record, after it, and in the rows of perforations.
    static let gaps: [(CGFloat, CGFloat)] = [
        (124, 46), (442, 46), (490, 44), (630, 46), (793, 46), (300, 6), (490, 86),
    ]
    /// Close, Settings, the three modes and Record.
    static let buttons: [CGFloat] = [54, 94, 183, 279, 375, 710]

    @Test func theSpaceBetweenTheButtonsMovesTheToolbar() throws {
        let bar = Bar(try Self.model())
        for (x, y) in Self.gaps { #expect(bar.handle(x, y)?.isGrip == false, "at \(x), \(y)") }
        #expect(bar.handle(17)?.isGrip == true)
        #expect(bar.handle(17)?.accessibilityLabel() == "Move toolbar")
        for x in Self.buttons { #expect(bar.handle(x) == nil, "at \(x)") }
        #expect(bar.handle(490, 44)?.toolTip == "Built-in Retina Display")
    }

    /// Record while it is off, and the source while it opens a list.
    @Test func buttonsNeverMoveIt() throws {
        let off = Bar(try Self.model(.area))
        #expect(!off.model.canRecord)
        #expect(off.handle(710) == nil)
        let model = try Self.model()
        model.hasOtherDisplays = true
        let list = Bar(model)
        #expect(list.handle(490, 44) == nil)
        #expect(list.handle(442) != nil)
    }

    @Test func nothingMovesItThroughTheCountdown() throws {
        let model = try Self.model()
        model.phase = .countdown(2)
        let bar = Bar(model)
        for (x, y) in Self.gaps { #expect(bar.handle(x, y) == nil, "at \(x), \(y)") }
        #expect(bar.handle(17) == nil)
    }

    @Test(arguments: RecordingStripLayoutTests.Look.allCases)
    func theStripMovesByItsWords(look: RecordingStripLayoutTests.Look) throws {
        let bar = Bar(RecordingStripLayoutTests.model(look))
        #expect(bar.handle(17)?.isGrip == true)
        #expect(bar.handle(17)?.accessibilityLabel() == "Move strip")
        // The time or the sentence, and the space after the last button.
        for x in [56, 110, bar.width - 8] { #expect(bar.handle(x)?.isGrip == false, "at \(x) of \(bar.width)") }
        // The last button, also while it is off.
        #expect(bar.handle(bar.width - 40) == nil)
    }

    /// Where the strip cuts a folder's name, the pointer shows all of it, and still drags.
    @Test func aCutFolderNameIsShownWholeUnderThePointer() throws {
        let model = RecordingStripLayoutTests.model(.folderAway)
        let whole = try #require(model.folderNotice?.skipped)
        let bar = Bar(model)
        #expect(stride(from: 20, to: 80, by: 2).contains { bar.handle(110, $0)?.toolTip == whole })
    }

    @Test func aDragMovesItAndAPressDoesNot() throws {
        let bar = Bar(try Self.model())
        let handle = try #require(bar.handle(124))
        // The first press works while another app is in front.
        #expect(handle.acceptsFirstMouse(for: nil))
        #expect(!handle.isAccessibilityElement())
        handle.pointer = { NSPoint(x: 200, y: 200) }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: bar.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let start = bar.window.frame.origin
        handle.mouseDown(with: event)
        handle.mouseUp(with: event)
        #expect(bar.window.frame.origin == start)
        #expect(bar.moves == 0)

        handle.mouseDown(with: event)
        handle.pointer = { NSPoint(x: 230, y: 190) }
        handle.mouseDragged(with: event)
        #expect(bar.window.frame.origin == NSPoint(x: start.x + 30, y: start.y - 10))
        #expect(bar.moves == 0)
        handle.mouseUp(with: event)
        #expect(bar.moves == 1)

        // A line that goes from the strip during a drag.
        handle.mouseDown(with: event)
        handle.pointer = { NSPoint(x: 240, y: 190) }
        handle.mouseDragged(with: event)
        handle.removeFromSuperview()
        #expect(bar.moves == 2)
        handle.mouseUp(with: event)
        #expect(bar.moves == 2)
    }
}

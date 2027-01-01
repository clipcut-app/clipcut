import AppKit
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

/// Double clicks and drags on the editor's header, which stands in for the title bar.
@MainActor @Suite struct HeaderHandleTests {
    final class Window: NSWindow {
        var calls: [String] = []
        var isFull = false

        override var styleMask: NSWindow.StyleMask {
            get { isFull ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }
        override func zoom(_ sender: Any?) { calls.append("zoom") }
        override func miniaturize(_ sender: Any?) { calls.append("minimize") }
    }

    static func event(
        _ type: NSEvent.EventType, clicks: Int, x: CGFloat = 0, at time: TimeInterval = 0, in window: NSWindow
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: 0), modifierFlags: [], timestamp: time,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    static func doubleClick(_ view: NSView, in window: NSWindow) throws {
        for clicks in 1...2 {
            view.mouseDown(with: try event(.leftMouseDown, clicks: clicks, in: window))
            view.mouseUp(with: try event(.leftMouseUp, clicks: clicks, in: window))
        }
    }

    let window = Window(
        contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .resizable], backing: .buffered,
        defer: true)
    let handle = HeaderHandle.HandleView()

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = handle
        handle.drag = { window, _ in (window as? Window)?.calls.append("drag") }
    }

    @Test(
        arguments: [
            ("Maximize", ["drag", "zoom"]), ("Fill", ["drag", "zoom"]), ("Minimize", ["drag", "minimize"]),
            ("None", ["drag"]), (nil, ["drag", "zoom"]),
        ] as [(String?, [String])])
    func aDoubleClickDoesWhatTheSettingSays(setting: String?, calls: [String]) throws {
        handle.setting = { setting }
        try Self.doubleClick(handle, in: window)
        #expect(window.calls == calls)
    }

    /// The first press was on a button that made way, as Save MP4 does, or long before.
    @Test func aSecondPressAloneIsNoDoubleClick() throws {
        handle.setting = { nil }
        func click(_ clicks: Int, at time: TimeInterval) throws {
            handle.mouseDown(with: try Self.event(.leftMouseDown, clicks: clicks, at: time, in: window))
            handle.mouseUp(with: try Self.event(.leftMouseUp, clicks: clicks, at: time, in: window))
        }
        try click(2, at: 10)
        #expect(window.calls == ["drag"])
        try click(1, at: 20)
        try click(2, at: 20 + NSEvent.doubleClickInterval * 2)
        #expect(window.calls == ["drag", "drag", "drag"])
        try click(1, at: 30)
        try click(2, at: 30 + NSEvent.doubleClickInterval / 2)
        #expect(window.calls == ["drag", "drag", "drag", "drag", "zoom"])
        // The pair is used up.
        try click(2, at: 30 + NSEvent.doubleClickInterval / 2)
        #expect(window.calls.last == "drag")
    }

    @Test func aSecondPressThatIsDraggedMovesTheWindow() throws {
        handle.setting = { nil }
        handle.mouseDown(with: try Self.event(.leftMouseDown, clicks: 1, in: window))
        handle.mouseUp(with: try Self.event(.leftMouseUp, clicks: 1, in: window))
        window.calls = []
        handle.mouseDown(with: try Self.event(.leftMouseDown, clicks: 2, in: window))
        handle.mouseDragged(with: try Self.event(.leftMouseDragged, clicks: 2, x: 2, in: window))
        #expect(window.calls.isEmpty)
        handle.mouseDragged(with: try Self.event(.leftMouseDragged, clicks: 2, x: 9, in: window))
        handle.mouseUp(with: try Self.event(.leftMouseUp, clicks: 2, x: 9, in: window))
        #expect(window.calls == ["drag"])
    }

    @Test func aFullScreenWindowKeepsItsSize() throws {
        handle.setting = { nil }
        window.isFull = true
        try Self.doubleClick(handle, in: window)
        #expect(window.calls == ["drag"])
    }

    /// In the editor itself: the space and the length are the handle, the name and the buttons
    /// are not, and a second double click brings the window back.
    @Test func theHeaderIsTheHandleAndItsButtonsAreNot() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeaderHandleTests-\(UUID().uuidString)")
        let package = folder.appendingPathComponent("Recording 2026-12-19 14.12.clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let window = controller.window
        window.setContentSize(EditorWindowController.minimumSize)
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
            let point = CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
            return view.hitTest(view.convert(point, to: view.superview))
        }
        // The mark, and the space right of the length, also below the title bar's
        // usual height.
        for (x, y) in [(110, 28), (600, 8), (600, 28), (600, 48)] as [(CGFloat, CGFloat)] {
            #expect(hit(x, y) is HeaderHandle.HandleView, "at \(x), \(y)")
        }
        // The name takes a press itself, and hands a drag on.
        #expect(hit(180, 28) is NamePressView)
        // Save MP4, and Undo while there is nothing to undo.
        for x in [1060, 900] as [CGFloat] { #expect(!(hit(x, 28) is HeaderHandle.HandleView), "at \(x)") }

        let space = try #require(hit(600, 28) as? HeaderHandle.HandleView)
        space.setting = { "Fill" }
        space.drag = { _, _ in }
        let before = window.frame
        try Self.doubleClick(space, in: window)
        let screen = try #require(window.screen ?? NSScreen.main)
        #expect(window.frame.size == screen.visibleFrame.size)
        try Self.doubleClick(space, in: window)
        #expect(window.frame.size == before.size)
    }
}

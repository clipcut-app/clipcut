import AppKit
import Foundation
import SymlCore
import Testing

@testable import SymlApp

/// Typing a new name in the editor's header.
@MainActor @Suite struct RecordingNameViewTests {
    let windows: EditorWindowTests
    let controller: EditorWindowController
    var window: EditorWindow { controller.window }
    var rename: RenameModel { controller.rename }
    var model: EditorModel { controller.model }

    init() throws {
        windows = try EditorWindowTests()
        controller = EditorWindowController(model: EditorModel(try EditorPackage.open(windows.package)))
        windows.turnRunLoop()
    }

    private func press(_ code: UInt16, _ characters: String) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: code))
        window.sendEvent(event)
        windows.turnRunLoop()
    }

    private func open() throws -> NSTextView {
        rename.start()
        windows.turnRunLoop()
        return try #require(window.firstResponder as? NSTextView)
    }

    private func named(_ name: String) async throws {
        for _ in 0..<500 where model.name != name { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.name == name)
        #expect(window.title == name)
    }

    private var exists: (String) -> Bool {
        { FileManager.default.fileExists(atPath: windows.folder.appendingPathComponent("\($0).syml").path) }
    }

    @Test func returnRenamesAndEscKeepsTheName() async throws {
        defer { window.close() }
        let field = try open()
        #expect(field.string == "Recording 2026-12-19 14.12")
        #expect(field.selectedRange().length == field.string.utf16.count)
        // Without a type macOS 26 would offer a code from a message here.
        #expect((field.delegate as? NSTextField)?.contentType == .syml)
        // C and I would cut and mark on the timeline.
        try press(8, "C")
        try press(34, "i")
        #expect(field.string == "Ci")
        #expect(controller.timeline.mark == nil)
        controller.undoTyping(redo: false)
        windows.turnRunLoop()
        #expect(field.string == "Recording 2026-12-19 14.12")
        controller.undoTyping(redo: true)
        windows.turnRunLoop()
        #expect(rename.typed == "Ci")
        try press(36, "\r")
        #expect(!rename.isTyping)
        try await named("Ci")
        #expect(exists("Ci"))
        #expect(!(window.firstResponder is NSTextView))

        _ = try open()
        try press(7, "x")
        try press(53, "\u{1b}")
        #expect(!rename.isTyping)
        #expect(model.name == "Ci")
        #expect(!model.canUndo)
    }

    @Test func everyOtherWayOutRenamesToo() async throws {
        _ = try open()
        try press(0, "a")
        try press(48, "\t")
        try await named("a")

        _ = try open()
        try press(11, "b")
        let foot = CGPoint(x: window.frame.width - 40, y: EditorView.timelineHeight + 20)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: foot, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        windows.turnRunLoop()
        #expect(!rename.isTyping)
        try await named("b")

        _ = try open()
        try press(8, "c")
        window.close()
        await model.close()
        #expect(model.name == "c")
        #expect(exists("c"))
    }

    @Test func whatANameCannotHaveIsChangedAsItIsTypedOrPasted() throws {
        defer { window.close() }
        let field = try open()
        field.insertText("Login/Signup:\nbug", replacementRange: field.selectedRange())
        windows.turnRunLoop()
        #expect(field.string == "Login-Signup- bug")
        #expect(rename.typed == field.string)
        controller.undoTyping(redo: false)
        windows.turnRunLoop()
        #expect(field.string == "Recording 2026-12-19 14.12")
        field.selectAll(nil)
        field.insertText(String(repeating: "a", count: 190), replacementRange: field.selectedRange())
        field.insertText("bcdefgh", replacementRange: NSRange(location: 0, length: 0))
        #expect(field.string == "bcde" + String(repeating: "a", count: 190))
        field.insertText("z", replacementRange: NSRange(location: 0, length: 0))
        #expect(field.string.utf8.count == RecordingName.longest)
        rename.cancel()
    }

    @Test func theNameOpensOnAPressAndMovesTheWindowOnADrag() throws {
        let view = NamePressView()
        let other = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 40), styleMask: [.titled], backing: .buffered,
            defer: true)
        other.isReleasedWhenClosed = false
        other.contentView = view
        var calls: [String] = []
        view.onPress = { calls.append("press") }
        view.drag = { _, _ in calls.append("drag") }
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try HeaderHandleTests.event(type, clicks: 1, x: x, in: other)
        }
        // A hand that shakes still presses.
        view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 23))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 23))
        #expect(calls == ["press"])
        view.mouseDown(with: try mouse(.leftMouseDown, x: 20))
        view.mouseDragged(with: try mouse(.leftMouseDragged, x: 24))
        view.mouseUp(with: try mouse(.leftMouseUp, x: 24))
        #expect(calls == ["press", "drag"])
        // The window was at the back: the press only brings it forward.
        let first = try mouse(.leftMouseDown, x: 20)
        #expect(view.acceptsFirstMouse(for: first))
        view.mouseDown(with: first)
        view.mouseUp(with: try mouse(.leftMouseUp, x: 20))
        #expect(calls == ["press", "drag"])
    }

    @Test func theMenuRenamesTheEditorInFront() throws {
        defer { window.close() }
        let focus = EditorFocus()
        #expect(!focus.canRename)
        focus.set(controller, isFullScreen: true)
        #expect(!focus.canRename)
        focus.set(controller, isFullScreen: false)
        #expect(focus.canRename)
        focus.startRename()
        #expect(rename.isTyping)
        #expect(!focus.canRename)
        #expect(focus.canUndo)
        focus.clear()
        #expect(!focus.canRename)
    }

    @Test func aNameFromFinderShowsWhenTheWindowComesForward() async throws {
        defer { window.close() }
        try FileManager.default.moveItem(
            at: windows.package, to: windows.folder.appendingPathComponent("By hand.syml"))
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        try await named("By hand")
    }
}
